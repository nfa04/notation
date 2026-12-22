part of 'fixed_page_note_editor.dart';

/// Stands in for the player's changes until there is a player.
final _noPlayer = ValueNotifier<int>(0);

/// The sounds kept with the note, and reading the note into a sound file.
extension _EditorAudio on _FixedPageNoteEditorState {
  SoundPlayer get _sounds => _audio.sounds;

  /// The one Sound button: a menu of the ways to work with sound (record while writing, dictate, read aloud, the sounds kept with the note).
  /// While one of them runs it shows that and a press stops it.
  Widget _soundButton() => ListenableBuilder(
        listenable: Listenable.merge([_soundPlayer ?? _noPlayer, widget.readAloud ?? _noPlayer]),
        builder: (context, _) {
          final scheme = Theme.of(context).colorScheme;
          const touch = BoxConstraints(minWidth: 44, minHeight: 44);
          final rec = _lecture, reader = widget.readAloud;
          if (rec != null && rec.recording) {
            return StreamBuilder<int>(
              stream: Stream.periodic(const Duration(seconds: 1), (n) => n),
              builder: (context, _) => ConstrainedBox(
                constraints: touch,
                child: TextButton.icon(
                  key: const ValueKey('sound-button'),
                  onPressed: _stopLecture,
                  style: TextButton.styleFrom(foregroundColor: scheme.error, visualDensity: VisualDensity.compact),
                  icon: const Icon(Symbols.stop_circle, size: 20),
                  label: Text.verbatim('${rec.length.inMinutes}:${(rec.length.inSeconds % 60).toString().padLeft(2, '0')}'),
                ),
              ),
            );
          }
          if (reader != null && (reader.preparing || reader.speaking)) {
            return ConstrainedBox(
              constraints: touch,
              child: IconButton(
                key: const ValueKey('sound-button'),
                tooltip: tr(reader.preparing ? 'Getting the voice ready... (press to stop)' : 'Stop reading'),
                visualDensity: VisualDensity.compact,
                icon: reader.preparing
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator.adaptive(key: ValueKey('read-aloud-preparing'), strokeWidth: 2))
                    : Icon(Symbols.stop_circle, size: 20, color: scheme.error),
                onPressed: _readAloud,
              ),
            );
          }
          final playing = _soundPlayer?.playing ?? false;
          PopupMenuItem<String> mode(String id, IconData icon, String label, {bool available = true, String? needs}) => PopupMenuItem<String>(
                key: ValueKey('sound-mode-$id'),
                value: id,
                enabled: available,
                height: 48,
                child: Row(children: [
                  Icon(icon, size: 20),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr(label)),
                      if (!available && needs != null) Text(tr(needs), style: Theme.of(context).textTheme.bodySmall),
                    ]),
                  ),
                ]),
              );
          return ConstrainedBox(
            constraints: touch,
            child: PopupMenuButton<String>(
              key: const ValueKey('sound-button'),
              tooltip: tr('Sound'),
              position: PopupMenuPosition.under,
              icon: Icon(playing ? Symbols.graphic_eq : Symbols.volume_up, size: 20, color: _audioOpen || playing ? scheme.primary : null),
              onSelected: (id) {
                switch (id) {
                  case 'record':
                    unawaited(_startLecture());
                  case 'dictate':
                    unawaited(_dictate());
                  case 'read':
                    unawaited(_readAloud());
                  case 'sounds':
                    unawaited(_openAudio());
                }
              },
              itemBuilder: (context) => [
                mode('record', Symbols.fiber_manual_record, 'Record while writing', available: widget.audio != null, needs: 'Not available on this device'),
                mode('dictate', Symbols.mic_none, 'Dictate', available: widget.speech != null, needs: 'Needs a speech model (see the settings)'),
                mode('read', Symbols.volume_up, 'Read aloud', available: widget.readAloud != null, needs: 'Needs a voice (see the settings)'),
                mode('sounds', Symbols.headphones, 'Sounds of this note', available: widget.audio != null, needs: 'Not available on this device'),
              ],
            ),
          );
        },
      );

  /// The sounds beside the note on a wide screen: a sound can go on while the person writes, and the lines written to it light up.
  Widget _audioPanel({required VoidCallback onClose}) {
    final reader = widget.readAloud;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: AudioPanel(
        key: const ValueKey('audio-panel'),
        noteId: widget.noteId,
        audio: widget.audio!,
        transcription: widget.transcription,
        player: _sounds,
        canMakeReading: reader?.canSynthesize ?? Future.value(false),
        onMakeReading: reader == null ? null : _makeReading,
        onClose: onClose,
        actions: _sharedHandlers,
        makes: _speechMakes,
        onMake: _canAskAi ? _makeFromSpeech : null,
      ),
    );
  }

  Future<void> _openAudio() async {
    final audio = widget.audio;
    if (audio == null) return;
    if (_roomForSidePanel) {
      _toggleSidePanel(SidePanel.audio);
      return;
    }
    final reader = widget.readAloud;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (sheet) => SizedBox(
        height: MediaQuery.of(sheet).size.height * 0.6,
        child: AudioPanel(
          noteId: widget.noteId,
          audio: audio,
          transcription: widget.transcription,
          player: _sounds,
          canMakeReading: reader?.canSynthesize ?? Future.value(false),
          onMakeReading: reader == null ? null : _makeReading,
          onClose: () => Navigator.pop(sheet),
          actions: _sharedHandlers,
          makes: _speechMakes,
          onMake: _canAskAi ? _makeFromSpeech : null,
        ),
      ),
    );
    // (a sound goes on playing when the panel is closed; the button shows that it does)
    if (mounted) setState(() {});
  }

  Set<SpeechMake> get _speechMakes => {SpeechMake.summary, if (widget.cards != null && _on(Feature.flashcards)) SpeechMake.flashcards, SpeechMake.quiz};

  /// A summary, flashcards or a quiz of the recording [sound], made because the person asked; the answer tells them where it is.
  Future<String> _makeFromSpeech(SpeechMake what, NoteAudio sound, String name, AiCancel cancel) async {
    final maker = SpokenMaker(widget.repository, widget.ai!);
    switch (what) {
      case SpeechMake.summary:
        await maker.summary(widget.noteId, sound.id, cancel);
        _generatedTick.value++;
        return tr('The summary is kept under "Made" in the assistant.');
      case SpeechMake.flashcards:
        final added = await maker.flashcards(widget.cards!, widget.noteId, sound.id, cancel);
        return added == 0 ? tr('These cards are kept for review already.') : trCount(added, '{n} card kept for review', '{n} cards kept for review');
      case SpeechMake.quiz:
        final count = await maker.quiz(widget.noteId, sound.id, name, cancel);
        return trCount(count, 'A quiz with {n} question was made.', 'A quiz with {n} questions was made.');
    }
  }

  /// Reads the whole note (its title, written document and text boxes, as [_readAloud] does) into a sound file kept with the note.
  Future<void> _makeReading(void Function(int done, int total) onProgress, AiCancel cancel) async {
    final reader = widget.readAloud, audio = widget.audio;
    if (reader == null || audio == null) return;
    final index = await _documentIndex();
    final text = speakableText(index.chunks.map((c) => c.text).join('\n'));
    if (text.trim().isEmpty) throw StateError(tr('There is nothing to read yet.'));
    final wav = await reader.synthesize(text, language: AppLanguage.instance.code, onProgress: onProgress, cancel: cancel);
    if (cancel.cancelled) return;
    if (wav == null) throw StateError(tr('This device cannot save a voice as a file.'));
    final title = _titleController.text.trim();
    await audio.add(widget.noteId, wav, kind: AudioKind.speech, title: tr('{title} read aloud', {'title': title.isEmpty ? tr('Untitled') : title}));
  }
}
