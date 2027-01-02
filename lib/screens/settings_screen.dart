
import '../ai/ai_texts.dart';
import 'background_reading_settings.dart';
import 'concept_boost_switch.dart';
import '../web_search/web_search_settings.dart';
import 'web_settings.dart';
import 'dart:async';
import 'first_win_screen.dart';
import '../util/user_message.dart';
import '../app/app_services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../widgets/paper.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart' hide Text;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' show OrtProvider;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import '../speech/speech_to_text.dart';
import '../transcript/recording_transcription.dart' show transcribeRecordingsSetting;
import '../mcp/mcp_service.dart';
import '../mcp/mcp_support.dart';
import '../l10n/language.dart';
import '../l10n/dates.dart';
import '../l10n/text.dart';

import '../data/note_repository.dart';
import '../data/settings_repository.dart';
import '../ink/glm_ocr_service.dart' show GlmQuality, GlmWeights;
import '../ink/handwriting_service.dart';
import '../export/pdf_ink_text.dart' show pdfInkTextSetting;
import '../search/ink_indexer.dart';
import '../images/subject_service.dart';
import '../scan/ocr_service.dart';
import '../style/accessibility.dart';
import '../style/refresh_rate.dart' show refreshRateAdjustable;
import '../llm/onnx_session.dart' show onnxAvailableAccelerators, onnxNeedsFixedShapes, onnxPlatformAccelerators;
import '../style/stylus_settings.dart';
import 'about_settings.dart';
import 'model_disk_use.dart';
import '../llm/model_files.dart' show ModelFilesService;
import 'advanced_section.dart';
import 'echo_settings.dart';
import 'margin_settings.dart';
import 'stylus_settings_card.dart';
import 'accessibility_settings.dart';
import 'pdf_quality_settings.dart';
import 'history_settings.dart';
import '../history/note_history.dart';
import 'straighten_settings.dart';
import 'refresh_rate_settings.dart';
import 'acceleration_settings.dart';
import 'device_setup_card.dart';
import '../widgets/recommended_badge.dart';
import '../ink/glm_vision_bench.dart';
import '../ink/ink_recognizer.dart';
import '../ink/math_service.dart';
import '../ink/texteller_decoder.dart' show SecondLook;
import '../ai/ai_prompt.dart';
import '../ai/ai_service.dart';
import '../ai/ai_switch.dart';
import '../ai/openai_provider.dart';
import '../ai/text_provider.dart';
import '../collab/collab_service.dart';
import '../collab/ice_settings.dart';
import '../data/note_file_service.dart';
import '../llm/embedding_service.dart';
import 'note_file_actions.dart';
import 'share_storage_settings.dart';
import 'library_backup_settings.dart';
import '../export/library_backup.dart' show LibraryBackup;
import 'openai_providers_settings.dart';
import 'own_actions_settings.dart';
import 'shortcut_settings.dart';
import '../shortcuts/shortcut_service.dart';
import 'share_people.dart';
import 'profile_settings.dart';
import 'sync_settings.dart';
import '../devicesync/device_sync_service.dart';
import 'spell_settings.dart';
import 'extension_settings.dart';
import '../automations/automation_service.dart';
import 'markdown_mirror_settings.dart';
import 'export_all_settings.dart';
import '../export/bulk_export.dart';
import '../export/note_export_service.dart' show NoteExportService;
import '../extensions/extension_service.dart';
import '../spelling/spell_service.dart';
import '../citations/citation_library_screen.dart';
import '../citations/citation_service.dart';
import '../features/feature.dart';
import '../profile/user_profile.dart';
import '../llm/llm_service.dart';
import '../style/app_theme.dart';
import 'phone_nav_settings.dart';
import '../ink/adapter_auto_training.dart';
import '../ink/glm_adapter_trainer.dart';
import 'hand_calibration_screen.dart';
import '../style/platform_look.dart';
import '../style/touch_size.dart';
import '../style/color_names.dart';
import '../style/calendar_style.dart';

part 'settings_live.dart';
part 'settings_ai.dart';
part 'settings_mcp.dart';

/// Settings that apply to the whole app. (How the calendar is dressed up has
/// its own place: the palette button in the Calendar tab.)
class SettingsScreen extends StatelessWidget {
  final AppTheme theme;
  final HandwritingService? handwriting;

  /// Where the notes are kept (for the setting that makes handwriting searchable); null hides that setting.
  final NoteRepository? repository;

  /// The text reader for pictures (scanned pages).
  final OcrService? ocr;

  /// Finds the subject of a picture; null: not offered.
  final SubjectService? subject;

  /// Speech to text (Whisper); null hides the section.
  final SpeechToText? speech;

  /// Text size, contrast and motion; null hides the section.
  final AccessibilitySettings? accessibility;

  /// The pen; null hides the section.
  final StylusSettings? stylus;

  /// The history of notes (null: no room setting is shown).
  final NoteHistory? history;

  /// The keyboard shortcuts; null hides the section.
  final ShortcutService? shortcuts;
  final MathService? math;
  final LlmService? llm;
  final EmbeddingService? embeddings;
  final DeviceSyncService? sync;
  final NoteFileService? noteFiles;
  final CollabService? collab;

  /// Opens a note (after one was made from a file).
  final ValueChanged<String>? onOpenNote;
  final AiService? ai;

  /// The kill switch for all AI features; null hides it.
  final AiSwitch? aiSwitch;

  /// Which tools are on; null hides the section.
  final FeatureSettings? features;

  /// The library of sources and the citation style; null hides it.
  final CitationService? citations;

  /// Who the person is; null hides the section.
  final UserProfile? profile;

  /// The first wins, found again under Help; null: not offered.
  final FirstWinDeps? firstWin;

  /// The spelling dictionaries; null hides the section.
  final SpellService? spell;

  /// The extensions; null hides the section.
  final ExtensionService? extensions;

  /// Lets an AI agent on this computer use the notes; null hides the section (a phone, a test).
  final McpService? mcp;

  /// The automations (the rules *Create with AI* adds for the actions of a new extension); null: none.
  final AutomationService? automations;

  /// Writes notes as PDF and Markdown for "Export all notes"; null leaves that section out.
  final NoteExportService? exporter;

  /// Whether the assistant offers Web; null hides the section.
  final WebSearchSettings? web;

  const SettingsScreen({super.key, required this.theme, this.handwriting, this.repository, this.math, this.llm, this.embeddings, this.noteFiles, this.collab, this.onOpenNote, this.ai, this.aiSwitch, this.features, this.citations, this.profile, this.spell, this.ocr, this.subject, this.speech, this.accessibility, this.stylus, this.shortcuts, this.extensions, this.automations, this.sync, this.mcp, this.history, this.exporter, this.firstWin, this.web});

