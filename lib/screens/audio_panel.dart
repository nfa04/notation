import '../util/user_message.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../ai/selection_reading.dart';
import '../ai/spoken_make.dart' show SpeechMake;
import '../ai/text_provider.dart' show AiCancel;
import '../audio/sound_marks.dart';
import '../audio/sound_player.dart';
import '../data/audio_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/platform_dialog.dart';
import '../transcript/recording_transcript.dart';
import '../transcript/recording_transcription.dart';
import '../transcript/transcript.dart' show clockText;
import 'selection_actions.dart';

/// The sounds kept with a note: recordings made while writing it down, and the note read aloud into a file. Each can be played,
/// paused, moved within, named and deleted. A recording has its transcript under it: the line being said is lit while it plays, a press on
/// a line plays from there, and lines can be selected, copied and corrected.
class AudioPanel extends StatefulWidget {
  final String noteId;
  final AudioRepository audio;
  final SoundPlayer player;

  /// Whether this device can write a reading of the note into a file.
  final Future<bool> canMakeReading;

  /// Reads the note into a new sound ([onProgress] says how far; [cancel] stops it). Null: not offered.
  final Future<void> Function(void Function(int done, int total) onProgress, AiCancel cancel)? onMakeReading;
  final VoidCallback? onClose;

  /// Writes recordings down; null: what was written down is shown, nothing new is.
  final RecordingTranscription? transcription;

  /// The shared selection actions (Ask, Explain, Make cards, Link to) for a line; a line of a locked note has copying only.
  final SharedHandlers Function(SelectionReading line)? actions;

  /// What can be made of a recording that is written down, and the making of it (the answer is what to tell the person).
  final Set<SpeechMake> makes;
  final Future<String> Function(SpeechMake what, NoteAudio sound, String name, AiCancel cancel)? onMake;

  const AudioPanel(
      {super.key,
      required this.noteId,
      required this.audio,
      required this.player,
      required this.canMakeReading,
      this.onMakeReading,
      this.onClose,
      this.transcription,
      this.actions,
      this.makes = const {},
      this.onMake});

  @override
  State<AudioPanel> createState() => _AudioPanelState();
}

class _AudioPanelState extends State<AudioPanel> {
  List<NoteAudio> _sounds = const [];

  /// The moments (in ms) at which lines of the note were written, by recording: ticks on the bar of the sound.
  Map<String, List<int>> _ticks = const {};
  Map<String, RecordingTranscript> _transcripts = const {};
  Map<String, List<TranscriptLine>> _lines = const {};

  /// The recordings with lines tied to their moments, and whether the note is locked (its recordings are not written down).
  Set<String> _marked = const {};
  bool _locked = false;

  /// The transcripts opened and closed by hand; the one of the sound that plays is open unless it was closed.
  final Set<String> _opened = {}, _closed = {};
  bool _loaded = false;
  StreamSubscription<void>? _sub;
  String? _problem;
  (int, int)? _making;
  AiCancel? _cancel;

  /// The recording something is being made of, if any.
  String? _makingFrom;
  AiCancel? _speechCancel;

  @override
  void initState() {
    super.initState();
    _sub = widget.audio.changes.listen((_) => _load());
    widget.transcription?.addListener(_load);
    unawaited(widget.transcription?.refresh());
    _load();
  }

  @override
  void dispose() {
    _cancel?.cancel();
    _speechCancel?.cancel();
    _sub?.cancel();
    widget.transcription?.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final list = await widget.audio.list(widget.noteId);
    final marks = await widget.audio.marksOf(widget.noteId);
    final transcripts = await widget.audio.transcriptsOf(widget.noteId, sounds: list);
    final locked = await widget.audio.isNoteLocked(widget.noteId);
    if (mounted) {
      setState(() {
        _sounds = list;
        _ticks = {for (final a in list) if (SoundTimeline(a.id, marks) case final t when !t.isEmpty) a.id: t.offsetsMs};
        _marked = {for (final m in marks.values) m.audioId};
        _transcripts = transcripts;
        _lines = {for (final e in transcripts.entries) e.key: e.value.lines()};
        _locked = locked;
        _loaded = true;
      });
    }
  }

