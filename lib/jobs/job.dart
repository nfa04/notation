import 'package:flutter/foundation.dart';

import '../ai/study_makers.dart';
import '../l10n/language.dart';

/// What a job was made for: asked of the assistant, or one of the ready-made ones (see ready_jobs.dart).
enum JobKind { asked, exam, lecture, studySet, weekly }

/// [needsApproval]: sessions were proposed and wait for the person's own tap on the approval screen; nothing is written until then.
enum JobStepState { waiting, running, done, failed, skipped, needsApproval }

/// One step of a job: a maker with its arguments, and what came of it.
class JobStep {
  MakerCall call;

  /// What the person is shown of it; empty when it was taken away (see [StudyJob.hide]), then [stepName] says what it is.
  String label;
  JobStepState state;
  Made? made;

  /// Why it failed or was left out.
  String? problem;

  JobStep(this.call, {this.label = '', this.state = JobStepState.waiting, this.made, this.problem});

  Map<String, Object?> toJson() => {
        'call': call.toJson(),
        if (label.isNotEmpty) 'label': label,
        'state': state.name,
        if (made != null) 'made': made!.toJson(),
        'problem': ?problem,
      };

  static JobStep? fromJson(Object? json) {
    if (json is! Map) return null;
    final call = MakerCall.fromJson(json['call']);
    if (call == null) return null;
    return JobStep(
      call,
      label: '${json['label'] ?? ''}',
      state: JobStepState.values.where((s) => s.name == json['state']).firstOrNull ?? JobStepState.waiting,
      made: Made.fromJson(json['made']),
      problem: json['problem'] is String ? json['problem'] as String : null,
    );
  }
}

/// A list of steps that runs by itself (see JobRunner). It only makes study material: no step edits a note's text, deletes, or writes to
/// a calendar.
class StudyJob {
  final String id;
  String title;
  final JobKind kind;
  final List<JobStep> steps;
  final DateTime startedAt;

  /// The note whose chat started it; null: the chat over all notes, or a ready-made job.
  final String? chatNoteId;

  /// The notes its title and labels may say something of, beside those the steps name: what the turn that planned it read.
  final Set<String> drew;

  StudyJob({required this.id, this.title = '', this.kind = JobKind.asked, required this.steps, required this.startedAt, this.chatNoteId, this.drew = const {}});

  /// Every note a step names, what was made of it draws on, or its words may come from ([drew]).
  Set<String> get noteIds => {
        ...drew,
        for (final s in steps) ...{...s.call.noteIds, ...?s.made?.noteIds},
      };

  /// Takes every word that may say something of the notes [gone] (locked or deleted) out of the job; the open steps that are only
  /// about them are skipped, the others go on without them. True when anything changed.
  bool hide(Set<String> gone) {
    if (noteIds.intersection(gone).isEmpty) return false;
    final before = jsonForm();
    // (the title and any label may name the note: the person sees what kind of step it is instead)
    title = '';
    for (final step in steps) {
      step.label = '';
      final call = step.call;
      if (call.title != null) step.call = MakerCall(kind: call.kind, noteIds: call.noteIds, count: call.count, minutes: call.minutes, day: call.day);
      final hit = call.noteIds.intersection(gone).isNotEmpty || (step.made?.noteIds.intersection(gone).isNotEmpty ?? false);
      if (hit) {
        step.problem = null;
        final made = step.made;
        if (made != null) step.made = Made(kind: made.kind, id: made.id, count: made.count, noteIds: made.noteIds, madeIds: made.madeIds);
      }
      final open = step.state == JobStepState.waiting || step.state == JobStepState.failed || step.state == JobStepState.needsApproval;
      if (open && call.noteIds.isNotEmpty && gone.containsAll(call.noteIds)) {
        step
          ..state = JobStepState.skipped
          ..problem = tr('A note it is about is locked or was deleted.');
      }
    }
    return !mapEquals(before, jsonForm());
  }

  /// [toJson] with the steps as text, to compare two of them.
  Map<String, String> jsonForm() => {for (final e in toJson().entries) e.key: '${e.value}'};

  Map<String, Object?> toJson() => {
        'id': id,
        if (title.isNotEmpty) 'title': title,
        'kind': kind.name,
        'steps': [for (final s in steps) s.toJson()],
        'at': startedAt.millisecondsSinceEpoch,
        'note': ?chatNoteId,
        if (drew.isNotEmpty) 'drew': drew.toList(),
      };

  static StudyJob? fromJson(Object? json) {
    if (json is! Map || json['id'] is! String || json['steps'] is! List) return null;
    final steps = [for (final s in json['steps'] as List) ?JobStep.fromJson(s)];
    if (steps.isEmpty) return null;
    return StudyJob(
      id: json['id'] as String,
      title: '${json['title'] ?? ''}',
      kind: JobKind.values.where((k) => k.name == json['kind']).firstOrNull ?? JobKind.asked,
      steps: steps,
      startedAt: DateTime.fromMillisecondsSinceEpoch(json['at'] is int ? json['at'] as int : 0),
      chatNoteId: json['note'] is String ? json['note'] as String : null,
      drew: {for (final n in (json['drew'] is List ? json['drew'] as List : const [])) '$n'},
    );
  }
}

/// What a step is, in words, when it has no label.
String makerName(MakerKind kind) => switch (kind) {
      MakerKind.quiz => tr('Make a quiz'),
      MakerKind.exam => tr('Make a practice exam'),
      MakerKind.cards => tr('Make flashcards'),
      MakerKind.summary => tr('Write a summary'),
      MakerKind.guide => tr('Write a study guide'),
      MakerKind.weak => tr('Find your weak places'),
      MakerKind.sessions => tr('Propose study sessions'),
    };

String stepName(JobStep step) => step.label.isEmpty ? makerName(step.call.kind) : step.label;

/// What a job is called: its title, or what kind it is.
String jobName(StudyJob job) => job.title.isNotEmpty
    ? job.title
    : switch (job.kind) {
        JobKind.asked => tr('Study job'),
        JobKind.exam => tr('Prepare for an exam'),
        JobKind.lecture => tr('Catch up on a lecture'),
        JobKind.studySet => tr('Turn this note into a study set'),
        JobKind.weekly => tr('Weekly review'),
      };