  /// The settings of the app as it runs: everything from the services in the [AppScope] (the shell uses this).
  factory SettingsScreen.fromServices(AppServices s, {Key? key, ValueChanged<String>? onOpenNote, FirstWinDeps? firstWin}) => SettingsScreen(
        key: key,
        theme: s.appTheme,
        web: s.webSearch,
        repository: s.repository,
        sync: s.sync,
        speech: s.speech,
        handwriting: s.handwriting,
        math: s.math,
        llm: s.llm,
        embeddings: s.embeddings,
        noteFiles: s.noteFiles,
        collab: s.collab,
        onOpenNote: onOpenNote,
        ai: s.ai,
        aiSwitch: s.aiSwitch,
        features: s.features,
        citations: s.citations,
        spell: s.spell,
        ocr: s.ocr,
        subject: s.subject,
        accessibility: s.accessibility,
        stylus: s.stylus,
        shortcuts: s.shortcuts,
        extensions: s.extensions,
        automations: s.automations,
        profile: s.profile,
        mcp: s.mcp,
        history: s.history,
        exporter: s.exporter,
        firstWin: firstWin,
      );

  /// The tabs of the settings by their label (what the command palette offers to go to).
  static const tabLabels = <({String label, IconData icon})>[
    (label: 'General', icon: Symbols.tune),
    (label: 'Tools and writing', icon: Symbols.build),
    (label: 'Keyboard', icon: Symbols.keyboard),
    (label: 'AI and models', icon: Symbols.auto_awesome),
    (label: 'Extensions', icon: Symbols.extension),
    (label: 'Sync and sharing', icon: Symbols.group),
    (label: 'Data', icon: Symbols.database),
  ];

  /// A tab somebody asked to be shown (by its label); the screen turns to it, whether it is already on screen or built a moment later.
  static final jumpTo = ValueNotifier<String?>(null);

