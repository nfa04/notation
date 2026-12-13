import 'dart:convert';

/// What a person chose for "Notes that say the same" (echoes): how close a note has to be, how many are named, how long the
/// writing rests before they are looked for, and which of the two ways of finding them is used. Kept as one setting.
class EchoPrefs {
  static const settingKey = 'echo_prefs';

  /// The standard: what the numbers were before they could be chosen.
  static const standard = EchoPrefs();

  /// How close (cosine) a note has to be to be named as saying something similar, 0.3 to 0.9.
  final double similarFrom;

  /// How many notes are named at most, 1 to 5.
  final int max;

  /// How long the writing rests before notes are looked for, in milliseconds.
  final int delayMs;

  /// Notes that share words with what is written (needs the graph view's facts).
  final bool words;

  /// Notes that say something similar in other words (needs the sentence model).
  final bool meaning;

  /// Notes the text on the screen already links to are not named again.
  final bool skipLinked;

  const EchoPrefs({this.similarFrom = 0.5, this.max = 3, this.delayMs = 1800, this.words = true, this.meaning = true, this.skipLinked = true});

  static const minSimilar = 0.3;
  static const maxSimilar = 0.9;

  EchoPrefs copyWith({double? similarFrom, int? max, int? delayMs, bool? words, bool? meaning, bool? skipLinked}) => EchoPrefs(
        similarFrom: (similarFrom ?? this.similarFrom).clamp(minSimilar, maxSimilar),
        max: (max ?? this.max).clamp(1, 5),
        delayMs: (delayMs ?? this.delayMs).clamp(500, 5000),
        words: words ?? this.words,
        meaning: meaning ?? this.meaning,
        skipLinked: skipLinked ?? this.skipLinked,
      );

  /// What was saved ([text] null or unreadable: the standard; a number out of range is brought into it).
  static EchoPrefs parse(String? text) {
    if (text == null) return standard;
    try {
      final m = jsonDecode(text) as Map<String, dynamic>;
      return standard.copyWith(
        similarFrom: (m['similarFrom'] as num?)?.toDouble(),
        max: (m['max'] as num?)?.toInt(),
        delayMs: (m['delayMs'] as num?)?.toInt(),
        words: m['words'] as bool?,
        meaning: m['meaning'] as bool?,
        skipLinked: m['skipLinked'] as bool?,
      );
    } catch (_) {
      return standard;
    }
  }

  String encode() => jsonEncode({'similarFrom': similarFrom, 'max': max, 'delayMs': delayMs, 'words': words, 'meaning': meaning, 'skipLinked': skipLinked});

  @override
  bool operator ==(Object other) => other is EchoPrefs && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}
