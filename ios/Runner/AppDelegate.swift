import FirebaseCore
import FirebaseMessaging
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Firebase first, so the APNs token below always has somewhere to go;
    // Firebase.initializeApp() in main.dart then finds it already set up.
    if FirebaseApp.app() == nil {
      FirebaseApp.configure()
    }
    // Lets a notification the app posts itself (a push that arrived while the
    // app was open — see PushService._showInTray) show as a banner.
    UNUserNotificationCenter.current().delegate = self
    // Ask iOS for this phone's APNs token now. The plugins register only once
    // the Flutter engine is up — after launch, with the scene-based app — so
    // firebase_messaging's own launch-time request never ran, no APNs token
    // came, and without one Firebase has no token and joins no topic.
    application.registerForRemoteNotifications()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // The APNs token, straight to Firebase. Firebase's own swizzling does this
  // too, but it hooks the app delegate as it is at Firebase's start, which in
  // the scene-based app can be after iOS has already answered.
  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    Messaging.messaging().apnsToken = deviceToken
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "JusticelandScreenBroadcast") {
      ScreenBroadcastEvents.shared.attach(messenger: registrar.messenger())
    }
  }
}

/// Screen sharing in a video call runs in BroadcastExtension, a separate
/// process. It signals the app through Darwin notifications when the user
/// actually starts sharing in iOS's picker, and when sharing stops (the red
/// status-bar pill, Control Center); these are passed on to Dart over
/// `justiceland/broadcast` as "started" / "stopped" — see
/// lib/core/platform/screen_broadcast.dart.
final class ScreenBroadcastEvents {
  static let shared = ScreenBroadcastEvents()

  private static let started = "iOS_BroadcastStarted"
  private static let stopped = "iOS_BroadcastStopped"

  private var channel: FlutterMethodChannel?
  private var observing = false

  func attach(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "justiceland/broadcast", binaryMessenger: messenger)
    guard !observing else { return }
    observing = true
    let center = CFNotificationCenterGetDarwinNotifyCenter()
    let observer = Unmanaged.passUnretained(self).toOpaque()
    for name in [ScreenBroadcastEvents.started, ScreenBroadcastEvents.stopped] {
      CFNotificationCenterAddObserver(
        center,
        observer,
        { _, observer, name, _, _ in
          guard let observer = observer, let name = name else { return }
          let events = Unmanaged<ScreenBroadcastEvents>.fromOpaque(observer).takeUnretainedValue()
          events.forward(name.rawValue as String)
        },
        name as CFString,
        nil,
        .deliverImmediately
      )
    }
  }

  private func forward(_ name: String) {
    let event = name == ScreenBroadcastEvents.started ? "started" : "stopped"
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod(event, arguments: nil)
    }
  }
}