  /// The sections of the settings, by category: each is a tab (a category with nothing in it is left out).
  List<({String label, IconData icon, List<Widget> sections})> _categories(BuildContext context) {
    Widget title(String text) => Text(text, style: PaperSection.style(context));
    final advanced = AdvancedScope.shown(context);
    return [
      (
        label: 'General',
        icon: Symbols.tune,
        sections: [
          title('Appearance'),
          const SizedBox(height: 16),
          const Text('Accent colour'),
          const SizedBox(height: 4),
          Text(
            'Colours the buttons, selections and markers in every part of the app.',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final c in [AppTheme.defaultAccent, ...swatchColors]) _swatch(context, c),
          ]),
          const SizedBox(height: 20),
          // what the accent looks like in use
          ExcludeSemantics(
            // (a picture of the accent in use: its buttons, switch and checkbox do nothing, so a screen reader skips them)
            child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.grey.withValues(alpha: 0.25)),
            ),
            child: Wrap(spacing: 16, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
              FilledButton(onPressed: () {}, child: const Text('Button')),
              OutlinedButton(onPressed: () {}, child: const Text('Button')),
              Switch.adaptive(value: true, onChanged: (_) {}),
              Checkbox.adaptive(value: true, onChanged: (_) {}),
              Chip(label: const Text('Chip'), backgroundColor: Theme.of(context,).colorScheme.primaryContainer),
            ]
            ),
          )),
          const SizedBox(height: 12),
          AdvancedSection(children: [
          const SizedBox(height: 8),
          const Text('Platform look'),
          const SizedBox(height: 4),
          Text(
            'Automatic dresses the app like an iPhone app on an iPhone or iPad, and like a Material app elsewhere. Pick one to see it on any device.',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 10),
          SegmentedButton<PlatformLook>(
            key: const ValueKey('platform-look'),
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: PlatformLook.automatic,
                label: Text(tr('Automatic')),
              ),
              ButtonSegment(
                value: PlatformLook.material,
                label: Text(tr('Material')),
              ),
              const ButtonSegment(
                value: PlatformLook.ios,
                label: Text.verbatim('iOS'),
              ),
            ],
            selected: {theme.look},
            onSelectionChanged: (v) => theme.setLook(v.first),
          ),
          if (repository != null && refreshRateAdjustable) ...[
            const SizedBox(height: 20),
            RefreshRateSettings(repository: repository!),
          ],
          ]),
          const SizedBox(height: 28),
          const _LanguageSettings(),
          const SizedBox(height: 24),
          const _FirstWeekdaySettings(),
          if (accessibility != null) ...[
            const SizedBox(height: 28),
            AccessibilitySettingsCard(settings: accessibility!),
          ],
          if (profile != null) ...[
            const SizedBox(height: 28),
            OutlinedButton.icon(
              key: const ValueKey('profile-intro'),
              onPressed: () => profile!.resetIntro(),
              icon: const Icon(Symbols.waving_hand, size: 18),
              label: const Text('Show the intro again'),
            ),
          ],
          if (firstWin != null) ...[const SizedBox(height: 28), FirstWinHelp(deps: firstWin!)],
          const SizedBox(height: 28),
          if (repository != null && MediaQuery.sizeOf(context).width < 600) ...[PhoneNavSettings(settings: repository!.settings), const SizedBox(height: 28)],
          const AboutSettings(),
        ],
      ),
      (
        label: 'Tools and writing',
        icon: Symbols.build,
        sections: [
          if (stylus != null) ...[
            StylusSettingsCard(settings: stylus!),
            const SizedBox(height: 28),
          ],
          if (repository != null) ...[
            AdvancedSection(children: [const SizedBox(height: 8), PdfQualitySettings(repository: repository!)]),
            if (history != null) ...[const SizedBox(height: 28), AdvancedSection(label: 'Room for earlier versions', children: [const SizedBox(height: 8), HistorySettings(history: history!)])],
            const SizedBox(height: 28),
          ],
          if (repository != null && (features?.on(Feature.shapes) ?? true)) ...[
            StraightenSettings(repository: repository!),
            const SizedBox(height: 28),
          ],
          if (repository != null && (features?.on(Feature.echoes) ?? true)) ...[
            EchoSettings(repository: repository!),
            const SizedBox(height: 28),
          ],
          if (repository != null) ...[
            MarginSettings(repository: repository!),
            const SizedBox(height: 28),
          ],
          if (features != null) ToolSettings(features: features!),
          if (citations != null && (features?.on(Feature.citations) ?? true)) ...[
            if (features != null) const SizedBox(height: 28),
            CitationSettings(service: citations!),
          ],
          if (spell != null && (features?.on(Feature.spelling) ?? true)) ...[
            if (features != null) const SizedBox(height: 28),
            SpellSettings(service: spell!),
          ],
        ],
      ),
      (
        label: 'Keyboard',
        icon: Symbols.keyboard,
        sections: [if (shortcuts != null) ShortcutSettings(service: shortcuts!)],
      ),
      (
        label: 'AI and models',
        icon: Symbols.auto_awesome,
        sections: [
          ..._spaced([
            if (repository != null && (handwriting != null || math != null))
              DeviceSetupCard(settings: repository!.settings, handwriting: handwriting, math: math, prepare: _precompile),
            if (aiSwitch != null) _AiSwitchCard(aiSwitch: aiSwitch!),
            if (handwriting != null && _tool(Feature.handwriting)) _HandwritingSettings(service: handwriting!, repository: repository, features: features),
            if (math != null && _tool(Feature.checkMaths)) _MathSettings(service: math!),
            if (ocr != null && (_tool(Feature.images) || _tool(Feature.handwriting))) _OcrSettings(service: ocr!),
            if (subject != null && (features?.on(Feature.pictureEdit) ?? true))
              _ModelSettings(
                service: subject!,
                title: 'Subjects in pictures',
                description: 'Finds the person, animal or object in a photograph, so that "Find the subject" in the picture editor can take the '
                    'background out. It runs on this device (U²-Net, Apache-2.0 licence); nothing is sent away.',
              ),
            if (ai != null) _AiSettings(ai: ai!),
            if (!kIsWeb && ai != null && repository != null) BackgroundReadingSettings(settings: repository!.settings, ai: ai!),
            if (ai != null && repository != null) ConceptBoostSwitch(settings: repository!.settings),
            if (ai != null && web != null) WebSearchSection(settings: web!),
            if (llm != null)
              AdvancedSection(changed: llm!.installed, children: [_ModelSettings(
                service: llm!,
                title: 'Titles for tasks from PDFs',
                description: 'Writes short titles for the tasks that automations make from dates in a PDF '
                    '(Qwen3-0.6B, Apache-2.0 licence). It runs on this device and nothing is sent away; '
                    'it is loaded only while it works. It needs a fair amount of memory while it does.',
              ),]),
            if (embeddings != null) _EmbeddingSettings(service: embeddings!),
            if (speech != null && _tool(Feature.audio)) _SpeechSettings(service: speech!, settings: repository?.settings),
            if (_otherModels().isNotEmpty)
              ExpansionTile(
                key: const ValueKey('other-models'),
                tilePadding: EdgeInsets.zero,
                title: Text(tr('Other models')),
                subtitle: Text(tr('For tools that are switched off. Turn the tool on under Tools and writing to use them.')),
                children: _spaced(_otherModels()),
              ),
            if (_downloadedModels().isNotEmpty) ModelDiskUse(models: _downloadedModels()),
            if (repository != null && onnxPlatformAccelerators().isNotEmpty)
              AdvancedSection(label: 'Speed and graphics card', children: [const SizedBox(height: 8),
            AccelerationSettings(
                repository: repository!,
                benchmark: handwriting != null && handwriting!.glm.installed ? () => benchmarkGlmVision(handwriting!.glm) : null,
                precompile: _precompile,
                planStatus: handwriting == null && math == null ? null : () async {
                        final lines = <String>[];
                        if (handwriting != null) {
                          final rows = handwriting!.quality.rows;
                          final missing = await glmSizesMissing(handwriting!.glm, rows: rows);
                          if (missing != null) {
                            final all = glmSizesToPrepare(rows: rows).length;
                            lines.add(missing.isEmpty
                                ? tr('Handwriting: all {all} picture sizes of this quality have their plan.', {'all': '$all'})
                                : tr('Handwriting: {done} of {all} picture sizes of this quality have their plan. Missing: {missing} (widths in columns of 28 pixels). The others are read on the processor until "Precompile picture sizes" has made their plan.',
                                    {'done': '${all - missing.length}', 'all': '$all', 'missing': missing.join(', ')}));
                          }
                        }
                        if (math != null) {
                          final planned = await math!.encoderPlanned();
                          if (planned != null) lines.add(planned ? tr('Formulas: the plan is made.') : tr('Formulas: no plan yet.'));
                        }
                        return lines;
                      },
              )]),
          ]),
        ],
      ),
      (
        label: 'Extensions',
        icon: Symbols.extension,
        sections: [
          ..._spaced([
            if (extensions != null) ExtensionSettings(service: extensions!, ai: aiSwitch?.enabled ?? true ? ai : null, automations: automations),
            if (mcp != null) AdvancedSection(label: 'Connect an AI agent', changed: mcp!.enabled, children: [const SizedBox(height: 8), _McpSettings(service: mcp!)]),
          ]),
        ],
      ),
      (
        // what is backed up, to which devices, and who else sees what: one place (the name is the one others see)
        label: 'Sync and sharing',
        icon: Symbols.group,
        sections: [
          ..._spaced([
            if (profile != null) ProfileSettings(profile: profile!),
            if (sync != null) SyncSettings(service: sync!),
            if (collab != null) _LiveSettings(service: collab!),
            if (collab?.cloudShare != null) ShareStorageSettings(share: collab!.cloudShare!),
            if (collab?.nativeShares != null) NativeShareSettings(service: collab!.nativeShares!),
            if (noteFiles != null) _NoteFilesSettings(service: noteFiles!, onOpenNote: onOpenNote),
          ]),
        ],
      ),
      (
        // the whole library in one file, and back (a browser has no folders to write into)
        label: 'Data',
        icon: Symbols.database,
        sections: [
          if (!kIsWeb && repository != null && noteFiles != null) LibraryBackupSettings(backup: LibraryBackup(repository!, noteFiles!, history: history)),
          if (!kIsWeb && repository != null && exporter != null) ExportAllSettings(exporter: BulkExporter(repository!, exporter!, files: noteFiles)),
          if (!kIsWeb && automations != null && automations!.exporter != null) MarkdownMirrorSettings(service: automations!),
        ],
      ),
    ].where((c) => c.sections.any((w) => _seen(w, advanced))).toList();
  }

  /// Whether [section] shows anything: space does not, nor an advanced block while advanced settings are hidden (so a tab of only
  /// advanced settings is left out until "Show advanced settings" is on).
  static bool _seen(Widget section, bool advanced) =>
      section is! SizedBox && !(section is AdvancedSection && !advanced && !section.changed);

  /// [sections] with space between them.
  static List<Widget> _spaced(List<Widget> sections) => [
        for (var i = 0; i < sections.length; i++) ...[
          if (i > 0) const SizedBox(height: 28),
          sections[i],
        ],
      ];

  /// Makes the graphics card's plans for the handwriting and formula models (null: neither is here).
  Future<void> Function(void Function(int done, int total) progress, bool Function() cancelled)? get _precompile =>
      handwriting == null && math == null ? null : (progress, cancelled) async {
                        // (decided when it is pressed: what is installed and which size is chosen is known only after the page opened. The
                        // handwriting sizes first, then the one plan of the formula encoder)
                        final reader = handwriting != null && handwriting!.glm.installed && handwriting!.glm.inUse == GlmWeights.gpu;
                        final formulas = math != null && math!.installed && math!.weights == TellerWeights.gpu;
                        if (!reader && !formulas) {
                          throw StateError(tr('Plans can only be made for the "Graphics card" size of the handwriting or the formula model (see their settings), once it is installed.'));
                        }
                        final rows = handwriting?.quality.rows ?? 10; // (a plan is for exact sizes: the picture height of the chosen quality)
                        final sizes = reader ? glmSizesToPrepare(rows: rows).length : 0;
                        final total = sizes + (formulas ? 1 : 0);
                        progress(0, total);
                        if (reader) await precompileGlmSizes(handwriting!.glm, rows: rows, progress: (d, t) => progress(d, total), cancelled: cancelled);
                        if (formulas && !cancelled()) {
                          await math!.precompileEncoder();
                          progress(total, total);
                        }
                      };

  /// Whether the tool [f] is on (all are when nobody was asked).
  bool _tool(Feature f) => features?.on(f) ?? true;

  /// The settings of the models whose tools are switched off: shown under "Other models", so that the page holds what is in use.
  List<Widget> _otherModels() => [
        if (handwriting != null && !_tool(Feature.handwriting)) _HandwritingSettings(service: handwriting!, repository: repository, features: features),
        if (math != null && !_tool(Feature.checkMaths)) _MathSettings(service: math!),
        if (ocr != null && !(_tool(Feature.images) || _tool(Feature.handwriting))) _OcrSettings(service: ocr!),
        if (speech != null && !_tool(Feature.audio)) _SpeechSettings(service: speech!, settings: repository?.settings),
      ];

  /// The models that are downloaded files (the sizes of the summary model count with the provider that has them).
  List<({String name, ModelFilesService service})> _downloadedModels() => [
        if (handwriting != null) (name: 'Handwriting', service: handwriting!.glm),
        if (handwriting?.paddle != null) (name: 'Handwriting (PaddleOCR-VL)', service: handwriting!.paddle!),
        if (math != null) (name: 'Formulas', service: math!),
        if (ocr != null) (name: 'Text in pictures', service: ocr!),
        if (subject != null) (name: 'Subjects in pictures', service: subject!),
        for (final p in ai?.providers ?? const []) if (p is ModelFilesService) (name: 'Assistant model', service: p),
        if (llm != null) (name: 'Titles for tasks', service: llm!),
        if (embeddings != null) (name: 'Search by meaning', service: embeddings!),
        if (speech != null) (name: 'Speech to text', service: speech!),
      ];

  @override
  Widget build(BuildContext context) {
    return AdvancedScope(
      settings: repository?.settings,
      child: ListenableBuilder(
      listenable: theme,
      builder: (context, _) {
        final categories = _categories(context);
        Widget page(List<Widget> sections) => Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: ListView(padding: const EdgeInsets.all(24), children: sections),
              ),
            );
        return DefaultTabController(
          length: categories.length,
          child: Scaffold(
            appBar: AppBar(
              title: const Text('Settings'),
              actions: const [AdvancedSwitch()],
              // (a single category needs no tabs)
              bottom: categories.length < 2
                  ? null
                  : TabBar(
                      isScrollable: true,
                      tabAlignment: TabAlignment.start,
                      tabs: [for (final c in categories) Tab(key: ValueKey('settings-tab-${c.label}'), text: tr(c.label))],
                    ),
            ),
            body: _TabJump(
              labels: [for (final c in categories) c.label],
              child: TabBarView(
                key: const ValueKey('settings-tabs'),
                children: [for (final c in categories) page(c.sections)],
              ),
            ),
          ),
        );
      },
    ));
  }

  Widget _swatch(BuildContext context, Color color) {
    final selected = color == theme.accent;
    return Tooltip(
      message: color == AppTheme.defaultAccent ? tr('Original blue') : '',
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        selected: selected,
        label: colorName(color),
        child: InkWell(
          key: ValueKey('accent-${color.toARGB32()}'),
          customBorder: const CircleBorder(),
          excludeFromSemantics: true,
          onTap: () => theme.setAccent(color),
          // (the disc stays 34 dp; a finger gets the 48 dp around it)
          child: Padding(
            padding: EdgeInsets.all(fingerFriendly(context) ? 7 : 0),
            child: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color,
                border: Border.all(
                  color: selected ? Theme.of(context).colorScheme.onSurface : Colors.black26,
                  width: selected ? 3 : 1,
                ),
              ),
              child: selected ? const Icon(Symbols.check, size: 18, color: Colors.white) : null,
            ),
          ),
        ),
      ),
    );
  }
}

