import Flutter
import Network
import UIKit
import WidgetKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  // whether the network is paid by the amount (a mobile network, a phone's hotspot) or the person asked for low data use
  private let paths = NWPathMonitor()
  private var metered: Bool?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    // reminders (flutter_local_notifications): lets a notification show while the app is open
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    }
    answerDeviceBudget()
    shareTasksWithWidgets()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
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
