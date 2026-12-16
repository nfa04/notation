import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:notes/screens/workspace_tabs.dart';

void main() {
  List<WorkspaceTab> sampleTabs() => const [
        WorkspaceTab(key: 'a', title: 'Alpha', icon: Symbols.description),
        WorkspaceTab(key: 'b', title: 'Beta', icon: Symbols.description),
      ];

  Widget buildStrip({
    Set<String> shown = const {'a'},
    String? focused = 'a',
    void Function(String, {required bool beside})? onSelect,
    ValueChanged<String>? onClose,
    ThemeData? theme,
  }) =>
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: WorkspaceTabStrip(
            tabs: sampleTabs(),
            shown: shown,
            focused: focused,
            onSelect: onSelect ?? (_, {required beside}) {},
            onClose: onClose ?? (_) {},
            onShowAlone: (_) {},
            onCloseOthers: (_) {},
            onNewTab: () {},
            onReorder: (_) {},
            onToggleAll: () {},
            allShown: false,
          ),
        ),
      );

  testWidgets('tabs expose Semantics selected state, button role, and label', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(buildStrip(shown: const {'a'}, focused: 'a'));
    await tester.pumpAndSettle();

    final alpha = tester.getSemantics(find.byKey(const ValueKey('tab-a')));
    final beta = tester.getSemantics(find.byKey(const ValueKey('tab-b')));
    expect(alpha.label, 'Alpha');
    expect(alpha.flagsCollection.isButton, isTrue);
    expect(alpha.flagsCollection.isSelected, Tristate.isTrue);
    expect(beta.label, 'Beta');
    expect(beta.flagsCollection.isButton, isTrue);
    expect(beta.flagsCollection.isSelected, Tristate.isFalse);
    handle.dispose();
  });

  testWidgets('keyboard focus reaches a tab, reveals close button, and Enter/Space activates it', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      String? selectedKey;
      String? closedKey;
      await tester.pumpWidget(buildStrip(
        shown: const {'a'},
        focused: 'a',
        onSelect: (k, {required beside}) => selectedKey = k,
        onClose: (k) => closedKey = k,
      ));
      await tester.pumpAndSettle();

      // Unshown, unfocused tab B initially hides its close button.
      expect(find.byKey(const ValueKey('tab-close-b')), findsNothing);

      // Tab through: tab-a -> tab-close-a -> tab-b.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      expect(find.byKey(const ValueKey('tab-close-b')), findsOneWidget);

      // Space activates the focused tab.
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(selectedKey, 'b');

      // Moving focus onto tab-close-b keeps tab-close-b visible, and Enter triggers close.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(find.byKey(const ValueKey('tab-close-b')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(closedKey, 'b');

      // Moving focus away to tab-new hides tab-close-b again.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(find.byKey(const ValueKey('tab-close-b')), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('close button respects Theme iconButtonTheme minimumSize (bigTargets)', (tester) async {
    await tester.pumpWidget(buildStrip(
      shown: const {'a'},
      focused: 'a',
      theme: ThemeData(
        iconButtonTheme: IconButtonThemeData(
          style: IconButton.styleFrom(minimumSize: const Size(52, 52), tapTargetSize: MaterialTapTargetSize.padded),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final closeSize = tester.getSize(find.byKey(const ValueKey('tab-close-a')));
    expect(closeSize.width, greaterThanOrEqualTo(52));
    expect(closeSize.height, greaterThanOrEqualTo(52));
  });
}