/// Download, status and removal of a recognition model.
class _ModelSettings extends StatelessWidget {
  final DownloadableModel service;
  final String title;
  final String description;

  /// Shown between the description and the install row (e.g. an on/off switch for the feature).
  final Widget? beforeInstall;

  const _ModelSettings({required this.service, required this.title, required this.description, this.beforeInstall});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final installed = service.status == HandwritingStatus.installed;
        final downloading = service.status == HandwritingStatus.downloading;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: PaperSection.style(context)),
          const SizedBox(height: 8),
          Text.verbatim(tr('{description} It needs a model of about {size} MB.', {'description': tr(description), 'size': service.sizeMb}),
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13)),
          const SizedBox(height: 12),
          if (beforeInstall != null) ...[beforeInstall!, const SizedBox(height: 8)],
          if (downloading)
            Row(children: [
              Expanded(child: LinearProgressIndicator(value: service.progress > 0 ? service.progress : null)),
              const SizedBox(width: 12),
              Text('${(service.progress * 100).round()}%'),
            ])
          else
            Row(children: [
              Icon(installed ? Symbols.check_circle_outline : Symbols.download, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text(installed ? 'Model installed' : 'Model not installed')),
              if (installed)
                TextButton(onPressed: service.remove, child: const Text('Remove'))
              else
                FilledButton(onPressed: service.install, child: const Text('Download')),
            ]),
          if (service.error != null) ...[
            const SizedBox(height: 8),
            Text.verbatim(tr('Download failed: {error}', {'error': service.error}), style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ]);
      },
    );
  }
}

/// Note files (.notation): what they are, and opening one.
class _NoteFilesSettings extends StatelessWidget {
  final NoteFileService service;
  final ValueChanged<String>? onOpenNote;

  const _NoteFilesSettings({required this.service, this.onOpenNote});

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Note files', style: PaperSection.style(context)),
        const SizedBox(height: 8),
        Text(
          'A note can be saved as one Notation file (.notation, a ZIP with the text, the strokes, pictures and the PDF) to keep, '
          'send, or open on another device: use "Save this note as a file" in the note, or the menu of a note. '
          'To have a file made by itself whenever a note was changed (into a folder that a sync program watches, '
          'say), add the automation "Save the note as a file" in the Automations tab.',
          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            key: const ValueKey('note-files-open'),
            onPressed: () async {
              final id = await openNoteFile(context, service);
              if (id != null) onOpenNote?.call(id);
            },
            icon: const Icon(Symbols.file_open, size: 18),
            label: const Text('Open a note file...'),
          ),
        ),
      ]);
}

/// The sentence model that automations use to file notes by what they say, and which one.
class _EmbeddingSettings extends StatelessWidget {
  final EmbeddingService service;

  const _EmbeddingSettings({required this.service});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: service,
        builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _ModelSettings(
            service: service,
            title: 'Sentence model',
            description: 'Reads the meaning of a note with a small language model (a sentence transformer, Apache-2.0 licence). '
                'It files notes by the automation "Move the note to the folder it fits best", finds the passages that answer a '
                'question across all notes, and makes the graph follow the meaning. It runs on this device; nothing is sent away.',
          ),
          AdvancedSection(children: [
          const SizedBox(height: 12),
          SegmentedButton<String>(
          showSelectedIcon: false,
            key: const ValueKey('embedding-model'),
            segments: [for (final s in service.specs) ButtonSegment(value: s.id, label: Text.verbatim('${tr(s.label)} (${s.modelMb + s.tokenizerMb} MB)'))],
            selected: {service.spec.id},
            onSelectionChanged: (v) => service.select(service.specs.firstWhere((s) => s.id == v.first)),
          ),
          const SizedBox(height: 6),
          Text(service.spec.description, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13)),
          ]),
        ]),
      );
}

