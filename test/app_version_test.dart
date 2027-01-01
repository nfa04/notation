import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/app_version.dart';
import 'package:notes/mcp/mcp_protocol.dart';

void main() {
  test('the version is read from the version line of a pubspec', () {
    expect(parseAppVersion('name: notes\nversion: 0.1.0+4\n'), (name: '0.1.0', build: '4'));
    expect(parseAppVersion('version: 1.2.3\n'), (name: '1.2.3', build: ''));
    expect(parseAppVersion('name: notes\n'), (name: '', build: ''));
  });

  test("the app's pubspec has a version, and it is an asset (the one place the version is written)", () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final v = parseAppVersion(pubspec);
    expect(v.name, matches(RegExp(r'^\d+\.\d+\.\d+$')));
    expect(v.build, matches(RegExp(r'^\d+$')));
    expect(pubspec, contains('\n    - pubspec.yaml\n'));
  });

  test('the MCP server says the version of the app', () {
    final before = appVersion;
    addTearDown(() => appVersion = before);
    appVersion = (name: '9.8.7', build: '6');
    expect(McpProtocol(tools: () => const [], canChange: () => false).version, '9.8.7');
  });
}