  static String _clock(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  static String _size(int bytes) => bytes < 1 << 20 ? tr('{n} KB', {'n': (bytes / 1024).ceil()}) : tr('{n} MB', {'n': (bytes / (1 << 20)).toStringAsFixed(1)});

  String _title(NoteAudio a) {
    if (a.title.isNotEmpty) return a.title;
    final l = MaterialLocalizations.of(context);
    final when = '${l.formatMediumDate(a.createdAt)}, ${l.formatTimeOfDay(TimeOfDay.fromDateTime(a.createdAt), alwaysUse24HourFormat: MediaQuery.of(context).alwaysUse24HourFormat)}';
    return a.kind == AudioKind.speech ? tr('Reading, {when}', {'when': when}) : tr('Recording, {when}', {'when': when});
  }

  Future<void> _toggle(NoteAudio a) async {
    final player = widget.player;
    final file = await widget.audio.fileOf(a);
    if (file == null) {
      setState(() => _problem = tr('The file of this sound is missing.'));
      return;
    }
    try {
      setState(() => _problem = null);
      if (player.path == file.path) {
        player.playing ? await player.pause() : await player.resume();
      } else {
        await player.play(file.path, length: a.duration);
      }
    } catch (e) {
      if (mounted) setState(() => _problem = userMessage(e));
    }
  }

  /// Plays [a] from [at]: a line of its transcript was pressed.
  Future<void> _playFrom(NoteAudio a, Duration at) async {
    final player = widget.player;
    final file = await widget.audio.fileOf(a);
    if (file == null) {
      if (mounted) setState(() => _problem = tr('The file of this sound is missing.'));
      return;
    }
    try {
      if (mounted) setState(() => _problem = null);
      if (player.path == file.path && player.canSeek && (player.playing || player.paused)) {
        await player.seek(at);
        if (player.paused) await player.resume();
      } else {
        await player.play(file.path, from: at, length: a.duration);
      }
    } catch (e) {
      if (mounted) setState(() => _problem = userMessage(e));
    }
  }

  Future<void> _correct(NoteAudio a, TranscriptLine line) async {
    final text = await showDialog<String>(context: context, builder: (context) => _LineDialog(initial: line.text));
    if (text != null && text.trim() != line.text) await widget.audio.correctLine(a.noteId, a.id, line, text);
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(tr('Copied'))));
  }

  Future<void> _rename(NoteAudio a) async {
    final name = await showDialog<String>(context: context, builder: (context) => _NameDialog(initial: a.title));
    if (name != null) await widget.audio.rename(a, name);
  }

  Future<void> _delete(NoteAudio a) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: const Text('Delete this sound?'),
        content: Text.verbatim(tr('"{title}" is taken out of the note for good.', {'title': _title(a)})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('audio-delete-ok'), onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    final file = await widget.audio.fileOf(a);
    if (file != null && widget.player.path == file.path) await widget.player.stop();
    await widget.audio.remove(a);
  }

  Future<void> _makeReading() async {
    final make = widget.onMakeReading;
    if (make == null) return;
    final cancel = _cancel = AiCancel();
    setState(() {
      _making = (0, 0);
      _problem = null;
    });
    try {
      await make((done, total) {
        if (mounted) setState(() => _making = (done, total));
      }, cancel);
    } catch (e) {
      if (mounted) setState(() => _problem = userMessage(e));
    }
    if (mounted) setState(() => _making = null);
  }

  static String _makeLabel(SpeechMake what) => switch (what) { SpeechMake.summary => 'Summarise this recording', SpeechMake.flashcards => 'Make flashcards', SpeechMake.quiz => 'Make a quiz' };

  Future<void> _makeFrom(NoteAudio a, SpeechMake what) async {
    final make = widget.onMake;
    if (make == null || _makingFrom != null) return;
    final cancel = _speechCancel = AiCancel();
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() {
      _makingFrom = a.id;
      _problem = null;
    });
    try {
      final done = await make(what, a, _title(a), cancel);
      messenger?.showSnackBar(SnackBar(content: Text.verbatim(done)));
    } catch (e) {
      if (mounted && !cancel.cancelled) setState(() => _problem = userMessage(e));
    }
    if (mounted) setState(() => _makingFrom = null);
  }

  /// A line as a selection: its words, and the moment it was said.
  SelectionReading _reading(NoteAudio a, TranscriptLine line) =>
      SelectionReading(kind: SelectionKind.transcriptLine, text: line.text, noteId: widget.noteId, audioId: a.id, at: line.startMs);

  /// The shared selection actions of a line (copying only, in a locked note: nothing said there goes to the model or into cards).
  List<(SharedAction, SelectionItem)> _lineActions(NoteAudio a, TranscriptLine line) {
    final reading = _reading(a, line);
    final given = _locked ? null : widget.actions?.call(reading);
    return sharedItems(reading, SharedHandlers(ask: given?.ask, explain: given?.explain, makeCards: given?.makeCards, link: given?.link, copy: () => _copy(line.text)));
  }

  List<SelectionItem> _corrections(NoteAudio a, TranscriptLine line) => [
        SelectionItem(key: const ValueKey('line-correct'), icon: const Icon(Symbols.edit), label: tr('Correct'), onPressed: () => unawaited(_correct(a, line))),
        if (line.corrected)
          SelectionItem(key: const ValueKey('line-uncorrect'), icon: const Icon(Symbols.undo), label: tr('Undo the correction'), onPressed: () => unawaited(widget.audio.correctLine(a.noteId, a.id, line, ''))),
      ];

  /// The menu of a line: the shared selection menu (a sheet on a phone), then the correcting of it.
  Widget _lineMenu(BuildContext context, NoteAudio a, TranscriptLine line) {
    final key = ValueKey('line-menu-${a.id}-${line.startMs}');
    if (MediaQuery.sizeOf(context).width < 600) {
      return IconButton(
        key: key,
        tooltip: tr('Line options'),
        icon: const Icon(Symbols.more_vert, size: 18),
        onPressed: () => unawaited(showSelectionSheet(context, title: tr('Said, {time}', {'time': clockText(line.startMs / 1000)}), reading: _reading(a, line), shared: _lineActions(a, line), moreLabel: tr('Correct this line'), own: _corrections(a, line))),
      );
    }
    PopupMenuItem<VoidCallback> entry(SelectionItem i) => PopupMenuItem(key: i.key, value: i.onPressed, child: Text.verbatim(i.label));
    return PopupMenuButton<VoidCallback>(
      key: key,
      tooltip: tr('Line options'),
      icon: const Icon(Symbols.more_vert, size: 18),
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        for (final (_, i) in _lineActions(a, line)) entry(i),
        const PopupMenuDivider(),
        for (final i in _corrections(a, line)) entry(i),
      ],
    );
  }

  /// The state of the transcript of [a], what can be done about it and the button that opens it.
  Widget _transcriptHead(BuildContext context, NoteAudio a, bool open) {
    final service = widget.transcription;
    final transcript = _transcripts[a.id];
    final lines = _lines[a.id] ?? const <TranscriptLine>[];
    final scheme = Theme.of(context).colorScheme;
    String? said;
    String? action, label;
    double? fraction;
    if (service != null) {
      final state = service.stateOf(a, transcript, marked: _marked.contains(a.id));
      switch (state.phase) {
        case TranscriptionPhase.running:
          fraction = state.fraction;
          said = tr('Transcribing: {n} %', {'n': (state.fraction * 100).floor()});
          (action, label) = ('stop', 'Stop');
        case TranscriptionPhase.waiting:
          said = tr('Waiting to be transcribed');
          (action, label) = service.isQueued(a) ? ('stop', 'Stop') : ('now', 'Transcribe now');
        case TranscriptionPhase.failed:
          said = tr('Could not be transcribed: {reason}', {'reason': state.reason});
          (action, label) = ('now', 'Try again');
        case TranscriptionPhase.done:
          said = lines.isEmpty ? tr('No speech was heard') : null;
        case TranscriptionPhase.none:
          said = tr('Not transcribed');
          (action, label) = ('now', 'Transcribe now');
      }
      if (action == 'now') {
        if (_locked) {
          said = tr('Locked notes are not transcribed');
          action = null;
        } else if (!service.canTranscribe) {
          said = tr('Needs a speech model (see the settings)');
          action = null;
        }
      }
    }
    if (said == null && lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 8, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
          if (said != null) Text.verbatim(said, key: ValueKey('transcript-state-${a.id}'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          if (action != null)
            TextButton(
              key: ValueKey('transcript-$action-${a.id}'),
              style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
              onPressed: () => action == 'stop' ? service!.stop(a) : unawaited(service!.transcribeNow(a)),
              child: Text(label!),
            ),
          if (lines.isNotEmpty)
            TextButton.icon(
              key: ValueKey('transcript-toggle-${a.id}'),
              style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
              icon: Icon(open ? Symbols.expand_less : Symbols.expand_more, size: 18, semanticLabel: tr(open ? 'Hide' : 'Show')),
              label: Text(tr('Transcript')),
              onPressed: () => setState(() {
                if (open) {
                  _opened.remove(a.id);
                  _closed.add(a.id);
                } else {
                  _closed.remove(a.id);
                  _opened.add(a.id);
                }
              }),
            ),
        ]),
        if (fraction != null) LinearProgressIndicator(value: fraction),
        if (_makingFrom == a.id)
          Row(key: ValueKey('speech-making-${a.id}'), children: [
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
            const SizedBox(width: 8),
            const Expanded(child: Text('Making it...')),
            TextButton(key: ValueKey('speech-stop-${a.id}'), style: TextButton.styleFrom(minimumSize: const Size(44, 44)), onPressed: () => _speechCancel?.cancel(), child: const Text('Stop')),
          ]),
      ]),
    );
  }

  Widget _line(BuildContext context, NoteAudio a, TranscriptLine line, bool lit) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final time = clockText(line.startMs / 1000);
    return Container(
      key: ValueKey('line-${a.id}-${line.startMs}'),
      decoration: BoxDecoration(border: BorderDirectional(start: BorderSide(width: 2, color: lit ? scheme.primary : scheme.surface))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        Expanded(
          child: Semantics(
            button: true,
            selected: lit,
            hint: tr('Play from here'),
            child: InkWell(
              onTap: () => _playFrom(a, line.start),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 4, 6),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(
                      width: 64,
                      child: SelectionContainer.disabled(child: Text.verbatim(time, style: theme.textTheme.bodySmall?.copyWith(color: lit ? scheme.primary : scheme.onSurfaceVariant))),
                    ),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text.verbatim(line.text, style: theme.textTheme.bodyMedium?.copyWith(color: lit ? scheme.primary : scheme.onSurface)),
                        if (line.corrected) SelectionContainer.disabled(child: Text('Corrected', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
                      ]),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
        _lineMenu(context, a, line),
      ]),
    );
  }

  /// A sound, the state of its transcript and, when open, the lines of it (built only as far as they are seen).
  List<Widget> _sound(BuildContext context, NoteAudio a) {
    final row = SliverToBoxAdapter(child: _row(context, a));
    if (a.kind != AudioKind.recording) return [row];
    final current = _isCurrent(a);
    final lines = _lines[a.id] ?? const <TranscriptLine>[];
    final open = lines.isNotEmpty && (_opened.contains(a.id) || (current && !_closed.contains(a.id)));
    // the line being said: the last one that began, while it (and a moment after it) lasts
    var lit = -1;
    if (current && open) {
      final now = widget.player.position.inMilliseconds;
      for (var i = 0; i < lines.length && lines[i].startMs <= now; i++) {
        lit = now < lines[i].endMs + 1000 ? i : -1;
      }
    }
    return [
      row,
      SliverToBoxAdapter(child: _transcriptHead(context, a, open)),
      if (open) SliverList.builder(itemCount: lines.length, itemBuilder: (context, i) => _line(context, a, lines[i], i == lit)),
    ];
  }

  // the player knows files, not sounds: a row is the one playing when the file is
  bool _isCurrent(NoteAudio a) => widget.player.path != null && widget.player.path!.endsWith('${a.id}.wav') && widget.player.path!.contains(a.noteId);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(children: [
      Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 4, 0),
        child: Row(children: [
          Expanded(child: Text('Sound', style: Theme.of(context).textTheme.titleMedium)),
          if (widget.onClose != null) IconButton(tooltip: tr('Close'), icon: const Icon(Symbols.close), onPressed: widget.onClose),
        ]),
      ),
      if (_problem != null) Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: Text.verbatim(_problem!, key: const ValueKey('audio-problem'), style: TextStyle(color: scheme.error))),
      Expanded(
        child: ListenableBuilder(
          listenable: widget.player,
          builder: (context, _) {
            if (!_loaded) return const Center(child: CircularProgressIndicator.adaptive(),);
            if (_sounds.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('No sound is kept with this note. Record a meeting from the dashboard or dictate with "Keep the sound", or have the note read into a sound file below.',
                      textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
                ),
              );
            }
            return SelectionArea(child: CustomScrollView(slivers: [for (final a in _sounds) ..._sound(context, a)]));
          },
        ),
      ),
      if (widget.onMakeReading != null)
        FutureBuilder<bool>(
          future: widget.canMakeReading,
          builder: (context, snap) {
            final can = snap.data ?? false;
            return Padding(
              padding: const EdgeInsets.all(12),
              child: _making != null
                  ? Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          LinearProgressIndicator(value: _making!.$2 == 0 ? null : _making!.$1 / _making!.$2),
                          const SizedBox(height: 4),
                          Text('Making the sound file...', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                        ]),
                      ),
                      TextButton(key: const ValueKey('audio-making-stop'), onPressed: () => _cancel?.cancel(), child: const Text('Stop')),
                    ])
                  : Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        FilledButton.tonalIcon(
                          key: const ValueKey('audio-make-reading'),
                          icon: const Icon(Symbols.record_voice_over, size: 18),
                          label: const Text('Read the note into a sound file'),
                          onPressed: can ? _makeReading : null,
                        ),
                        if (snap.hasData && !can)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text('This device cannot save a voice as a file (on Linux it needs espeak-ng).', key: const ValueKey('audio-cannot'), style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                          ),
                      ]),
                    ),
            );
          },
        ),
    ]);
  }

  Widget _row(BuildContext context, NoteAudio a) {
    final player = widget.player;
    final scheme = Theme.of(context).colorScheme;
    final current = _isCurrent(a);
    final length = current && player.length > Duration.zero ? player.length : a.duration;
    final position = current ? player.position : Duration.zero;
    return Column(children: [
      ListTile(
        key: ValueKey('audio-${a.id}'),
        leading: IconButton.filledTonal(
          key: ValueKey('audio-play-${a.id}'),
          tooltip: tr(current && player.playing ? 'Pause' : 'Play'),
          icon: Icon(current && player.playing ? Symbols.pause : Symbols.play_arrow),
          onPressed: () => _toggle(a),
        ),
        title: Text.verbatim(_title(a), maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text.verbatim('${_clock(current ? position : Duration.zero)} / ${_clock(length)}  -  ${_size(a.bytes)}'),
        trailing: PopupMenuButton<VoidCallback>(
          key: ValueKey('audio-menu-${a.id}'),
          onSelected: (action) => action(),
          itemBuilder: (_) => [
            PopupMenuItem(key: ValueKey('audio-rename-${a.id}'), value: () => _rename(a), child: const Text('Name')),
            if (_lines[a.id]?.isNotEmpty ?? false)
              PopupMenuItem(key: ValueKey('audio-copy-${a.id}'), value: () => _copy([for (final l in _lines[a.id]!) '${clockText(l.startMs / 1000)} ${l.text}'].join('\n')), child: const Text('Copy the transcript')),
            if (widget.transcription != null && widget.transcription!.canTranscribe && !_locked && (_transcripts[a.id]?.complete ?? false))
              PopupMenuItem(key: ValueKey('audio-again-${a.id}'), value: () => unawaited(widget.transcription!.transcribeNow(a)), child: const Text('Transcribe again')),
            if (widget.onMake != null && !_locked && _makingFrom == null && a.kind == AudioKind.recording && (_lines[a.id]?.isNotEmpty ?? false))
              for (final what in SpeechMake.values)
                if (widget.makes.contains(what)) PopupMenuItem(key: ValueKey('audio-${what.name}-${a.id}'), value: () => unawaited(_makeFrom(a, what)), child: Text(_makeLabel(what))),
            PopupMenuItem(key: ValueKey('audio-delete-${a.id}'), value: () => _delete(a), child: const Text('Delete')),
          ],
        ),
      ),
      if (current)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: player.canSeek && length > Duration.zero
              ? Slider.adaptive(
                  value: position.inMilliseconds.clamp(0, length.inMilliseconds).toDouble(),
                  max: length.inMilliseconds.toDouble(),
                  onChanged: (v) => player.seek(Duration(milliseconds: v.round())),
                )
              : LinearProgressIndicator(value: length > Duration.zero ? (position.inMilliseconds / length.inMilliseconds).clamp(0.0, 1.0) : null, color: scheme.primary),
        ),
      // where lines of the note were written during this recording
      if (current && length > Duration.zero && (_ticks[a.id]?.isNotEmpty ?? false))
        Padding(
          padding: const EdgeInsets.fromLTRB(26, 0, 26, 8),
          child: Tooltip(
            message: tr('Marks show when lines of the note were written'),
            child: CustomPaint(key: ValueKey('audio-ticks-${a.id}'), size: const Size(double.infinity, 6), painter: _TickPainter(_ticks[a.id]!, length.inMilliseconds, scheme.primary)),
          ),
        ),
    ]);
  }
}