/// Writing down what is said: the Whisper model and the language.
class _SpeechSettings extends StatelessWidget {
  final SpeechToText service;

  /// Where "transcribe recordings by itself" is kept; null hides the switch.
  final SettingsRepository? settings;

  const _SpeechSettings({required this.service, this.settings});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: service,
        builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _ModelSettings(
            service: service,
            title: 'Speech to text',
            description: 'Record a meeting on the dashboard, or dictate into a note, and what is said is written down. It happens on '
                'this device (Whisper, MIT and Apache-2.0 licences); the sound is never sent away and not kept.',
          ),
          AdvancedSection(children: [
          const SizedBox(height: 12),
          SegmentedButton<String>(
          showSelectedIcon: false,
            key: const ValueKey('speech-model'),
            segments: [
              for (final s in service.specs)
                ButtonSegment(
                  value: s.id,
                  label: withRecommended(Text.verbatim('${tr(s.label)} (${s.files.values.fold<int>(0, (a, f) => a + f.megabytes)} MB)'), s.id == service.recommended?.id),
                ),
            ],
            selected: {service.spec.id},
            onSelectionChanged: (v) => service.select(service.specs.firstWhere((s) => s.id == v.first)),
          ),
          const SizedBox(height: 6),
          Text(service.spec.description, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13)),
          ]),
          if (settings != null && !kIsWeb) _TranscribeRecordings(settings: settings!),
          const SizedBox(height: 12),
          Row(children: [
            const Text('Language spoken'),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButton<String?>(
                key: const ValueKey('speech-language'),
                isExpanded: true,
                value: service.language,
                items: [
                  DropdownMenuItem<String?>(value: null, child: Text(tr('Find out by listening'))),
                  for (final e in speechLanguages.entries) DropdownMenuItem<String?>(value: e.key, child: Text.verbatim(e.value)),
                ],
                onChanged: service.setLanguage,
              ),
            ),
          ]),
        ]),
      );
}

/// Whether lecture recordings are written down by themselves (see `RecordingTranscription`).
class _TranscribeRecordings extends StatefulWidget {
  final SettingsRepository settings;
  const _TranscribeRecordings({required this.settings});

  @override
  State<_TranscribeRecordings> createState() => _TranscribeRecordingsState();
}

class _TranscribeRecordingsState extends State<_TranscribeRecordings> {
  bool? _on;

  @override
  void initState() {
    super.initState();
    widget.settings.get(transcribeRecordingsSetting).then((v) {
      if (mounted) setState(() => _on = v == '1');
    });
  }

  @override
  Widget build(BuildContext context) => SwitchListTile.adaptive(
        key: const ValueKey('transcribe-recordings'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Transcribe recordings by itself'),
        subtitle: const Text('Recordings made while writing are written down when the app is left alone and no note is open; a phone or tablet only while charging.'),
        value: _on ?? false,
        onChanged: _on == null
            ? null
            : (v) {
                setState(() => _on = v);
                unawaited(widget.settings.set(transcribeRecordingsSetting, v ? '1' : '0'));
              },
      );
}

String _glmWeightsLabel(GlmWeights w) => switch (w) {
      GlmWeights.standard => tr('Exact ({mb} MB)', {'mb': w.megabytes}),
      GlmWeights.compact => tr('Compact ({mb} MB)', {'mb': w.megabytes}),
      GlmWeights.gpu => tr('Graphics card ({mb} MB)', {'mb': w.megabytes}),
    };

String _tellerWeightsLabel(TellerWeights w) => switch (w) {
      TellerWeights.standard => tr('Small ({mb} MB)', {'mb': w.megabytes}),
      TellerWeights.gpu => tr('Graphics card ({mb} MB)', {'mb': w.megabytes}),
      TellerWeights.full => tr('Full ({mb} MB)', {'mb': w.megabytes}),
    };

/// "Train on my corrections": the reader learns the person's hand from the lines they corrected (see [GlmAdapterTrainer]). Only where
/// the device has the memory for it; the count of lines and the progress are shown here, the work runs in the background while charging.
class _TrainOnCorrections extends StatefulWidget {
  final HandwritingService service;
  const _TrainOnCorrections({required this.service});

  @override
  State<_TrainOnCorrections> createState() => _TrainOnCorrectionsState();
}

class _TrainOnCorrectionsState extends State<_TrainOnCorrections> {
  late final Future<({bool can, int lines})> _facts = () async {
    final trainer = widget.service.trainer!;
    if (!await trainer.canTrainHere()) return (can: false, lines: 0);
    return (can: true, lines: await widget.service.trainingLines());
  }();

  @override
  Widget build(BuildContext context) => FutureBuilder<({bool can, int lines})>(
        future: _facts,
        builder: (context, snapshot) {
          final facts = snapshot.data;
          if (facts == null || !facts.can) return const SizedBox.shrink();
          final trainer = widget.service.trainer!;
          return ValueListenableBuilder<GlmTrainProgress>(
            valueListenable: trainer.progress,
            builder: (context, p, _) {
              final muted = Theme.of(context).textTheme.bodySmall!.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
              final status = switch (p.state) {
                GlmTrainState.preparing => tr('Looking at your lines: {done} of {total}', {'done': p.prepared, 'total': p.lines}),
                GlmTrainState.training => tr('Step {step} of {total}, pass {pass} of {passes}', {'step': p.step, 'total': p.totalSteps, 'pass': p.pass, 'passes': p.passes}),
                GlmTrainState.finished => tr('Done: the reader now uses what it learnt.'),
                GlmTrainState.paused || GlmTrainState.stopped => tr('Stopped at step {step} of {total}; it goes on from there.', {'step': p.step, 'total': p.totalSteps}),
                GlmTrainState.noLines => tr('There are no corrected lines yet.'),
                GlmTrainState.failed => tr('Training stopped: {error}', {'error': p.error ?? ''}),
                GlmTrainState.idle => null,
              };
              return ListTile(
                key: const ValueKey('handwriting-train'),
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Train on my corrections')),
                subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr('{n} corrected lines. The reader learns your handwriting from them; this runs in the background while the device is charging, and your lines stay on this device.', {'n': facts.lines})),
                  if (status != null) Text(status, style: muted),
                  if (widget.service.auto case final auto?) ...[
                    ListenableBuilder(
                      listenable: auto,
                      builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        FutureBuilder<bool>(
                          future: auto.enabled(),
                          builder: (context, on) => SwitchListTile.adaptive(
                            key: const ValueKey('handwriting-train-auto'),
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: Text(tr('Train by itself')),
                            subtitle: Text(tr('After {n} new corrected lines, while the device is charging and you are not using the app.', {'n': AdapterAutoTraining.defaultNewLines})),
                            value: on.data ?? false,
                            onChanged: (v) => auto.setEnabled(v),
                          ),
                        ),
                        if (auto.trainedAt case final at?)
                          Text(tr('Your own reading adapter is in use: trained on {n} lines, {date}.', {'n': auto.trainedLines, 'date': '${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}'}), key: const ValueKey('handwriting-train-note'), style: muted),
                      ]),
                    ),
                  ],
                  if (p.state == GlmTrainState.training && p.totalSteps > 0) Padding(padding: const EdgeInsets.only(top: 6), child: LinearProgressIndicator(value: p.step / p.totalSteps)),
                ]),
                trailing: p.running
                    ? TextButton(key: const ValueKey('handwriting-train-stop'), onPressed: trainer.cancel, child: Text(tr('Stop')))
                    : TextButton(key: const ValueKey('handwriting-train-start'), onPressed: facts.lines == 0 ? null : () => trainer.start(), child: Text(tr('Train now'))),
              );
            },
          );
        },
      );
}

