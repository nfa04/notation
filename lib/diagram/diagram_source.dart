import 'dart:convert';

import 'package:notation_content/models/canvas_models.dart';
import 'advanced.dart';
import 'graph_layout.dart';

/// The text a diagram was made from, kept with the diagram so that it can be opened and changed after it was made.
///
/// Where it lives: the items of a diagram are one group ([DrawingStroke.group]) with a short id, `diagram1.<id>` (see [newGroupId]). The text is
/// kept once, in the note's store of what it keeps besides its pages (the `note_ai` table, kind [kind], key `<id>`, written by hand so that
/// it is the person's: it is in the note's file and the sync carries it, and the "Made by the AI" panel does not list a kind it does not know).
/// The group id is saved, synced and shown in the history with every item already, and an older version of the app treats it as any other
/// opaque group. Older notes held the whole text inside the group id (`diagram1.<id>.<base64 of JSON>`); [fromGroupId] still reads that.
class DiagramSource {
  final DiagramMode mode;
  final String text;
  final AdvancedOptions options;

  /// The title of the root of an outline (the note's title when it was made).
  final String rootTitle;

  const DiagramSource(this.mode, this.text, {this.options = const AdvancedOptions(), this.rootTitle = ''});

  static const _prefix = 'diagram1.';

  /// The kind of the row of the note's store that holds a source.
  static const kind = 'diagram';

  /// A new group id for a diagram. Every call gives a different id, so that two diagrams made from one text are two groups.
  static String newGroupId() => '$_prefix${newElementId()}';

  /// The key of the row that holds the source of the diagram of [group], or null if [group] is not a diagram's.
  static String? keyOf(String group) {
    if (!group.startsWith(_prefix)) return null;
    final rest = group.substring(_prefix.length);
    final dot = rest.indexOf('.');
    final key = dot < 0 ? rest : rest.substring(0, dot);
    return key.isEmpty ? null : key;
  }

  /// The source as the text of a row.
  String toJson() => jsonEncode({'m': mode.name, 't': text, 'h': options.highlight.name, 'b': options.balance, if (rootTitle.isNotEmpty) 'r': rootTitle});

  /// The source in [json] (see [toJson]), or null if it cannot be read.
  static DiagramSource? fromJson(String json) {
    try {
      final j = jsonDecode(json);
      if (j is! Map || j['t'] is! String) return null;
      final mode = DiagramMode.values.where((m) => m.name == j['m']).firstOrNull;
      if (mode == null) return null;
      return DiagramSource(
        mode,
        j['t'] as String,
        options: AdvancedOptions(highlight: GraphHighlight.values.where((h) => h.name == j['h']).firstOrNull ?? GraphHighlight.none, balance: j['b'] == true),
        rootTitle: j['r'] is String ? j['r'] as String : '',
      );
    } catch (_) {
      return null;
    }
  }

  /// The source held inside [group] itself (the older form, `diagram1.<id>.<base64 of JSON>`), or null (a short id: look in the note's store).
  static DiagramSource? fromGroupId(String group) {
    if (!group.startsWith(_prefix)) return null;
    final dot = group.indexOf('.', _prefix.length);
    if (dot < 0) return null;
    try {
      return fromJson(utf8.decode(base64Url.decode(group.substring(dot + 1))));
    } catch (_) {
      return null;
    }
  }
}
