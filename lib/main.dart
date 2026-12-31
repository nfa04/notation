import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:material_symbols_icons/symbols.dart';

import 'app_services.dart';
import 'bootstrap/platform_init.dart';
import 'bootstrap/service_wiring.dart';
import 'bootstrap/storage_init.dart';
import 'citations/citation_service.dart';
import 'features/feature.dart';
import 'ink/adapter_auto_training.dart';
import 'l10n/generated/app_localizations.g.dart';
import 'l10n/language.dart';
import 'llm/onnx_chat_provider.dart';
import 'screens/dashboard_view.dart' show welcomeNoteKey;
import 'screens/intro_look.dart';
import 'screens/intro_models.dart';
import 'screens/intro_screen.dart';
import 'screens/main_shell.dart';
import 'style/accessibility.dart';
import 'style/app_theme.dart';
import 'style/paper_look.dart';
import 'style/platform_look.dart';
import 'templates/welcome_note.dart';
import 'util/error_log.dart';
import 'util/user_message.dart';
import 'widgets/notation_logo.dart' show BrandAccent;

export 'bootstrap/platform_init.dart' show startupMarks;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initPlatformAndErrors();
  try {
    final setUp = Stopwatch()..start();
    await _start();
    // (in the log of a release build too: how long the app took to be ready, on a device that is not a fast desktop)
    debugPrint('The app was set up in ${setUp.elapsedMilliseconds} ms');
  } catch (e, stack) {
    // (the database would not open, a service would not load: say so, instead of a window that stays empty)
    debugPrint('The app could not start: $e\n$stack');
    unawaited(ErrorLog.instance.record(e, stack, context: 'start'));
    runApp(_StartFailed(error: userMessage(e)));
  }
}

/// Shown when the app could not start (see [main]).
class _StartFailed extends StatelessWidget {
  final String error;

  const _StartFailed({required this.error});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Notation',
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Symbols.error_outline, size: 40),
                      const SizedBox(height: 16),
                      Text('Notation could not start', style: Theme.of(context).textTheme.headlineSmall),
                      const SizedBox(height: 8),
                      const Text('Nothing was deleted. Close the app and open it again; if this keeps happening, '
                          'make sure the device has free storage and that this is not an older version of the app than the one that last ran.'),
                      const SizedBox(height: 16),
                      SelectableText(error, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

/// Opens the database, wires the services and starts the app.
///
/// In two waves before the first frame (settings needed before drawing, then everything else in parallel), then post-frame
/// services that are not on the first screen.
Future<void> _start() async {
  final clock = Stopwatch()..start();
  void mark(String step) => startupMarks[step] = clock.elapsedMilliseconds;
  final storage = await openStorageAndCoreSettings(mark: mark);
  final wired = await wireAppServices(storage, mark: mark);
  runApp(NotationApp(services: wired.services));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    mark('first-frame');
    unawaited(wired.startLate());
  });
}

/// The app: the theme, language and accessibility settings around the first screen (the intro, then [MainShellNavigation]).
/// Every service is made in [main] and handed down from here, so tests can build the app with fakes.
class NotationApp extends StatelessWidget {
  final AppServices services;

  const NotationApp({super.key, required this.services});

  AppTheme get appTheme => services.appTheme;
  AccessibilitySettings? get accessibility => services.accessibility;

  ColorScheme _scheme(Brightness b) => accessibility?.scheme(appTheme.accent, b) ?? ColorScheme.fromSeed(seedColor: appTheme.accent, brightness: b);

  /// [t] in the look of the platform (iOS or Material) and then with the accessibility settings, which come last so they win.
  ThemeData _themed(ThemeData t) {
    t = paperLook(t, highContrast: accessibility?.highContrast ?? false);
    if (appTheme.look.isIos) t = iosLook(t);
    return accessibility?.theme(t) ?? t;
  }