class _HandwritingSettings extends StatelessWidget {
  final HandwritingService service;
  final NoteRepository? repository;
  final FeatureSettings? features;

  const _HandwritingSettings({required this.service, this.repository, this.features});

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _ModelSettings(
          service: service,
          title: 'Handwriting',
          description: 'Select drawings with the lasso and choose "Convert handwriting to text". Reading happens on '
              'this device; nothing is sent away.',
          beforeInstall: features == null
              ? null
              : ListenableBuilder(
            listenable: features!,
            builder: (context, _) => SwitchListTile.adaptive(
              key: const ValueKey('handwriting-detection'),
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Read handwriting')),
              subtitle: Text(tr('Off: nothing you write is read, so there is no conversion to text, no spell checking of handwriting and no search in it, and the reader does no work in the background.')),
              value: features!.on(Feature.handwriting),
              onChanged: (v) => features!.set(Feature.handwriting, v),
            ),
          ),
        ),
        ListenableBuilder(
          listenable: service,
          builder: (context, _) {
            final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13);
            final readers = [
              HandwritingReader.glm,
              if (service.paddle != null) HandwritingReader.paddle,
            ];
            final busy = service.status == HandwritingStatus.downloading;
            return AdvancedSection(children: [
              if (readers.length > 1) ...[
                const SizedBox(height: 16),
                Text(tr('Which model reads the handwriting'), style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final r in readers)
                    ChoiceChip(
                      key: ValueKey('handwriting-reader-${r.name}'),
                      label: withRecommended(Text.verbatim(switch (r) {
                        HandwritingReader.glm => 'GLM-OCR',
                        HandwritingReader.paddle => 'PaddleOCR-VL',
                      }), r == HandwritingReader.glm),
                      selected: service.reader == r,
                      onSelected: busy ? null : (_) => service.setReader(r),
                    ),
                ]),
              ],
              const SizedBox(height: 8),
              Text(
                switch (service.reader) {
                  HandwritingReader.glm => tr(
                      'GLM-OCR (MIT licence) reads each line of your writing as a picture, with the knowledge of a language model about which words are likely: far better than the others on German and English notes. About 800 MB to download and two to three gigabytes of memory while it reads; it may correct a word to English or write maths as LaTeX.',
                    ),
                  HandwritingReader.paddle => tr(
                      'PaddleOCR-VL (Apache 2.0 licence) is a much bigger model: about 900 MB to download, a gigabyte or two of memory while it reads, and slow on a tablet. It reads each line of your writing as a picture, with the knowledge of a language model about which words are likely.',
                    ),
                },
                style: muted,
              ),
              if (service.reader == HandwritingReader.glm) ...[
                const SizedBox(height: 12),
                Text(tr('How carefully it looks'), style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final q in GlmQuality.values)
                    ChoiceChip(
                      key: ValueKey('handwriting-quality-${q.name}'),
                      label: Text(switch (q) {
                        GlmQuality.standard => tr('Standard'),
                        GlmQuality.quick => tr('Quick'),
                        GlmQuality.light => tr('Light'),
                      }),
                      selected: service.quality == q,
                      onSelected: (_) => service.setQuality(q),
                    ),
                ]),
                const SizedBox(height: 8),
                Text(
                  tr('Quick takes about two thirds of the time and reads a little less exactly. Light takes less than half of it and reads clearly less exactly: for a slow device.'),
                  style: muted,
                ),
                const SizedBox(height: 12),
                Text(tr('Marking uncertain words'), style: Theme.of(context).textTheme.titleSmall),
                Row(children: [
                  Text(tr('Rarely'), style: muted),
                  Expanded(
                    child: Slider.adaptive(
                      key: const ValueKey('handwriting-uncertainty'),
                      value: service.uncertainty,
                      divisions: 10,
                      onChanged: service.setUncertainty,
                    ),
                  ),
                  Text(tr('Often'), style: muted),
                ]),
                Text(
                  tr('How readily a word the reader was not sure of gets a yellow line (it may have been misread). Rarely marks only the words it was least sure of; often marks more, and more of those are right. Applies to what is read from now on.'),
                  style: muted,
                ),
                const SizedBox(height: 4),
                SwitchListTile.adaptive(
                  key: const ValueKey('handwriting-word-bias'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('Keep to my words')),
                  subtitle: Text(tr('Reads a word you often type, or one of the dictionaries you turned on, as that word rather than a similar one (Subtraktion, not Subtraction). Your words stay on this device.')),
                  value: service.wordBias,
                  onChanged: service.setWordBias,
                ),
                if (service.trainer != null) _TrainOnCorrections(service: service),
                if (repository != null)
                  ListTile(
                    key: const ValueKey('hand-calibration'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('Your handwriting')),
                    subtitle: Text(tr('Write each letter a few times on a sheet, and typed text can be written out in your hand ("Write in my hand" on a selected text box). Stays on this device; not for signatures.')),
                    trailing: TextButton(
                      key: const ValueKey('hand-calibration-open'),
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HandCalibrationScreen(settings: repository!.settings))),
                      child: Text(tr('Write the sheet')),
                    ),
                  ),
                const SizedBox(height: 12),
                Text(tr('Size of the model'), style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                FutureBuilder<List<Object>>(
                  future: onnxAvailableAccelerators(),
                  builder: (context, snap) => Wrap(spacing: 8, runSpacing: 8, children: [
                    // (the 16-bit network is for a graphics card: offered where the runtime found one, and when it is the one in use; on
                    // Android only with QNN (Snapdragon), which runs it in parts: NNAPI cannot run it, and the processor reads quicker with
                    // the standard file)
                    for (final w in GlmWeights.values.where((w) =>
                        w != GlmWeights.gpu ||
                        service.weights == w ||
                        service.recommendedWeights == w ||
                        (defaultTargetPlatform == TargetPlatform.android ? (snap.data?.contains(OrtProvider.QNN) ?? false) : (snap.data?.isNotEmpty ?? false))))
                      ChoiceChip(
                        key: ValueKey('handwriting-weights-${w.name}'),
                        label: withRecommended(Text(_glmWeightsLabel(w)), w == service.recommendedWeights),
                        selected: service.weights == w,
                        onSelected: busy ? null : (_) => service.setWeights(w),
                      ),
                  ]),
                ),
                const SizedBox(height: 8),
                Text(
                  tr('Compact is a third smaller and reads about two points less exactly. In a browser it is the one the graphics card can run (WebGPU), and much faster there. Changing it downloads the other file.'),
                  style: muted,
                ),
                const SizedBox(height: 6),
                Text(tr('Graphics card is for a graphics card runtime (AMD\'s cannot run the quantised ones): not shrunk, reads like Exact.'), style: muted),
                if (service.glm.inUse != service.weights) ...[
                  const SizedBox(height: 6),
                  Text(
                    tr('Models run on the processor now, so Exact is used: it reads the same there, as fast, with about 1 GB less memory. The graphics card file is kept for when the card is used again.'),
                    key: const ValueKey('handwriting-weights-in-use'),
                    style: muted,
                  ),
                ],
              ],
            ]);
          },
        ),
        if (repository != null) _InkIndexSwitch(repository: repository!),
        if (repository != null) _PdfInkTextSwitch(repository: repository!),
        if (repository != null) _TrashKeepSetting(repository: repository!),
      ]);
}

