import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/command_catalog.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/mcp/mcp_approvals.dart';
import 'package:notes/mcp/mcp_notes.dart';

CommandRisk _riskOf(McpKind kind) => switch (kind) {
      McpKind.read => CommandRisk.read,
      McpKind.write => CommandRisk.write,
      McpKind.destructive => CommandRisk.destructive,
    };

void main() {
  test('CommandCatalog has unique ids and unique surface names', () {
    final ids = <String>{};
    final mcp = <String>{};
    final agent = <String>{};
    final ext = <String>{};
    for (final c in CommandCatalog.all) {
      expect(ids.add(c.id), isTrue, reason: 'duplicate id: ${c.id}');
      if (c.mcpTool != null) expect(mcp.add(c.mcpTool!), isTrue, reason: 'duplicate mcpTool: ${c.mcpTool}');
      if (c.agentTool != null) expect(agent.add(c.agentTool!), isTrue, reason: 'duplicate agentTool: ${c.agentTool}');
      if (c.extensionCall != null) expect(ext.add(c.extensionCall!), isTrue, reason: 'duplicate extensionCall: ${c.extensionCall}');
    }
  });

  test('every mcpToolKinds entry matches CommandCatalog risk and coverage', () {
    final catalogMcp = {
      for (final c in CommandCatalog.all)
        if (c.mcpTool != null) c.mcpTool!: c.risk,
    };
    expect(catalogMcp.keys.toSet(), mcpToolKinds.keys.toSet());
    for (final e in mcpToolKinds.entries) {
      expect(CommandCatalog.riskOfMcpTool(e.key), _riskOf(e.value), reason: e.key);
    }
  });

  test('every agentTool is registered in CommandCatalog with matching permission', () {
    final catalogAgent = {
      for (final c in CommandCatalog.all)
        if (c.agentTool != null) c.agentTool!: c,
    };
    for (final tool in agentTools) {
      final spec = catalogAgent[tool.name];
      expect(spec, isNotNull, reason: 'agentTool missing from CommandCatalog: ${tool.name}');
      if (tool.permission != null) {
        expect(spec!.extensionPermission, tool.permission, reason: tool.name);
      }
    }
  });

  test('every permissioned extensionCall in CommandCatalog exists in ExtensionRuntime._dispatch', () {
    final hostSource = File('lib/extensions/extension_host.dart').readAsStringSync();
    final magicSource = File('lib/extensions/magic_extension.dart').readAsStringSync();
    for (final c in CommandCatalog.all) {
      final call = c.extensionCall;
      if (call == null) continue;
      expect(hostSource.contains("case '$call':"), isTrue, reason: 'missing dispatch case for $call');
      if (c.extensionPermission != null) {
        final method = call.split('.').last;
        expect(magicSource.contains(method), isTrue, reason: 'MagicExtension._uses missing $call');
      }
    }
  });
}
