# Home-screen widgets

One entry point on the Dart side, the same links on every platform.

* **Links.** Every tap on a widget, the Android quick-settings tile or an Android app shortcut opens the app with a `notation://` link:
  `notation://widget/new` (a new note), `notation://widget/search`, `notation://widget/task?id=<task id>` (the to-dos), and the existing
  `notation://capture` (quick capture). `parseLaunchAction` in `lib/navigation/navigation_requests.dart` turns the `widget` ones into a
  `LaunchActionRequest`, which the shell (`lib/screens/main_shell.dart`) shows; the capture link goes the way it always did.
* **Data.** `WidgetData` (`lib/home_widgets/widget_data.dart`) writes today's open to-dos (due today, overdue, or tomorrow, at most 20) as JSON
  through the method channel `notation/widgets` (`publish`) whenever a task changes. Android keeps the text in its preferences
  (`HomeWidgets.kt`), iOS in the App Group defaults (key `widget_tasks`). The widgets filter by their own clock, so after midnight they show
  the right day without the app running. Widgets never open the database. Nothing is written on other platforms.
* **Android.** `ButtonsWidget` (2x1, two buttons), `ActionsWidget` (4x2, buttons and today's to-dos, resizable), `NewNoteTile` (quick
  settings), and the shortcuts of the icon (`res/xml/shortcuts.xml`: New note, Quick note, Search). Colours are in `values/colors.xml` and
  `values-night/colors.xml`; strings in `values*/strings.xml` (en, de, fr, it, es).
* **iOS.** The sources are in `ios/NotationWidgets/` (SwiftUI, small and medium). `AppDelegate.swift` receives the
  channel. The Runner does **not** have the App Group `group.io.github.nfa04.notation` yet (in `Runner.entitlements` it would make
  every signed build fail until the provisioning profile has the capability); step 3 below adds it together with the target. Until then
  the app writes the to-dos to defaults nobody reads, which is harmless. **The widget target is not in
  `Runner.xcodeproj`** (a hand-edited project file is too easy to break); add it once in Xcode:

## Adding the widget target in Xcode (once, on a Mac)

1. Open `ios/Runner.xcworkspace`. File > New > Target > Widget Extension. Name it `NotationWidgets`, bundle id
   `io.github.nfa04.notation.NotationWidgets`, uncheck "Include Live Activity" and "Include Configuration App Intent". Do not activate a new scheme.
2. Xcode creates a folder with sample files: delete them (move to trash) and add the files of `ios/NotationWidgets/` instead (right-click the
   target's group > Add Files, target membership `NotationWidgets` only): `NotationWidgets.swift`, the five `*.lproj/Localizable.strings`,
   `Info.plist`, `NotationWidgets.entitlements`. In Build Settings of the target set *Info.plist File* to `NotationWidgets/Info.plist` and
   *Code Signing Entitlements* to `NotationWidgets/NotationWidgets.entitlements`; iOS Deployment Target the same as the Runner (**16.0** or later).

*(Note: unlike Android, which converts `ACTION_SEND` share intents into `notation://capture` links inside `MainActivity.kt`, iOS does not ship a Share Extension yet.)*
3. Signing & Capabilities: the Runner and the `NotationWidgets` target both need the capability **App Groups** with
   `group.io.github.nfa04.notation` (create the group in the developer account if it does not exist; the Runner's provisioning profile has to be
   regenerated with it).
4. Runner target > Build Phases: the *Embed Foundation Extensions* (or *Embed App Extensions*) phase must contain `NotationWidgets.appex`
   (Xcode adds it); drag the phase above *Thin Binary* if Xcode reports a dependency cycle.
5. Add the languages de, fr, it, es to the project's Localizations if they are not there yet (the Runner's strings are in the app itself).

Check on a device: add the widget (small and medium), tap each button (the app opens a new note, the quick-capture dialog, and a to-do opens
the to-do list), tick a to-do in the app and watch the medium widget update, and switch to dark mode.