/// Whether the handwriting of a note is read while it is open, so that the search finds it.
class _InkIndexSwitch extends StatefulWidget {
  final NoteRepository repository;
  const _InkIndexSwitch({required this.repository});

  @override
  State<_InkIndexSwitch> createState() => _InkIndexSwitchState();
}

class _InkIndexSwitchState extends State<_InkIndexSwitch> {
  bool _on = true;

  @override
  void initState() {
    super.initState();
    widget.repository.settings.get(inkIndexSetting).then((v) {
      if (mounted) setState(() => _on = v != '0');
    });
  }

  @override
  Widget build(BuildContext context) => SwitchListTile.adaptive(
        key: const ValueKey('index-handwriting'),
        contentPadding: EdgeInsets.zero,
        title: Text(tr('Make handwriting searchable')),
        subtitle: Text(tr('Reads the writing of a note while it is open, so that the search finds it. Notes that were not opened since can be read all at once by an automation (when the app starts).')),
        value: _on,
        onChanged: (v) {
          setState(() => _on = v);
          widget.repository.settings.set(inkIndexSetting, v ? '1' : '0');
        },
      );
}

/// How long a note stays in the trash before it is deleted for good (never: it stays until the trash is emptied).
class _TrashKeepSetting extends StatefulWidget {
  final NoteRepository repository;
  const _TrashKeepSetting({required this.repository});

  @override
  State<_TrashKeepSetting> createState() => _TrashKeepSettingState();
}

class _TrashKeepSettingState extends State<_TrashKeepSetting> {
  int _days = 30;

  @override
  void initState() {
    super.initState();
    widget.repository.trashKeepDays().then((d) {
      if (mounted) setState(() => _days = d);
    });
  }

  @override
  Widget build(BuildContext context) {
    final choices = {0, 7, 14, 30, 60, 90, _days}.toList()..sort();
    return ListTile(
      key: const ValueKey('trash-keep-days'),
      contentPadding: EdgeInsets.zero,
      title: Text(tr('Empty the trash by itself')),
      subtitle: Text(tr('Notes in the trash are deleted for good after this time. Checked when the app starts, at most once a day.')),
      trailing: DropdownButton<int>(
        value: _days,
        items: [for (final d in choices) DropdownMenuItem(value: d, child: Text.verbatim(d == 0 ? tr('Never') : tr('{n} days', {'n': d})))],
        onChanged: (v) {
          if (v == null) return;
          setState(() => _days = v);
          widget.repository.settings.set(trashKeepDaysKey, '$v');
        },
      ),
    );
  }
}

/// Whether an exported PDF has the text of the handwriting under it, so that a viewer can select and search it.
class _PdfInkTextSwitch extends StatefulWidget {
  final NoteRepository repository;
  const _PdfInkTextSwitch({required this.repository});

  @override
  State<_PdfInkTextSwitch> createState() => _PdfInkTextSwitchState();
}

class _PdfInkTextSwitchState extends State<_PdfInkTextSwitch> {
  bool _on = true;

  @override
  void initState() {
    super.initState();
    widget.repository.settings.get(pdfInkTextSetting).then((v) {
      if (mounted) setState(() => _on = v != '0');
    });
  }

  @override
  Widget build(BuildContext context) => SwitchListTile.adaptive(
        key: const ValueKey('pdf-handwriting-text'),
        contentPadding: EdgeInsets.zero,
        title: Text(tr('Make handwriting selectable in exported PDFs')),
        subtitle: Text(tr('Puts what the writing says under it, out of sight, so that a PDF viewer can select, copy and search it. What was not read yet is read while the PDF is made (up to a minute).')),
        value: _on,
        onChanged: (v) {
          setState(() => _on = v);
          widget.repository.settings.set(pdfInkTextSetting, v ? '1' : '0');
        },
      );
}

/// The text reader for pictures: which script, and the models.
class _OcrSettings extends StatelessWidget {
  final OcrService service;

  const _OcrSettings({required this.service});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: service,
        builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _ModelSettings(
            service: service,
            title: 'Text in pictures',
            description: 'Reads the printed text in a scanned page or a picture (scan from the picture button of a note). '
                'Reading happens on this device (PaddleOCR, Apache-2.0 licence); nothing is sent away.',
          ),
          const SizedBox(height: 12),
          Row(children: [
            const Text('Script'),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButton<OcrLanguage>(
                key: const ValueKey('ocr-language'),
                isExpanded: true,
                value: service.language,
                items: [for (final l in OcrLanguage.all) DropdownMenuItem(value: l, child: Text.verbatim(l.name, overflow: TextOverflow.ellipsis))],
                onChanged: service.status == HandwritingStatus.downloading ? null : (l) => service.setLanguage(l!),
              ),
            ),
          ]),
        ]),
      );
}

class _MathSettings extends StatelessWidget {
  final MathService service;

