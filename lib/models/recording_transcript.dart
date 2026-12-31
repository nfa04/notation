import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'transcript.dart' show TranscriptSegment;

/// The version of the transcript files this app writes. A file of a later version is left alone: not read, and never written over.
const transcriptVersion = 1;

/// What a transcript file may hold at most (it comes from other devices and from note files of other people).
const maxTranscriptBytes = 8 * 1024 * 1024, maxTranscriptLines = 200000, maxTranscriptLineLength = 5000;

/// A stretch of what was heard, with its times in milliseconds from the start of the recording.
class HeardSegment {
  final int startMs, endMs;
  final String text;
  const HeardSegment(this.startMs, this.endMs, this.text);

  factory HeardSegment.of(TranscriptSegment s) => HeardSegment((s.start * 1000).round(), (s.end * 1000).round(), s.text);

  List<Object?> toJson() => [startMs, endMs, text];
}

/// What the person wrote in place of what was heard between [startMs] and [endMs]. An empty [text] takes an earlier correction of the same
/// stretch back (it is kept, so that the taking back reaches the other devices too). [at] is when it was written (ms since 1970).
class Correction {
  final int startMs, endMs, at;
  final String text;
  const Correction(this.startMs, this.endMs, this.text, this.at);

  List<Object?> toJson() => [startMs, endMs, text, at];
}

/// One line as it is shown: what was heard, or what the person corrected it to ([corrected]).
class TranscriptLine {
  final int startMs, endMs;
  final String text;
  final bool corrected;
  const TranscriptLine(this.startMs, this.endMs, this.text, {this.corrected = false});

  Duration get start => Duration(milliseconds: startMs);

  @override
  String toString() => '[$startMs-$endMs] $text${corrected ? ' (corrected)' : ''}';
}

/// The transcript of one recording (`<sound>.transcript.json`, beside the sound here and beside its marks in a note file): what the model
/// heard and, apart from it, what the person corrected, so that hearing the recording again never writes over a correction.
class RecordingTranscript {
  /// The language spoken ('' if not known) and the model that wrote [segments] ('' while nothing was heard).
  final String language, model;

  /// When [segments] were last written (ms since 1970; 0 for none).
  final int madeAt;

  /// Whether the whole recording was heard. Otherwise [doneMs] of it were, and it goes on from there.
  final bool complete;
  final int doneMs;

  /// Whether it is to be written down without being asked: a recording made with *Record while writing*.
  final bool wanted;
  final List<HeardSegment> segments;

  /// Sorted by their stretch.
  final List<Correction> corrections;

  const RecordingTranscript({this.language = '', this.model = '', this.madeAt = 0, this.complete = false, this.doneMs = 0, this.wanted = false, this.segments = const [], this.corrections = const []});

  RecordingTranscript copyWith({String? language, String? model, int? madeAt, bool? complete, int? doneMs, bool? wanted, List<HeardSegment>? segments, List<Correction>? corrections}) => RecordingTranscript(
      language: language ?? this.language,
      model: model ?? this.model,
      madeAt: madeAt ?? this.madeAt,
      complete: complete ?? this.complete,
      doneMs: doneMs ?? this.doneMs,
      wanted: wanted ?? this.wanted,
      segments: segments ?? this.segments,
      corrections: corrections ?? this.corrections);

  /// The lines to show, in order: the corrections, and what was heard everywhere else. A heard segment gives way to a correction when its
  /// middle lies in the corrected stretch or the two share more than half of it (another model cuts the lines elsewhere).
  List<TranscriptLine> lines() {
    final active = [for (final c in corrections) if (c.text.isNotEmpty) c];
    bool covered(HeardSegment s) => active.any((c) {
          final middle = (s.startMs + s.endMs) ~/ 2;
          final shared = math.min(s.endMs, c.endMs) - math.max(s.startMs, c.startMs);
          return (s.startMs == c.startMs && s.endMs == c.endMs) || (middle >= c.startMs && middle < c.endMs) || shared * 2 > s.endMs - s.startMs;
        });
    final out = <TranscriptLine>[
      for (final s in segments)
        if (!covered(s)) TranscriptLine(s.startMs, s.endMs, s.text),
      for (final c in active) TranscriptLine(c.startMs, c.endMs, c.text, corrected: true),
    ];
    out.sort((a, b) => a.startMs != b.startMs ? a.startMs.compareTo(b.startMs) : a.endMs.compareTo(b.endMs));
    return out;
  }