/// Small ticks along the bar of a sound at the moments lines of the note were written.
class _TickPainter extends CustomPainter {
  final List<int> offsetsMs;
  final int lengthMs;
  final Color color;
  const _TickPainter(this.offsetsMs, this.lengthMs, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (lengthMs <= 0 || size.width <= 0) return;
    final paint = Paint()
      ..color = color.withValues(alpha: 0.65)
      ..strokeWidth = 2;
    var lastX = -10.0;
    for (final ms in offsetsMs) {
      final x = (ms / lengthMs).clamp(0.0, 1.0) * size.width;
      if (x - lastX < 2) continue; // (a crowd of lines in one moment is one tick)
      lastX = x;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_TickPainter old) => old.lengthMs != lengthMs || old.color != color || !identical(old.offsetsMs, offsetsMs);
}

/// Corrects one line of a transcript.
class _LineDialog extends StatefulWidget {
  final String initial;

  const _LineDialog({required this.initial});

  @override
  State<_LineDialog> createState() => _LineDialogState();
}

class _LineDialogState extends State<_LineDialog> {
  late final _field = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: const Text('Correct this line'),
        content: TextField(key: const ValueKey('transcript-line-field'), controller: _field, autofocus: true, minLines: 1, maxLines: 6, textInputAction: TextInputAction.done, onSubmitted: (v) => Navigator.pop(context, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('transcript-line-ok'), onPressed: () => Navigator.pop(context, _field.text), child: const Text('Save')),
        ],
      );
}

class _NameDialog extends StatefulWidget {
  final String initial;

  const _NameDialog({required this.initial});

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _field = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: const Text('Name this sound'),
        content: TextField(key: const ValueKey('audio-name-field'), controller: _field, autofocus: true, onSubmitted: (v) => Navigator.pop(context, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('audio-name-ok'), onPressed: () => Navigator.pop(context, _field.text), child: const Text('Save')),
        ],
      );
}
