part of 'fixed_page_note_editor.dart';

/// "Replay writing": the note's lines written again in the order they were drawn, in a page of its own. Read-only: the screen is given
/// the lines and only draws them.
extension _EditorReplay on _FixedPageNoteEditorState {
  Future<void> _replayWriting() async {
    final lines = replayLinesOf(_strokesPerPage);
    // Where lines were written in a lecture recording (sound marks) gives their times; marks of one recording only, the one with most.
    final anchors = <String, int>{};
    final marks = await widget.audio?.marksOf(widget.noteId);
    if (!mounted) return;
    if (marks != null && marks.isNotEmpty) {
      final perRecording = <String, int>{};
      for (final m in marks.values) {
        perRecording[m.audioId] = (perRecording[m.audioId] ?? 0) + 1;
      }
      final best = perRecording.entries.reduce((a, b) => b.value > a.value ? b : a).key;
      for (final e in marks.entries) {
        if (e.value.audioId == best) anchors[e.key] = e.value.offsetMs;
      }
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => ReplayScreen(lines: lines, anchorsMs: anchors, pressureSensitivity: widget.stylus?.effectiveSensitivity ?? 0.6),
    ));
  }
}
