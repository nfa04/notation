import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ink/ink_recognizer.dart';
import 'package:notes/widgets/needs_model.dart';
import 'package:notes/widgets/pen_tip.dart';
import 'package:notes/widgets/settings_link.dart';

class _Model extends DownloadableModel {
  HandwritingStatus _status = HandwritingStatus.notInstalled;
  int installs = 0;
  bool fail = false;

  @override
  HandwritingStatus get status => _status;
  @override
  double progress = 0;
  @override
  String? error;
  @override
  int get sizeMb => 317;

  @override
  Future<void> install() async {
    installs++;
    if (fail) throw StateError('No connection');
    _status = HandwritingStatus.installed;
    notifyListeners();
  }

  @override
  Future<void> load() async {}
  @override
  Future<void> remove() async {}
}

void main() {
  testWidgets('the card offers the download with its size and installs in place', (tester) async {
    final model = _Model();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: NeedsModelCard(model: model, message: 'The formula model is needed.'))));
    expect(find.text('The formula model is needed.'), findsOneWidget);
    expect(find.text('Download (317 MB)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('needs-model-download')));
    await tester.pump();
    expect(model.installs, 1);
    expect(find.byKey(const ValueKey('needs-model')), findsNothing, reason: 'the card goes once the model is there');
  });

  testWidgets('the card shows progress while downloading', (tester) async {
    final model = _Model().._status = HandwritingStatus.downloading
      ..progress = 0.5;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: NeedsModelCard(model: model, message: 'x'))));
    expect(find.text('50 %'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('the snackbar has a Download button that installs and says it is ready', (tester) async {
    final model = _Model();
    late BuildContext inside;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) {
      inside = context;
      return const SizedBox();
    }))));
    showNeedsModel(inside, model, 'The formula model is needed to check maths.');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('The formula model is needed to check maths.'), findsOneWidget);
    await tester.tap(find.text('Download (317 MB)'));
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(model.installs, 1);
    expect(find.text('The model is ready. Try again.'), findsOneWidget);
  });

  testWidgets('a failed download is said in plain words', (tester) async {
    final model = _Model()..fail = true;
    late BuildContext inside;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) {
      inside = context;
      return const SizedBox();
    }))));
    await downloadModelNow(ScaffoldMessenger.of(inside), model);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('No connection'), findsOneWidget);
    expect(find.textContaining('StateError'), findsNothing);
  });

  testWidgets('a settings link calls the window to open the tab', (tester) async {
    String? opened;
    SettingsLinks.open = (tab) => opened = tab;
    addTearDown(() => SettingsLinks.open = null);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SettingsLink(tab: 'AI and models'))));
    await tester.tap(find.byType(TextButton));
    expect(opened, 'AI and models');
  });

  testWidgets('the first pen touch shows the pen tips', (tester) async {
    late BuildContext inside;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) {
      inside = context;
      return const SizedBox();
    }))));
    showPenTip(inside);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('pen-tip')), findsOneWidget);
    expect(find.textContaining('scribble over a word'), findsOneWidget);
  });
}