  const _MathSettings({required this.service});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: service,
        builder: (context, _) {
          final busy = service.status == HandwritingStatus.downloading;
          final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13);
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _ModelSettings(
              service: service,
              title: 'Formulas',
              description: 'Select a handwritten formula with the lasso and choose "Convert a handwritten formula to '
                  'LaTeX". Reading happens on this device; nothing is sent away.',
            ),
            AdvancedSection(children: [
            const SizedBox(height: 16),
            Text(tr('Which model reads the formulas'), style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final m in FormulaModel.values)
                ChoiceChip(
                  key: ValueKey('math-model-${m.name}'),
                  label: withRecommended(Text.verbatim(m == FormulaModel.texteller ? 'TexTeller' : 'Pix2Text'), m == FormulaModel.texteller),
                  selected: service.model == m,
                  onSelected: busy ? null : (_) => service.choose(m),
                ),
            ]),
            const SizedBox(height: 8),
            Text(
              service.model == FormulaModel.texteller
                  ? tr('TexTeller (Apache 2.0 licence) reads handwriting far better, but is bigger and slower. It suits a computer or a fast tablet.')
                  : tr('Pix2Text (MIT licence) is lighter and quicker, but made for printed formulas and poor at handwriting. Use it if the device is slow or short of memory.'),
              style: muted,
            ),
            if (service.model == FormulaModel.texteller) ...[
              const SizedBox(height: 16),
              Text(tr('Size of the model'), style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              FutureBuilder<List<Object>>(
                future: onnxAvailableAccelerators(),
                builder: (context, snap) => Wrap(spacing: 8, runSpacing: 8, children: [
                  // (the 16-bit encoder is for a graphics card: offered where the runtime found one, and when it is the one in use)
                  for (final w in TellerWeights.values.where((w) => w != TellerWeights.gpu || service.weights == w || service.recommendedWeights == w || (snap.data?.isNotEmpty ?? false)))
                    ChoiceChip(
                      key: ValueKey('math-weights-${w.name}'),
                      label: withRecommended(Text(_tellerWeightsLabel(w)), w == service.recommendedWeights),
                      selected: service.weights == w,
                      onSelected: busy ? null : (_) => service.setWeights(w),
                    ),
                ]),
              ),
                const SizedBox(height: 8),
              Text(
                tr('Graphics card is the encoder in 16 bits, for a graphics card runtime (AMD\'s cannot run the 8-bit one): twice the size, much quicker there, reads about as well. Changing it downloads the encoder. Full is the published encoder unchanged, in 32 bits: the largest, reads like the original, and the form a phone\'s accelerator can take most of.'),
                style: muted,
              ),
              if (service.weights == TellerWeights.gpu && service.installed) _TellerPlan(service: service),
              const SizedBox(height: 16),
              Text(tr('A second look at doubtful formulas'), style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final l in SecondLook.values)
                  ChoiceChip(
                    key: ValueKey('math-second-look-${l.id}'),
                    label: Text(switch (l) {
                      SecondLook.off => 'Never',
                      SecondLook.rarely => 'Rarely',
                      SecondLook.normal => 'Normal',
                      SecondLook.often => 'Often',
                    }),
                    selected: service.secondLook == l,
                    onSelected: (_) => service.chooseSecondLook(l),
                  ),
              ]),
              const SizedBox(height: 8),
              Text(
                tr('When the model is unsure of a formula, it reads it again with a thinner and a thicker pen and keeps the surest reading. Normal does this for about one formula in ten and reads about 2 points more right; Often is about three in ten; Never is the quickest.'),
                style: muted,
              ),
            ],
            ]),
          ]);
        },
      );
}


/// Which language the app is shown in: the device's, or one of its own.
class _LanguageSettings extends StatelessWidget {
  const _LanguageSettings();

  @override
  Widget build(BuildContext context) {
    final language = AppLanguage.instance;
    return ListenableBuilder(
      listenable: language,
      builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Language', style: PaperSection.style(context)),
        const SizedBox(height: 8),
        Text('The language of the menus and messages. By default the language of the device is used.',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13)),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final choice in ['system', ...AppLanguage.names.keys])
            ChoiceChip(
              key: ValueKey('language-$choice'),
              label: Text.verbatim(choice == 'system' ? tr('Device language') : AppLanguage.names[choice]!),
              selected: language.choice == choice,
              onSelected: (_) => language.choose(choice),
            ),
        ]),
      ]),
    );
  }
}

/// The day the weeks of the calendar start on: the language's way, or Monday, Sunday or Saturday.
class _FirstWeekdaySettings extends StatelessWidget {
  const _FirstWeekdaySettings();

  @override
  Widget build(BuildContext context) {
    final first = FirstWeekday.instance;
    final names = {'auto': tr('Automatic'), 'monday': weekdayName(1, short: false), 'sunday': weekdayName(7, short: false), 'saturday': weekdayName(6, short: false)};
    return ListenableBuilder(
      listenable: first,
      builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('First day of the week', style: PaperSection.style(context)),
        const SizedBox(height: 8),
        Text('Where the weeks of the calendar start. Automatic follows the language.',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13)),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final choice in FirstWeekday.choices)
            ChoiceChip(
              key: ValueKey('first-weekday-$choice'),
              label: Text.verbatim(names[choice]!),
              selected: first.choice == choice,
              onSelected: (_) => first.choose(choice),
            ),
        ]),
      ]),
    );
  }
}

/// The formula encoder on a graphics card that compiles for exact sizes (AMD): its picture is always the same size (448 x 448), so there is
/// nothing to pad and one plan to make; this makes it now (about 2 minutes, once) so that the first formula does not wait or read on the processor.
class _TellerPlan extends StatefulWidget {
  final MathService service;

  const _TellerPlan({required this.service});

  @override
  State<_TellerPlan> createState() => _TellerPlanState();
}

class _TellerPlanState extends State<_TellerPlan> {
  bool _working = false;
  bool _done = false;
  String? _error;

  Future<void> _make() async {
    setState(() {
      _working = true;
      _done = false;
      _error = null;
    });
    try {
      await widget.service.precompileEncoder();
      if (mounted) setState(() => _done = true);
    } catch (e) {
      if (mounted) setState(() => _error = userMessage(e));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13);
    return FutureBuilder<bool>(
      future: onnxNeedsFixedShapes(),
      builder: (context, snap) {
        if (snap.data != true) return const SizedBox.shrink();
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(height: 16),
          Text(tr('Plan for the graphics card'), style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Row(children: [
            OutlinedButton(key: const ValueKey('math-precompile'), onPressed: _working ? null : _make, child: Text(_working ? tr('Preparing...') : tr('Precompile the formula plan'))),
            if (_working) const Padding(padding: EdgeInsetsDirectional.only(start: 12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
          ]),
          const SizedBox(height: 8),
          Text(
            _done
                ? tr('Done: the plan is made and kept.')
                : tr('Formula pictures are always the same size, so there is nothing to pad and one plan to make. The graphics card works it out once (about 2 minutes) and keeps it; until then the first formula can wait.'),
            style: muted,
          ),
          if (_error != null) Text.verbatim(_error!, key: const ValueKey('math-precompile-error'), style: muted.copyWith(color: Theme.of(context).colorScheme.error)),
        ]);
      },
    );
  }
}

/// Turns the tabs of the settings to the one that [SettingsScreen.jumpTo] names.
class _TabJump extends StatefulWidget {
  final List<String> labels;
  final Widget child;
  const _TabJump({required this.labels, required this.child});

  @override
  State<_TabJump> createState() => _TabJumpState();
}

class _TabJumpState extends State<_TabJump> {
  @override
  void initState() {
    super.initState();
    SettingsScreen.jumpTo.addListener(_jump);
    WidgetsBinding.instance.addPostFrameCallback((_) => _jump());
  }

  @override
  void dispose() {
    SettingsScreen.jumpTo.removeListener(_jump);
    super.dispose();
  }

  void _jump() {
    final wanted = SettingsScreen.jumpTo.value;
    if (wanted == null || !mounted) return;
    final at = widget.labels.indexOf(wanted);
    final advanced = AdvancedScope.of(context);
    if (at < 0 && advanced != null && !advanced.value) {
      // (a tab of only advanced settings is left out while they are hidden: show them, and turn to it once it is there)
      advanced.value = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _jump());
      return;
    }
    SettingsScreen.jumpTo.value = null;
    if (at >= 0) DefaultTabController.of(context).animateTo(at);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
