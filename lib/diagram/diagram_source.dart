import 'dart:convert';

import '../models/canvas_models.dart';
import 'advanced.dart';
import 'graph_layout.dart';

/// The text a diagram was made from, kept with the diagram so that it can be opened and changed after it was made.
///
/// Where it lives: in the group id of the diagram's items (see [DrawingStroke.group]). The group id is saved, synced and shown in the
/// history with every item already, and an older version of the app treats it as any other opaque group, so this needs no new field in the
/// note file and no new sync message. A diagram is one group, which also makes it move, copy and delete as one. The price is that the text
/// is repeated in each item's group id, so a source longer than [maxChars] is not kept (the diagram is then just a group).
class DiagramSource {
  final DiagramMode mode;
  final String text;
  final AdvancedOptions options;

  /// The title of the root of an outline (the note's title when it was made).
  final String rootTitle;

  const DiagramSource(this.mode, this.text, {this.options = const AdvancedOptions(), this.rootTitle = ''});

  static const _prefix = 'diagram1.';

  /// The longest source that is kept.
  static const maxChars = 4000;

  /// Whether this source is short enough to be kept.
  bool get keepable => text.length <= maxChars;

  /// A new group id that holds this source. Every call gives a different id, so that two diagrams made from one text are two groups.
  String toGroupId() {
    final json = jsonEncode({'m': mode.name, 't': text, 'h': options.highlight.name, 'b': options.balance, if (rootTitle.isNotEmpty) 'r': rootTitle});
    return '$_prefix${newElementId()}.${base64Url.encode(utf8.encode(json))}';
  }

  /// The source held by [group], or null if it is not the group of a diagram (or its data cannot be read).
  static DiagramSource? fromGroupId(String group) {
    if (!group.startsWith(_prefix)) return null;
    final dot = group.indexOf('.', _prefix.length);
    if (dot < 0) return null;
    try {
      final j = jsonDecode(utf8.decode(base64Url.decode(group.substring(dot + 1))));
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
}
