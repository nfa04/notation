import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/screens/advanced_section.dart';
import 'package:notes/screens/settings_screen.dart';
import 'package:notes/style/app_theme.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('advanced settings are hidden until "Show advanced settings" is on, then shown with nothing to unfold', (tester) async {
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(theme: AppTheme.inMemory())));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('platform-look')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('settings-advanced')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('platform-look')), findsOneWidget);
    expect(find.byKey(const ValueKey('advanced-Advanced')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('settings-advanced')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('platform-look')), findsNothing);
  });

  Widget block({required bool changed}) => AdvancedSection(label: 'Prompts', changed: changed, children: const [Text('inside', key: ValueKey('inside'))]);

  testWidgets('a block that was changed stays in sight while the switch is off', (tester) async {
    await tester.pumpWidget(MaterialApp(home: AdvancedScope(settings: null, child: Scaffold(body: Column(children: [block(changed: true)])))));
    expect(find.byKey(const ValueKey('inside')), findsOneWidget);
    expect(find.text('Prompts'), findsOneWidget);

    await tester.pumpWidget(MaterialApp(home: AdvancedScope(settings: null, child: Scaffold(body: Column(children: [block(changed: false)])))));
    expect(find.byKey(const ValueKey('inside')), findsNothing);
  });

  testWidgets('outside the settings page (no scope) a block is always shown', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Column(children: [block(changed: false)]))));
    expect(find.byKey(const ValueKey('inside')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-advanced')), findsNothing);
  });
}
