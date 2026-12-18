/// Speaker notes of the slides of a note, kept in its written document.
///
/// One place for them: a section of the written document for each slide, headed `## Slide 3` (or `## Slide 3: Title`, which is what the
/// PowerPoint import writes; the German `Folie` and the words `Page` and `Seite` are read too). The lines under the heading, up to the next
/// heading or page break, are what the speaker says; a `> ` at the start of a line (the form the AI slides use) is not part of it. The
/// presenter view reads these and writes back what is typed there, so the notes are also in the document, searchable, exported with it and
/// synced and in the history like any other text of the note.
library;

final _heading = RegExp(r'^#{1,2}[ \t]+(?:slide|folie|page|seite)[ \t]+(\d+)[ \t]*(?::.*)?$', caseSensitive: false);
final _anyHeading = RegExp(r'^#{1,2}[ \t]');
final _escaped = RegExp(r'^\\(#{1,2}[ \t])');
final _escapes = RegExp(r'^(#{1,2}[ \t])');

class _Section {
  /// The slide (1-based), the line of its heading and the first line after its text.
  final int slide, start, end;
  const _Section(this.slide, this.start, this.end);
}

List<_Section> _sections(List<String> lines) {
  final out = <_Section>[];
  for (var i = 0; i < lines.length; i++) {
    final m = _heading.firstMatch(lines[i].trimRight());
    if (m == null) continue;
    var end = i + 1;
    while (end < lines.length && !_anyHeading.hasMatch(lines[end]) && lines[end].trim() != r'\pagebreak') {
      end++;
    }
    out.add(_Section(int.parse(m.group(1)!), i, end));
  }
  return out;
}

String _read(List<String> body) {
  final lines = [
    for (final l in body) _escaped.hasMatch(l) ? l.replaceFirstMapped(_escaped, (m) => m.group(1)!) : (l.startsWith('> ') ? l.substring(2) : (l == '>' ? '' : l)),
  ];
  return lines.join('\n').trim();
}

/// The speaker notes in [document], by slide number (1-based). Slides with no notes are not in it; the first section of a slide counts.
Map<int, String> parseSpeakerNotes(String document) {
  final lines = document.split('\n');
  final out = <int, String>{};
  for (final s in _sections(lines)) {
    final text = _read(lines.sublist(s.start + 1, s.end));
    if (text.isNotEmpty) out.putIfAbsent(s.slide, () => text);
  }
  return out;
}

/// [document] with the notes of slide [slide] (1-based) set to [notes] ([heading] is the line of its section when it has none yet, say
/// `## Slide 3`). Empty [notes] take the section away. Everything else in the document stays as it was.
String withSpeakerNotes(String document, int slide, String notes, {required String heading}) {
  final lines = document.split('\n');
  final sections = _sections(lines);
  final body = notes.trim().split('\n').map((l) => _escapes.hasMatch(l) ? '\\$l' : l).toList();
  final existing = sections.where((s) => s.slide == slide).firstOrNull;
  if (existing != null) {
    final replacement = notes.trim().isEmpty ? <String>[] : [lines[existing.start], '', ...body, ''];
    var from = existing.start, to = existing.end;
    if (replacement.isEmpty) {
      // (the blank line before goes with it)
      while (from > 0 && lines[from - 1].trim().isEmpty) {
        from--;
      }
      if (from == 0) {
        while (to < lines.length && lines[to].trim().isEmpty) {
          to++;
        }
      }
    }
    lines.replaceRange(from, to, replacement);
    return lines.join('\n').trimRight().isEmpty ? '' : lines.join('\n');
  }
  if (notes.trim().isEmpty) return document;
  final later = sections.where((s) => s.slide > slide).firstOrNull;
  if (later != null) {
    lines.insertAll(later.start, [heading, '', ...body, '']);
    return lines.join('\n');
  }
  final now = document.trimRight();
  return '${now.isEmpty ? '' : '$now\n\n'}$heading\n\n${body.join('\n')}\n';
}