  /// With [line] corrected to [text] at [now]; an empty text goes back to what was heard.
  RecordingTranscript correct(TranscriptLine line, String text, int now) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final was = corrections.where((c) => c.startMs == line.startMs && c.endMs == line.endMs).firstOrNull;
    final entry = Correction(line.startMs, line.endMs, clean.length > maxTranscriptLineLength ? clean.substring(0, maxTranscriptLineLength) : clean, was == null ? now : math.max(now, was.at + 1));
    return copyWith(corrections: _sorted([for (final c in corrections) if (!identical(c, was)) c, entry]));
  }

  static List<Correction> _sorted(List<Correction> list) => list..sort((a, b) => a.startMs != b.startMs ? a.startMs.compareTo(b.startMs) : a.endMs.compareTo(b.endMs));

  /// What two devices keep of two transcripts of one recording; the same whichever is [a]. What was heard is taken whole from one of them: a
  /// whole hearing before a part, of two whole ones the later, of two parts the one that got further. The corrections of both are kept, of
  /// two of one stretch the later.
  static RecordingTranscript merge(RecordingTranscript a, RecordingTranscript b) {
    int order() {
      if (a.complete != b.complete) return a.complete ? 1 : -1;
      if (!a.complete && a.doneMs != b.doneMs) return a.doneMs.compareTo(b.doneMs);
      if (a.madeAt != b.madeAt) return a.madeAt.compareTo(b.madeAt);
      return jsonEncode(a._heardJson()).compareTo(jsonEncode(b._heardJson()));
    }

    final heard = order() >= 0 ? a : b;
    final byStretch = <(int, int), Correction>{};
    for (final c in [...a.corrections, ...b.corrections]) {
      final have = byStretch[(c.startMs, c.endMs)];
      if (have == null || c.at > have.at || (c.at == have.at && c.text.compareTo(have.text) > 0)) byStretch[(c.startMs, c.endMs)] = c;
    }
    return heard.copyWith(wanted: a.wanted || b.wanted, corrections: _sorted([...byStretch.values]));
  }

  /// What of this travels (note files, backups, the sync): all of it once the recording was heard whole or a line was corrected; before
  /// that only the wish to have it written down (a part heard so far is this device's own), and null when there is not even that.
  RecordingTranscript? forTravel() => complete || corrections.isNotEmpty ? this : (wanted ? const RecordingTranscript(wanted: true) : null);

  Map<String, Object?> _heardJson() => {'language': language, 'model': model, 'madeAt': madeAt, 'complete': complete, 'done': doneMs, 'segments': [for (final s in segments) s.toJson()]};

  Map<String, Object?> toJson() => {'version': transcriptVersion, ..._heardJson(), if (wanted) 'wanted': true, if (corrections.isNotEmpty) 'corrections': [for (final c in corrections) c.toJson()]};

  Uint8List encode() => utf8.encode(jsonEncode(toJson()));

  /// The transcript in [json] (decoded JSON); null when it is none, or of a later version. What is not well formed in it is left out.
  static RecordingTranscript? fromJson(Object? json) {
    if (json is! Map || json['version'] != transcriptVersion) return null;
    String words(Object? v) => v is String ? (v.length > maxTranscriptLineLength ? v.substring(0, maxTranscriptLineLength) : v) : '';
    int number(Object? v) => v is int && v > 0 ? v : 0;
    bool stretch(Object? s, Object? e) => s is int && e is int && s >= 0 && e >= s;
    final segments = <HeardSegment>[];
    final corrections = <Correction>[];
    for (final s in json['segments'] is List ? json['segments'] as List : const []) {
      if (segments.length >= maxTranscriptLines) break;
      if (s is List && s.length == 3 && stretch(s[0], s[1]) && s[2] is String) segments.add(HeardSegment(s[0] as int, s[1] as int, words(s[2])));
    }
    for (final c in json['corrections'] is List ? json['corrections'] as List : const []) {
      if (corrections.length >= maxTranscriptLines) break;
      if (c is List && c.length == 4 && stretch(c[0], c[1]) && c[2] is String) corrections.add(Correction(c[0] as int, c[1] as int, words(c[2]), number(c[3])));
    }
    return RecordingTranscript(
        language: words(json['language']),
        model: words(json['model']),
        madeAt: number(json['madeAt']),
        complete: json['complete'] == true,
        doneMs: number(json['done']),
        wanted: json['wanted'] == true,
        segments: segments,
        corrections: _sorted(corrections));
  }

  static RecordingTranscript? decode(Uint8List bytes) {
    if (bytes.length > maxTranscriptBytes) return null;
    try {
      return fromJson(jsonDecode(utf8.decode(bytes)));
    } catch (_) {
      return null;
    }
  }

  /// Whether [bytes] are a transcript of a later version than this app writes (not to be written over).
  static bool isNewer(Uint8List bytes) {
    try {
      final j = jsonDecode(utf8.decode(bytes));
      return j is Map && j['version'] is int && (j['version'] as int) > transcriptVersion;
    } catch (_) {
      return false;
    }
  }
}