  @override
  Widget build(BuildContext context) {
    // the accent colour the user picked colours the whole app
    return AppScope(
      services: services,
      child: ListenableBuilder(
        listenable: Listenable.merge([appTheme, AppLanguage.instance, ?accessibility]),
        builder: (context, _) => MaterialApp(
          title: 'Notation',
          locale: AppLanguage.instance.locale,
          supportedLocales: AppLanguage.supportedLocales,
          localizationsDelegates: [
            if (AppLocalizations.delegate.isSupported(AppLanguage.instance.locale)) AppLocalizations.delegate, // (it has no texts for the language that stands in for a right-to-left one)
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          debugShowCheckedModeBanner: false,
          builder: (context, child) {
            var page = child!;
            if (accessibility != null) page = MediaQuery(data: accessibility!.apply(MediaQuery.of(context)), child: page);
            final citations = services.citations;
            page = Listener(behavior: HitTestBehavior.translucent, onPointerDown: (_) => AppActivity.touch(), onPointerMove: (_) => AppActivity.touch(), onPointerSignal: (_) => AppActivity.touch(), child: page); // (the training of the adapter waits for quiet)
            return citations == null ? page : CitationScope(service: citations, child: page);
          },
          theme: _themed(ThemeData(
            useMaterial3: true,
            colorScheme: _scheme(Brightness.light),
            extensions: [BrandAccent(appTheme.accent)],
          )),
          darkTheme: _themed(ThemeData(
            useMaterial3: true,
            colorScheme: _scheme(Brightness.dark),
            extensions: [BrandAccent(appTheme.accent)],
          )),
          home: ListenableBuilder(
            listenable: services.profile ?? appTheme,
            builder: (context, _) {
              final profile = services.profile, features = services.features;
              return profile != null && features != null && !profile.introDone
                  // the first time the app opens: a name, what it is used for, the tools
                  ? IntroScreen(profile: profile, features: features, sync: services.sync, settings: services.repository.settings, smart: _introSmart(services), look: IntroLook(theme: services.appTheme, stylus: services.stylus), welcome: (tools) => _welcomeNote(services, tools, firstStart: !profile.introSeen))
                  : const MainShellNavigation();
            },
          ),
        ),
      ),
    );
  }
}

/// Whether the device is on mobile data only (no Wi-Fi, no cable). A system that cannot tell (Linux without NetworkManager, say) says no.
Future<bool> _onMobileData() async {
  try {
    final kinds = await Connectivity().checkConnectivity();
    return kinds.contains(ConnectivityResult.mobile) && !kinds.contains(ConnectivityResult.wifi) && !kinds.contains(ConnectivityResult.ethernet);
  } catch (_) {
    return false;
  }
}

/// What the intro asks about the AI features: the switch and the models that can be downloaded for them (null: no switch).
IntroSmart? _introSmart(AppServices services) {
  final aiSwitch = services.aiSwitch;
  if (aiSwitch == null) return null;
  final chat = services.ai?.providers.whereType<OnnxChatProvider>().firstOrNull;
  final loads = services.loads;
  return IntroSmart(aiSwitch: aiSwitch, onMobileData: _onMobileData, loaded: loads == null ? null : () => loads.editor.done, models: [
    if (services.handwriting != null)
      IntroModel(
        id: 'handwriting',
        title: 'Handwriting to text',
        description: 'Turns what you write by hand into text, to search and copy.',
        icon: Symbols.text_snippet,
        service: services.handwriting!,
        wantedFor: const {Feature.handwriting},
      ),
    if (services.math != null)
      IntroModel(
        id: 'maths',
        title: 'Formulas and maths check',
        description: 'Reads handwritten formulas and marks your working line by line.',
        icon: Symbols.rule,
        service: services.math!,
        wantedFor: const {Feature.checkMaths},
      ),
    // (the model the assistant really uses: the chat model on the device, not the small one that titles tasks)
    if (chat != null)
      IntroModel(
        id: 'assistant',
        title: 'Assistant',
        description: 'Answers questions about a note and summarises it. A big download, so it is only on if you tick it.',
        icon: Symbols.auto_awesome,
        service: chat,
      ),
  ]);
}

/// The note of the intro that shows the tools (it is there in the list when the app opens).
Future<void> _welcomeNote(AppServices services, Set<Feature> tools, {bool firstStart = false}) async {
  final repository = services.repository;
  // (at the first start a device that already has notes (linked to another, or filled by an import) does not get one more)
  if (firstStart && (await repository.listNotes()).isNotEmpty) return;
  final id = await repository.createNote(title: tr('Welcome to Notation'));
  final note = (await repository.loadNote(id))!;
  fillWelcomeNote(note, tools);
  await repository.saveNote(note);
  await repository.settings.set(welcomeNoteKey, id); // (the dashboard greets a first visit, not a "welcome back", while it is the only note)
}
