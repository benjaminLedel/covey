import AudioToolbox
import FirebaseCore
import FirebaseMessaging
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// Push notifications (#379): the permission, the device token for the
  /// instance, and the thread a tapped notification opens. The token is
  /// Firebase Messaging's (#431): the instance sends through FCM, which
  /// hands the notification to Apple with the APNs key of the app's Firebase
  /// project.
  private var push: FlutterMethodChannel?
  private var pendingToken: FlutterResult?
  /// Whether this build carries the app's Firebase project. Without its
  /// GoogleService-Info.plist, which whoever ships the app puts in, there is
  /// no push.
  private var firebase = false
  /// The FCM token last handed to Dart; a different one later is a refresh.
  private var handedOut: String?
  /// The agent of a notification tapped before Dart was listening — the
  /// app was started by the tap.
  private var launchAgent: String?
  /// An audio file transcribed into a note (#634): decoded here, recognised
  /// in Dart like a meeting (mobile/darwin/AudioFileDecoder.swift).
  private var audioFiles: AudioFileDecoder?
  /// A PDF's pages as pictures (#874, mobile/darwin/PdfPages.swift).
  private var pdf: PdfPages?
  /// Signing in with Apple or Google (#1019, mobile/darwin/SignInWindow.swift).
  private var signIn: SignInWindow?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    if Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil {
      FirebaseApp.configure()
      Messaging.messaging().delegate = self
      firebase = true
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let files = engineBridge.pluginRegistry.registrar(forPlugin: "CoveyAudioFile") {
      audioFiles = AudioFileDecoder(messenger: files.messenger())
    }
    if let pages = engineBridge.pluginRegistry.registrar(forPlugin: "CoveyPdf") {
      pdf = PdfPages(messenger: pages.messenger())
    }
    if let window = engineBridge.pluginRegistry.registrar(forPlugin: "CoveySignIn") {
      signIn = SignInWindow(messenger: window.messenger())
    }
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CoveyPush") else { return }
    let channel = FlutterMethodChannel(name: "covey/push", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
    push = channel
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "register":
      guard firebase else {
        return result(FlutterError(code: "unavailable", message: "this build has no Firebase configuration", details: nil))
      }
      // Asks once; afterwards the answer stands and only the Settings app
      // changes it.
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
        DispatchQueue.main.async {
          guard granted else { return result(FlutterError(code: "denied", message: nil, details: nil)) }
          self.pendingToken?(FlutterError(code: "superseded", message: nil, details: nil))
          self.pendingToken = result
          UIApplication.shared.registerForRemoteNotifications()
        }
      }
    case "timeZone":
      result(TimeZone.current.identifier)
    case "launchAgent":
      result(launchAgent)
      launchAgent = nil
    case "preview":
      // Plays a sound as the settings offer it (#381).
      let name = (call.arguments as? String ?? "").replacingOccurrences(of: ".caf", with: "")
      if name == "default" {
        AudioServicesPlayAlertSound(1007)
      } else if let url = Bundle.main.url(forResource: name, withExtension: "caf") {
        var id: SystemSoundID = 0
        AudioServicesCreateSystemSoundID(url as CFURL, &id)
        AudioServicesPlayAlertSoundWithCompletion(id) { AudioServicesDisposeSystemSoundID(id) }
      }
      result(nil)
    case "settle":
      let args = call.arguments as? [String: Any] ?? [:]
      settle(read: Set(args["read"] as? [String] ?? []), before: args["before"] as? Double ?? 0)
      result(nil)
    case "badge":
      let n = call.arguments as? Int ?? 0
      UNUserNotificationCenter.current().setBadgeCount(n) { _ in }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  override func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
    guard firebase else { return }
    // Told by hand, as swizzling is off (Info.plist); the FCM token that
    // comes back is what the instance keeps.
    Messaging.messaging().apnsToken = deviceToken
    Messaging.messaging().token { token, error in
      DispatchQueue.main.async {
        if let token {
          self.handedOut = token
          self.pendingToken?(token)
        } else {
          self.pendingToken?(FlutterError(code: "failed", message: error?.localizedDescription, details: nil))
        }
        self.pendingToken = nil
      }
    }
  }

  override func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    pendingToken?(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
    pendingToken = nil
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }

  /// The instance's silent message (#930): what was read or decided elsewhere
  /// leaves the notification centre, and the icon carries what is left. The
  /// system decides when it wakes the app for it.
  override func application(
    _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    guard let named = userInfo["withdraw"] as? String else { return completionHandler(.noData) }
    let ids = Set(named.split(separator: ",").map(String.init))
    let center = UNUserNotificationCenter.current()
    withdraw({ ids.contains($0.request.content.userInfo["id"] as? String ?? "") }) {
      guard let unread = userInfo["unread"] as? Int else { return completionHandler(.newData) }
      center.setBadgeCount(unread) { _ in completionHandler(.newData) }
    }
  }

  /// Takes back the messages of what has been read. A decision that waits
  /// stays, and so does what arrived after the instance was asked; one from
  /// an instance that names no ID says neither and is left alone.
  private func settle(read: Set<String>, before: Double) {
    withdraw({ notification in
      let info = notification.request.content.userInfo
      guard let id = info["id"] as? String, !id.isEmpty, (info["decision"] as? String ?? "").isEmpty,
        notification.date.timeIntervalSince1970 * 1000 < before
      else { return false }
      return read.contains(Self.target(info))
    }) {}
  }

  private func withdraw(_ gone: @escaping (UNNotification) -> Bool, then: @escaping () -> Void) {
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { shown in
      center.removeDeliveredNotifications(withIdentifiers: shown.filter(gone).map(\.request.identifier))
      DispatchQueue.main.async(execute: then)
    }
  }

  /// The agent's thread, or a conversation that is none (#440): Dart reads
  /// "conversation:<id>" as the latter.
  private static func target(_ info: [AnyHashable: Any]) -> String {
    let agent = info["agent_id"] as? String ?? ""
    let conversation = info["conversation_id"] as? String ?? ""
    return !agent.isEmpty ? agent : (!conversation.isEmpty ? "conversation:" + conversation : "")
  }

  // In front, a notification still shows: the thread it is about may not be
  // the one on the screen.
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list, .sound, .badge])
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let target = Self.target(response.notification.request.content.userInfo)
    if !target.isEmpty {
      if let push {
        push.invokeMethod("open", arguments: target)
      } else {
        launchAgent = target
      }
    }
    completionHandler()
  }
}

extension AppDelegate: MessagingDelegate {
  /// Firebase replaced the token: Dart registers again, and the instance
  /// forgets the old one when it is refused. The first token after a start
  /// is the one register answers with, and is not news.
  func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
    guard let fcmToken, let handedOut, fcmToken != handedOut else { return }
    DispatchQueue.main.async {
      self.handedOut = fcmToken
      self.push?.invokeMethod("token", arguments: fcmToken)
    }
  }
}
