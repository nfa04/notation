// The contract of the makers of study material, so that the jobs (lib/jobs/) can be built against it. Only the types and the abstract
// class: the real AppStudyMakers, and its version of this file, take its place when the two are joined.
import 'text_provider.dart';

enum MakerKind { quiz, exam, cards, summary, guide, weak, sessions }

/// One step's work: what to make, from which notes, and how much of it.
class MakerCall {
  static const maxCount = 30, maxMinutes = 600, maxTitle = 100;

  final MakerKind kind;
  final Set<String> noteIds;
  final int? count;
  final int? minutes;
  final String? title;
  final DateTime? day;

  const MakerCall({required this.kind, this.noteIds = const {}, this.count, this.minutes, this.title, this.day});

  Map<String, Object?> toJson() => {
        'k': kind.name,
        if (noteIds.isNotEmpty) 'n': noteIds.toList(),
        'c': ?count,
        'm': ?minutes,
        't': ?title,
        if (day != null) 'd': day!.toIso8601String(),
      };

  static MakerCall? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = MakerKind.values.where((k) => k.name == json['k']).firstOrNull;
    if (kind == null) return null;
    return MakerCall(
      kind: kind,
      noteIds: {for (final n in (json['n'] is List ? json['n'] as List : const [])) '$n'},
      count: json['c'] is int ? json['c'] as int : null,
      minutes: json['m'] is int ? json['m'] as int : null,
      title: json['t'] is String ? json['t'] as String : null,
      day: DateTime.tryParse('${json['d'] ?? ''}'),
    );
  }
}

enum MadeKind { quiz, exam, cards, text, weak, sessions }

/// What came of a call: enough to open it, to undo it, and to tell the model ([text]).
class Made {
  final MadeKind kind;
  final String? id;
  final String title;
  final int count;
  final Set<String> noteIds;
  final List<String> madeIds;
  final String text;

  const Made({required this.kind, this.id, this.title = '', this.count = 0, this.noteIds = const {}, this.madeIds = const [], this.text = ''});

  Map<String, Object?> toJson() => {
        'k': kind.name,
        'i': ?id,
        't': title,
        'c': count,
        'n': noteIds.toList(),
        'm': madeIds,
        'x': text,
      };

  static Made? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = MadeKind.values.where((k) => k.name == json['k']).firstOrNull;
    if (kind == null) return null;
    return Made(
      kind: kind,
      id: json['i'] is String ? json['i'] as String : null,
      title: '${json['t'] ?? ''}',
      count: json['c'] is int ? json['c'] as int : 0,
      noteIds: {for (final n in (json['n'] is List ? json['n'] as List : const [])) '$n'},
      madeIds: [for (final m in (json['m'] is List ? json['m'] as List : const [])) '$m'],
      text: '${json['x'] ?? ''}',
    );
  }
}

abstract class StudyMakers {
  Future<Made> make(MakerCall call, {AiCancel? cancel, void Function(String progress)? onProgress});
  Future<bool> undo(Made made);
  Future<Set<String>> readable(Set<String> noteIds);
}
