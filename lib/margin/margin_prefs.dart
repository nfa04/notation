import 'dart:convert';

/// What a person chose for the margin beside the pages (the marks of reading, echoes, recall ...): whether it is shown at all, whether
/// the handwriting readings are drawn under the ink (the lens), which kinds of mark are off, and the quiet preset. Kept per device as one
/// setting, like `EchoPrefs`.
class MarginPrefs {
  static const settingKey = 'margin_prefs';

  /// The standard: everything on, nothing quiet.
  static const standard = MarginPrefs();

  /// The whole margin is hidden (also from the view menu of the editor).
  final bool hidden;

  /// The readings of the handwriting are drawn as small grey text under the ink.
  final bool lens;

  /// Only the marks that need a look are shown (an unsure reading, weak recall): "Quiet margin".
  final bool quiet;

  /// A faint band at the edge of each page says how well the weakest thing on it is remembered (off until turned on).
  final bool band;

  /// The kinds ([MarginKind.id]) the person turned off.
  final Set<String> off;

  const MarginPrefs({this.hidden = false, this.lens = false, this.quiet = false, this.band = false, this.off = const {}});

  MarginPrefs copyWith({bool? hidden, bool? lens, bool? quiet, bool? band, Set<String>? off}) => MarginPrefs(hidden: hidden ?? this.hidden, lens: lens ?? this.lens, quiet: quiet ?? this.quiet, band: band ?? this.band, off: off ?? this.off);

  /// Whether marks of [kind] are shown.
  bool shows(String kind) => !hidden && !off.contains(kind);

  /// [kind] turned on or off.
  MarginPrefs withKind(String kind, bool on) => copyWith(off: on ? ({...off}..remove(kind)) : {...off, kind});

  /// What was saved ([text] null or unreadable: the standard).
  static MarginPrefs parse(String? text) {
    if (text == null) return standard;
    try {
      final m = jsonDecode(text) as Map<String, dynamic>;
      return MarginPrefs(
        hidden: m['hidden'] == true,
        lens: m['lens'] == true,
        quiet: m['quiet'] == true,
        band: m['band'] == true,
        off: {for (final k in (m['off'] as List?) ?? const []) if (k is String) k},
      );
    } catch (_) {
      return standard;
    }
  }

  String encode() => jsonEncode({'hidden': hidden, 'lens': lens, 'quiet': quiet, if (band) 'band': true, 'off': off.toList()..sort()});

  @override
  bool operator ==(Object other) => other is MarginPrefs && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}
