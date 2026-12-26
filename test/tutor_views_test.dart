import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/student_context.dart';
import 'package:notes/screens/tutor_knows.dart';
import 'package:notes/screens/tutor_starters.dart';

/// What is known, without a database.
class _Source extends ChangeNotifier implements StudentContextSource {
  StudentContext known;
  bool on = true;
  _Source(this.known);

  @override
  bool get enabled => on;

  @override
  Future<void> load() async {}

  @override
  Future<void> setEnabled(bool v) async {
    on = v;
    notifyListeners();
  }

  @override
  Future<StudentContext> read({String? noteId, Set<String>? within}) async => on ? known : StudentContext.empty;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final known = StudentContext(
    weak: const [WeakPlace(noteId: 'n1', title: 'Lecture 4', page: 0, recall: 0.41, daysAgo: 12), WeakPlace(noteId: 'n2', title: 'Eigenvalues in short', recall: 0.55)],
    exam: ExamAhead(name: 'Linear Algebra', date: DateTime(2026, 12, 29), days: 4, weakTopics: const ['Traces', 'Determinants'], topics: 6),
    due: 3,
    dueHere: 2,
  );

  Widget host(Widget child, {double width = 420, double scale = 1}) => MaterialApp(
        builder: (context, page) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: page!),
        home: Scaffold(body: Align(alignment: Alignment.topLeft, child: SizedBox(width: width, child: child))),
      );

  testWidgets('what the tutor knows shows all that is sent, and the switch takes it away', (tester) async {
    var back = 0, hub = 0;
    final source = _Source(known);
    await tester.pumpWidget(host(TutorKnowsView(source: source, noteId: 'n1', onBack: () => back++, onOpenHub: () => hub++)));
    await tester.pumpAndSettle();
    for (final text in ['Lecture 4', 'Page 1, last practised 12 days ago', '41 %', 'Eigenvalues in short', '55 %', 'Linear Algebra', 'in 4 days', '2 of 6 topics are still weak\nTraces, Determinants', 'Due today', '3']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    await tester.tap(find.byKey(const ValueKey('tutor-knows-use')));
    await tester.pumpAndSettle();
    expect(source.on, isFalse);
    expect(find.text('Lecture 4'), findsNothing);
    expect(find.text('Linear Algebra'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('tutor-knows-hub')));
    await tester.tap(find.byKey(const ValueKey('tutor-knows-back')));
    expect((back, hub), (1, 1));
  });

  testWidgets('the starters say what is fading, the exam, the cards and the check', (tester) async {
    final picked = <TutorStarter>[];
    await tester.pumpWidget(host(TutorStarters(context: known, noteId: 'n1', page: 0, canCheckWork: true, onPick: picked.add)));
    for (final text in ['This page is fading. Go over it?', 'Lecture 4, page 1, recall 41 %', 'Exam in 4 days: what is weak?', '2 cards are due. Do them here?', 'From this note', 'Check my work on this page']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(find.byKey(const ValueKey('tutor-starter-askPage')), findsNothing);
    for (final kind in [TutorStarterKind.fading, TutorStarterKind.exam, TutorStarterKind.cards, TutorStarterKind.checkWork]) {
      await tester.tap(find.byKey(ValueKey('tutor-starter-${kind.name}')));
    }
    expect([for (final s in picked) s.kind], [TutorStarterKind.fading, TutorStarterKind.exam, TutorStarterKind.cards, TutorStarterKind.checkWork]);
    expect(picked.first.page, 0);
    expect(picked.first.question, contains('Lecture 4'));
  });

  testWidgets('with nothing known there is the page and the check, also on a narrow phone with large text', (tester) async {
    await tester.pumpWidget(host(SingleChildScrollView(child: TutorStarters(context: StudentContext.empty, noteId: 'n1', page: 2, canCheckWork: true, onPick: (_) {})), width: 320, scale: 2));
    expect(find.text('Ask me about this page'), findsOneWidget);
    expect(find.text('Check my work on this page'), findsOneWidget);
    expect(find.byType(InkWell), findsNWidgets(2));
    await tester.pumpWidget(host(TutorKnowsView(source: _Source(known), onBack: () {}, onOpenHub: () {}), width: 320, scale: 2));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
