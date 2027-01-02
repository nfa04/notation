import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/models/rich_text.dart';

/// What a note holds as plain values, to compare two notes or a note with itself later: ids that are made anew each time are left out.
Map<String, Object?> noteShape(NoteData n) {
  double r(double v) => (v * 10).roundToDouble() / 10;
  List<String> spans(List<TextSpanAttribute> all) => [
        for (final s in all) '${s.type.name} ${s.start}-${s.end}${s.type == AttributeType.origin || s.value == null ? '' : ' ${s.value}'}',
      ]..sort();
  return {
    'title': n.title,
    'paper': '${n.pageFormat.name} ${n.landscape ? 'landscape' : 'portrait'} ${n.background.name}',
    'margins': [for (final m in [n.marginLeft, n.marginRight, n.marginTop, n.marginBottom]) r(m)],
    'pdfPages': n.pdfPageCount,
    'notebookPages': [...n.nativePages]..sort(),
    'document': n.documentText,
    'documentSpans': spans(n.documentSpans),
    'boxes': [
      for (final page in n.textBoxes.keys.toList()..sort())
        for (final b in n.textBoxes[page]!)
          {
            'page': page,
            'x': r(b.position.dx),
            'y': r(b.position.dy),
            'width': r(b.size.width),
            'height': r(b.size.height),
            'text': b.text,
            'size': r(b.fontSize),
            'layer': b.layer,
            'author': b.author == null ? 'none' : 'someone',
            'spans': spans(b.attributes),
          },
    ],
    'images': [
      for (final page in n.images.keys.toList()..sort())
        for (final m in n.images[page]!) {'page': page, 'id': m.id, 'x': r(m.position.dx), 'y': r(m.position.dy), 'width': r(m.size.width), 'height': r(m.size.height)},
    ],
    'strokes': [
      for (final page in n.strokes.keys.toList()..sort())
        for (final s in n.strokes[page]!)
          {
            'page': page,
            'color': s.color.toARGB32(),
            'width': r(s.width),
            'layer': s.layer,
            'author': s.author == null ? 'none' : 'someone',
            'points': [for (final p in s.points) '${r(p.dx)},${r(p.dy)}'].join(' '),
          },
    ],
  };
}

/// Where [a] and [b] are not the same: the paths to what differs, the places in lists left out.
Set<String> shapeDifferences(Object? a, Object? b, [String path = '']) {
  if (a is Map && b is Map) {
    return {for (final k in {...a.keys, ...b.keys}) ...shapeDifferences(a[k], b[k], path.isEmpty ? '$k' : '$path.$k')};
  }
  if (a is List && b is List) {
    return {
      if (a.length != b.length) '$path.length',
      for (var i = 0; i < a.length && i < b.length; i++) ...shapeDifferences(a[i], b[i], path),
    };
  }
  return a == b ? {} : {path};
}
