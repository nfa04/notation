import Flutter
import Network
import UIKit
import WidgetKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  // whether the network is paid by the amount (a mobile network, a phone's hotspot) or the person asked for low data use
  private let paths = NWPathMonitor()
  private var metered: Bool?
  private var fastInk: FastInkOverlay?
  private var pencilHandler: PencilInteractionHandler?
  // an open locked note is on screen: the window is covered while the app is not in front, which is when its picture for the app switcher
  // is taken (lib/lock/screen_privacy.dart)
  private var privateScreen = false
  private var cover: UIView?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    _ = installNotationWindow()
    GeneratedPluginRegistrant.register(with: self)
    // reminders (flutter_local_notifications): lets a notification show while the app is open
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    }
    answerDeviceBudget()
    coverPrivateScreens()
    shareTasksWithWidgets()
    let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    installPenSupport()
    return launched
  }

  private func coverPrivateScreens() {
    guard let registrar = self.registrar(forPlugin: "NotationPrivacy") else { return }
    let channel = FlutterMethodChannel(name: "notation/privacy", binaryMessenger: registrar.messenger())
    watchForegroundForCover()
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "private", let args = call.arguments as? [String: Any] else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.privateScreen = args["on"] as? Bool ?? false
      result(nil)
    }
  }

  // (heard as notifications: they come with and without scenes, and nothing of FlutterAppDelegate has to be overridden)
  private func watchForegroundForCover() {
    NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      guard let self = self, self.privateScreen, self.cover == nil, let window = self.window else { return }
      let view = UIView(frame: window.bounds)
      view.backgroundColor = UIColor.systemBackground
      view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      window.addSubview(view)
      self.cover = view
    }
    NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      self?.cover?.removeFromSuperview()
      self?.cover = nil
    }
  }

  // swaps the storyboard UIWindow for NotationWindow so plugins and FastInk see it consistently
  private func installNotationWindow() -> NotationWindow? {
    guard let existingWindow = self.window else { return nil }
    if let existing = existingWindow as? NotationWindow {
      return existing
    }
    let root = existingWindow.rootViewController
    let replacement = NotationWindow(frame: existingWindow.frame)
    replacement.windowScene = existingWindow.windowScene
    replacement.backgroundColor = existingWindow.backgroundColor
    replacement.tintColor = existingWindow.tintColor
    existingWindow.rootViewController = nil
    existingWindow.isHidden = true
    replacement.rootViewController = root
    self.window = replacement
    replacement.makeKeyAndVisible()
    return replacement
  }

  // installs NotationWindow (for observing raw Apple Pencil touches without consuming them), the Metal FastInk overlay
  // (lib/ink/fast_ink.dart), and UIPencilInteraction gestures (lib/ink/apple_pencil.dart)
  private func installPenSupport() {
    guard let notationWindow = installNotationWindow() else { return }

    guard let flutterVC = notationWindow.rootViewController as? FlutterViewController else { return }
    let messenger = flutterVC.binaryMessenger

    if fastInk == nil {
      let overlay = FastInkOverlay()
      overlay.attach(to: notationWindow)
      fastInk = overlay
    }
    notationWindow.fastInk = fastInk

    if let fastInk = fastInk {
      let fastInkChannel = FlutterMethodChannel(name: "notation/fastink", binaryMessenger: messenger)
      fastInkChannel.setMethodCallHandler { [weak fastInk] call, result in
        guard let fastInk = fastInk else {
          result(false)
          return
        }
        switch call.method {
        case "available":
          result(fastInk.available())
        case "begin":
          guard let args = call.arguments as? [String: Any] else {
            result(false)
            return
          }
          let color = (args["color"] as? NSNumber)?.uint32Value ?? 0
          let width = (args["width"] as? NSNumber)?.doubleValue ?? 1.0
          let scale = (args["scale"] as? NSNumber)?.doubleValue ?? 1.0
          let pixelRatio = (args["pixelRatio"] as? NSNumber)?.doubleValue ?? 1.0
          let sensitivity = (args["sensitivity"] as? NSNumber)?.doubleValue ?? 0.0
          let curve = (args["curve"] as? NSNumber)?.doubleValue ?? 0.0
          let tilt = (args["tilt"] as? NSNumber)?.doubleValue ?? 0.0
          var clipRect: CGRect?
          if let clip = args["clipRect"] as? [String: Any],
             let x = (clip["x"] as? NSNumber)?.doubleValue,
             let y = (clip["y"] as? NSNumber)?.doubleValue,
             let w = (clip["width"] as? NSNumber)?.doubleValue,
             let h = (clip["height"] as? NSNumber)?.doubleValue,
             x.isFinite, y.isFinite, w.isFinite, h.isFinite,
             w > 0, h > 0 {
            clipRect = CGRect(x: x * pixelRatio, y: y * pixelRatio, width: w * pixelRatio, height: h * pixelRatio)
          }
          result(
            fastInk.begin(
              line: (args["line"] as? NSNumber)?.intValue ?? 0,
              color: color,
              width: width,
              scale: scale,
              pixelRatio: pixelRatio,
              sensitivity: sensitivity,
              curve: curve,
              tilt: tilt,
              clipRect: clipRect
            )
          )
        case "end":
          fastInk.end(line: ((call.arguments as? [String: Any])?["line"] as? NSNumber)?.intValue ?? 0)
          result(nil)
        case "cancel":
          fastInk.cancel()
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }

    if pencilHandler == nil {
      let handler = PencilInteractionHandler(messenger: messenger)
      handler.attach(to: flutterVC.view)
      pencilHandler = handler
    }
  }

  // today's to-dos for the home-screen widgets (lib/home_widgets/widget_data.dart): kept in the defaults of the App Group, which the widget
  // extension (ios/NotationWidgets) reads; the widgets are asked to draw again
  private func shareTasksWithWidgets() {
    guard let registrar = self.registrar(forPlugin: "NotationWidgets") else { return }
    let channel = FlutterMethodChannel(name: "notation/widgets", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "publish", let args = call.arguments as? [String: Any], let json = args["json"] as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      UserDefaults(suiteName: "group.io.github.nfa04.notation")?.set(json, forKey: "widget_tasks")
      if #available(iOS 14.0, *) { WidgetCenter.shared.reloadAllTimelines() }
      result(nil)
    }
  }

  // the battery and the network, for a live session (lib/collab/device_budget.dart): a device that is low or metered does not take over
  // hosting
  private func answerDeviceBudget() {
    paths.pathUpdateHandler = { [weak self] path in
      let value = path.isExpensive || path.isConstrained
      DispatchQueue.main.async { self?.metered = value }
    }
    paths.start(queue: DispatchQueue.global(qos: .utility))
    guard let registrar = self.registrar(forPlugin: "NotationDevice") else { return }
    let channel = FlutterMethodChannel(name: "notation/device", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "budget" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let device = UIDevice.current
      device.isBatteryMonitoringEnabled = true
      var answer: [String: Any] = [:]
      if device.batteryLevel >= 0 { answer["percent"] = Int((device.batteryLevel * 100).rounded()) }
      switch device.batteryState {
      case .charging, .full: answer["charging"] = true
      case .unplugged: answer["charging"] = false
      default: break
      }
      if let metered = self?.metered { answer["metered"] = metered }
      result(answer)
    }
  }
}
