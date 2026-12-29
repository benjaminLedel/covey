import AVFoundation
import ApplicationServices
import AudioToolbox
import Cocoa
import Intents
import CoreAudio
import FlutterMacOS
import NaturalLanguage
import UserNotifications

class MainFlutterWindow: NSWindow {
  private var flow: FlowBridge?
  private var chrome: FlutterMethodChannel?
  private var systemAudio: FlutterEventChannel?
  private let systemAudioHandler = SystemAudioHandler()
  private var camera: FlutterMethodChannel?
  private let cameraSheet = CameraSheet()
  private var notices: LocalNotices?
  private var voice: SpeechVoice?
  private var audioFiles: AudioFileDecoder?
  private var pdf: PdfPages?
  private var signIn: SignInWindow?
  private var corner: CornerBirds?

  /// The name the window's frame is kept under in the user defaults.
  private static let frameName = "covey.main"

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    // The window opens where and as large as it was left. On a first start
    // it is large enough for the sidebar, the list, a conversation and the
    // agent's sheet beside it - the 800 x 600 of the template shows three of
    // the four - and no larger than the screen it opens on.
    self.minSize = NSSize(width: 380, height: 480)
    if !self.setFrameUsingName(MainFlutterWindow.frameName) {
      let screen = (self.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
      let size = NSSize(width: min(1180, screen.width), height: min(780, screen.height))
      let origin = NSPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2)
      self.setFrame(NSRect(origin: origin, size: size), display: true)
    }
    self.setFrameAutosaveName(MainFlutterWindow.frameName)
    // Closing the window hides it: the app keeps answering the dictation
    // shortcut (#355), and the Dock icon brings it back.
    self.isReleasedWhenClosed = false

    // One unified bar (#356): the content runs under a transparent title
    // bar, and an empty toolbar gives it the height of Finder's or Mail's,
    // so the traffic lights sit in the app's own top bar.
    self.styleMask.insert(.fullSizeContentView)
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    let toolbar = NSToolbar(identifier: "covey")
    toolbar.showsBaselineSeparator = false
    self.toolbar = toolbar
    self.toolbarStyle = .unified

    RegisterGeneratedPlugins(registry: flutterViewController)
    flow = FlowBridge(messenger: flutterViewController.engine.binaryMessenger)
    systemAudio = FlutterEventChannel(name: "covey/system-audio", binaryMessenger: flutterViewController.engine.binaryMessenger)
    systemAudio?.setStreamHandler(systemAudioHandler)
    chrome = FlutterMethodChannel(name: "covey/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    chrome?.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "metrics":
        // The bar's height and where the traffic lights end, in the
        // Flutter view's coordinates (points from the top left).
        let bar = self.frame.height - self.contentLayoutRect.height
        let zoom = self.standardWindowButton(.zoomButton)?.frame
        result(["height": Double(bar), "lightsRight": Double((zoom?.maxX ?? 70) + 12)])
      case "drag":
        // The Flutter view takes every click, the title bar's included:
        // the app's empty bar areas move the window instead.
        if let event = NSApp.currentEvent { self.performDrag(with: event) }
        result(nil)
      case "zoom":
        self.performZoom(nil)
        result(nil)
      case "activate":
        NSApp.activate(ignoringOtherApps: true)
        self.makeKeyAndOrderFront(nil)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // Notifications (#379): the Mac app runs anyway, so it shows local ones
    // itself rather than through Apple's push service.
    notices = LocalNotices(messenger: flutterViewController.engine.binaryMessenger)

    // A call's voice (#494): the agent's replies spoken by the system's
    // synthesiser, on the Mac.
    voice = SpeechVoice(messenger: flutterViewController.engine.binaryMessenger)

    // An audio file transcribed into a note (#634): decoded here, recognised
    // in Dart like a meeting (mobile/darwin/AudioFileDecoder.swift).
    audioFiles = AudioFileDecoder(messenger: flutterViewController.engine.binaryMessenger)

    // A PDF's pages as pictures (#874, mobile/darwin/PdfPages.swift).
    pdf = PdfPages(messenger: flutterViewController.engine.binaryMessenger)

    // Signing in with Apple or Google (#1019, mobile/darwin/SignInWindow.swift).
    signIn = SignInWindow(messenger: flutterViewController.engine.binaryMessenger)

    // The birds in a corner of the screen (#913).
    corner = CornerBirds(messenger: flutterViewController.engine.binaryMessenger) { [weak self] in
      NSApp.activate(ignoringOtherApps: true)
      self?.makeKeyAndOrderFront(nil)
    }

    // The profile photo (#377): the Mac has no system camera screen to
    // borrow, so the app opens a small camera sheet of its own.
    camera = FlutterMethodChannel(name: "covey/camera", binaryMessenger: flutterViewController.engine.binaryMessenger)
    camera?.setMethodCallHandler { [weak self] call, result in
      guard let self, call.method == "capture" else { return result(FlutterMethodNotImplemented) }
      let args = call.arguments as? [String: String] ?? [:]
      self.cameraSheet.capture(over: self, take: args["take"] ?? "Take", cancel: args["cancel"] ?? "Cancel", result: result)
    }

    super.awakeFromNib()
  }
}

/// Local notifications on the Mac (#379): Dart says what is new, this
/// shows it, and a click opens the thread.
final class LocalNotices: NSObject, UNUserNotificationCenterDelegate {
  private let channel: FlutterMethodChannel
  /// The sound a preview plays. Held here: an NSSound nobody holds is
  /// freed at once and falls silent before it is heard.
  private var playing: NSSound?
  /// Held while notifications are on (#418): App Nap throttles the timers of
  /// an app nobody is looking at, and the app's look for answers is such a
  /// timer — exactly when a notification is needed, it came minutes late or
  /// not before the app was woken. Idle sleep stays allowed.
  private var watching: NSObjectProtocol?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "covey/push", binaryMessenger: messenger)
    super.init()
    UNUserNotificationCenter.current().delegate = self
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "timeZone":
      result(TimeZone.current.identifier)
    case "authorize":
      if watching == nil {
        watching = ProcessInfo.processInfo.beginActivity(
          options: [.userInitiatedAllowingIdleSystemSleep], reason: "covey watches for answers")
      }
      // Answers what the system allows, for the diagnostic log: whether
      // notifications show at all, and whether they may make a sound.
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
        UNUserNotificationCenter.current().getNotificationSettings { settings in
          DispatchQueue.main.async {
            result([
              "granted": granted,
              "alert": settings.alertSetting == .enabled,
              "sound": settings.soundSetting == .enabled,
            ])
          }
        }
      }
    case "notify":
      let args = call.arguments as? [String: Any] ?? [:]
      let content = UNMutableNotificationContent()
      content.title = args["title"] as? String ?? ""
      content.body = args["body"] as? String ?? ""
      // The sound the person chose (#381): a file in the bundle, the
      // system's, or none.
      // covey's own sounds the app plays itself: macOS takes a named sound
      // for a local notification without complaint and then often plays
      // nothing. Only while the person allows notification sounds.
      switch args["sound"] as? String ?? "default" {
      case "": content.sound = nil
      case "default": content.sound = .default
      case let name:
        content.sound = nil
        UNUserNotificationCenter.current().getNotificationSettings { settings in
          guard settings.soundSetting == .enabled else { return }
          DispatchQueue.main.async { self.play(name) }
        }
      }
      // The agent's face as the picture (#420), drawn by the app into a
      // file of its own; the system moves it into its store.
      if let image = args["image"] as? String, !image.isEmpty,
        let face = try? UNNotificationAttachment(
          identifier: "face", url: URL(fileURLWithPath: image), options: [UNNotificationAttachmentOptionsTypeHintKey: "public.png"])
      {
        content.attachments = [face]
      }
      let agent = args["agent"] as? String ?? ""
      content.threadIdentifier = agent
      content.userInfo = ["agent_id": agent]
      // A message from somebody (#420): with the agent as the sender, macOS
      // shows its face where the app icon stands and the covey mark as a
      // badge on it. Needs the communication notifications capability; where
      // it is missing, the notification goes out as it was.
      var shown: UNNotificationContent = content
      if let image = args["face"] as? String, !image.isEmpty,
        let data = FileManager.default.contents(atPath: image)
      {
        let sender = INPerson(
          personHandle: INPersonHandle(value: agent, type: .unknown), nameComponents: nil,
          displayName: content.title, image: INImage(imageData: data), contactIdentifier: nil,
          customIdentifier: agent)
        let intent = INSendMessageIntent(
          recipients: nil, outgoingMessageType: .outgoingMessageText, content: content.body,
          speakableGroupName: nil, conversationIdentifier: agent, serviceName: nil, sender: sender,
          attachments: nil)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.donate(completion: nil)
        if let updated = try? content.updating(from: intent) { shown = updated }
      }
      let request = UNNotificationRequest(identifier: args["id"] as? String ?? UUID().uuidString, content: shown, trigger: nil)
      UNUserNotificationCenter.current().add(request) { error in
        DispatchQueue.main.async { result(error?.localizedDescription) }
      }
    case "settle":
      // What was read elsewhere leaves the notification centre (#930); what
      // arrived after the instance was asked stays.
      let args = call.arguments as? [String: Any] ?? [:]
      let read = Set(args["read"] as? [String] ?? [])
      let before = args["before"] as? Double ?? 0
      let center = UNUserNotificationCenter.current()
      center.getDeliveredNotifications { shown in
        let gone = shown.filter {
          read.contains($0.request.content.userInfo["agent_id"] as? String ?? "")
            && $0.date.timeIntervalSince1970 * 1000 < before
        }
        center.removeDeliveredNotifications(withIdentifiers: gone.map(\.request.identifier))
      }
      result(nil)
    case "badge":
      let n = call.arguments as? Int ?? 0
      NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
      result(nil)
    case "launchAgent":
      result(nil)
    case "stopWatching":
      if let w = watching { ProcessInfo.processInfo.endActivity(w) }
      watching = nil
      result(nil)
    case "preview":
      // Plays a sound as the settings offer it.
      let name = call.arguments as? String ?? ""
      if name == "default" {
        NSSound.beep()
      } else {
        play(name)
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Plays one of the bundle's sounds, holding it until it has played.
  private func play(_ file: String) {
    let name = file.replacingOccurrences(of: ".caf", with: "")
    guard let url = Bundle.main.url(forResource: name, withExtension: "caf") else { return }
    playing?.stop()
    playing = NSSound(contentsOf: url, byReference: true)
    playing?.play()
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list, .sound])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if let agent = response.notification.request.content.userInfo["agent_id"] as? String {
      NSApp.activate(ignoringOtherApps: true)
      NSApp.windows.first { $0 is MainFlutterWindow }?.makeKeyAndOrderFront(nil)
      channel.invokeMethod("open", arguments: agent)
    }
    completionHandler()
  }
}

/// The camera sheet for the profile photo (#377): a mirrored preview, one
/// button that takes the picture, one that cancels. Answers the JPEG, nil
/// when cancelled, or the error "denied" when the camera is not allowed.
final class CameraSheet: NSObject, AVCapturePhotoCaptureDelegate {
  private let session = AVCaptureSession()
  private let output = AVCapturePhotoOutput()
  private var sheet: NSWindow?
  private var parent: NSWindow?
  private var result: FlutterResult?

  func capture(over window: NSWindow, take: String, cancel: String, result: @escaping FlutterResult) {
    guard self.result == nil else { return result(FlutterError(code: "busy", message: nil, details: nil)) }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      open(over: window, take: take, cancel: cancel, result: result)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { ok in
        DispatchQueue.main.async {
          if ok {
            self.open(over: window, take: take, cancel: cancel, result: result)
          } else {
            result(FlutterError(code: "denied", message: nil, details: nil))
          }
        }
      }
    default:
      result(FlutterError(code: "denied", message: nil, details: nil))
    }
  }

  private func open(over window: NSWindow, take: String, cancel: String, result: @escaping FlutterResult) {
    guard let device = AVCaptureDevice.default(for: .video),
      let input = try? AVCaptureDeviceInput(device: device)
    else { return result(FlutterError(code: "unavailable", message: "no camera", details: nil)) }
    session.beginConfiguration()
    session.sessionPreset = .photo
    session.inputs.forEach { session.removeInput($0) }
    if session.canAddInput(input) { session.addInput(input) }
    if !session.outputs.contains(output), session.canAddOutput(output) { session.addOutput(output) }
    // The picture as the preview shows it: mirrored, as a mirror would.
    if let conn = output.connection(with: .video), conn.isVideoMirroringSupported {
      conn.automaticallyAdjustsVideoMirroring = false
      conn.isVideoMirrored = true
    }
    session.commitConfiguration()

    let w: CGFloat = 480, h: CGFloat = 360, bar: CGFloat = 56
    let content = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h + bar))
    let preview = NSView(frame: NSRect(x: 0, y: bar, width: w, height: h))
    preview.wantsLayer = true
    let layer = AVCaptureVideoPreviewLayer(session: session)
    layer.videoGravity = .resizeAspectFill
    layer.frame = preview.bounds
    if let conn = layer.connection, conn.isVideoMirroringSupported {
      conn.automaticallyAdjustsVideoMirroring = false
      conn.isVideoMirrored = true
    }
    preview.layer?.addSublayer(layer)
    content.addSubview(preview)

    let shoot = NSButton(title: take, target: self, action: #selector(shoot))
    shoot.bezelStyle = .rounded
    shoot.keyEquivalent = "\r"
    let stop = NSButton(title: cancel, target: self, action: #selector(dismiss))
    stop.bezelStyle = .rounded
    stop.keyEquivalent = "\u{1b}"
    shoot.sizeToFit()
    stop.sizeToFit()
    shoot.frame.origin = NSPoint(x: w - shoot.frame.width - 16, y: (bar - shoot.frame.height) / 2)
    stop.frame.origin = NSPoint(x: shoot.frame.minX - stop.frame.width - 8, y: (bar - stop.frame.height) / 2)
    content.addSubview(shoot)
    content.addSubview(stop)

    let sheet = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
    sheet.contentView = content
    self.sheet = sheet
    self.parent = window
    self.result = result
    window.beginSheet(sheet)
    DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
  }

  @objc private func shoot() {
    let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
    output.capturePhoto(with: settings, delegate: self)
  }

  @objc private func dismiss() { finish(nil) }

  func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
    let data = photo.fileDataRepresentation()
    DispatchQueue.main.async { self.finish(data) }
  }

  private func finish(_ data: Data?) {
    DispatchQueue.global(qos: .utility).async { self.session.stopRunning() }
    if let sheet { parent?.endSheet(sheet) }
    sheet = nil
    parent = nil
    result?(data.map { FlutterStandardTypedData(bytes: $0) })
    result = nil
  }
}

/// Dictate anywhere (#355), the native half: the floating panel that shows
/// what is heard, the Accessibility permission, and putting the text into
/// the app that has the focus. The shortcut, the recording and the
/// recognition are Dart's.
final class FlowBridge {
  private let channel: FlutterMethodChannel
  private let panel = FlowPanel()

  private lazy var status = ActivityStatusItem { [weak self] action in
    self?.channel.invokeMethod("statusAction", arguments: action)
  }

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "covey/flow", binaryMessenger: messenger)
    let capsule = FlutterMethodChannel(name: "covey/flow/capsule", binaryMessenger: messenger)
    panel.onAction = { capsule.invokeMethod($0, arguments: nil) }
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
  }

  /// Apps whose content is never read — not for dictation's context, not
  /// for the activity log (#363): password managers and the system's
  /// keychain. Only the fact that one was in front is recorded.
  private static let excluded: Set<String> = [
    "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
    "com.bitwarden.desktop", "com.dashlane.dashlanephonefinal", "com.lastpass.LastPass", "org.keepassxc.keepassxc",
    "com.apple.systempreferences",
  ]

  /// Chromium browsers and Electron apps build their accessibility tree only
  /// when asked to (AXManualAccessibility); without it they show no address
  /// and no field.
  private static let chromium: Set<String> = [
    "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser",
    "com.vivaldi.Vivaldi", "com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.VSCode",
    "com.hnc.Discord", "notion.id", "com.linear",
  ]
  private var enabledTrees: Set<pid_t> = []

  /// One sample for the activity log (#363): what `focus` reads, plus the
  /// app's bundle id, the page's address where there is one, and how long
  /// the person has been idle.
  private func sample() -> [String: Any] {
    let idle = CGEventSource.secondsSinceLastEventType(
      .combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    guard let app = NSWorkspace.shared.frontmostApplication else { return ["idle": idle] }
    let bundle = app.bundleIdentifier ?? ""
    if Self.excluded.contains(bundle) {
      return ["idle": idle, "app": app.localizedName ?? "", "bundle": bundle, "excluded": true]
    }
    if AXIsProcessTrusted(), Self.chromium.contains(bundle), !enabledTrees.contains(app.processIdentifier) {
      let el = AXUIElementCreateApplication(app.processIdentifier)
      AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
      enabledTrees.insert(app.processIdentifier)
    }
    var out = focus()
    out["idle"] = idle
    out["bundle"] = bundle
    if AXIsProcessTrusted(), let url = pageAddress(app) { out["url"] = url }
    return out
  }

  /// The address of the page in the front window: the first element below
  /// it that has one (a browser's web area), a few levels deep at most.
  private func pageAddress(_ app: NSRunningApplication) -> String? {
    func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
      var v: AnyObject?
      return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }
    let appElement = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(appElement, 0.25)
    guard let window = attr(appElement, kAXFocusedWindowAttribute) else { return nil }
    var queue: [(AXUIElement, Int)] = [(window as! AXUIElement, 0)]
    var visited = 0
    while !queue.isEmpty && visited < 400 {
      let (el, depth) = queue.removeFirst()
      visited += 1
      if let url = attr(el, kAXURLAttribute) {
        if let u = url as? URL, u.scheme == "http" || u.scheme == "https" { return u.absoluteString }
        if let s = url as? String, s.hasPrefix("http") { return s }
      }
      if depth < 8, let children = attr(el, kAXChildrenAttribute) as? [AXUIElement] {
        queue.append(contentsOf: children.map { ($0, depth + 1) })
      }
    }
    return nil
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "trusted":
      result(AXIsProcessTrusted())
    case "askTrust":
      let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
      result(AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary))
    case "openAccessibilitySettings":
      if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
        NSWorkspace.shared.open(url)
      }
      result(nil)
    case "frontmostApp":
      result(NSWorkspace.shared.frontmostApplication?.localizedName)
    case "focus":
      result(focus())
    case "sample":
      result(sample())
    case "timeZone":
      result(TimeZone.current.identifier)
    case "status":
      status.update(args)
      result(nil)
    case "show":
      panel.show(cancel: args["cancel"] as? String ?? "", done: args["done"] as? String ?? "")
      result(nil)
    case "update":
      panel.update(
        text: args["text"] as? String ?? "",
        level: (args["levels"] as? [Double])?.last ?? 0,
        busy: args["busy"] as? Bool ?? false)
      result(nil)
    case "hide":
      panel.hide()
      result(nil)
    case "insert":
      result(insert(args["text"] as? String ?? ""))
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Where the text is going (#362), read when the shortcut is pressed:
  /// the app, its window's title, the focused field's kind and label, and
  /// the text around the insertion point — up to 600 characters before and
  /// 200 after. A secure text field (a password) yields nothing but the
  /// flag that it is one.
  private func focus() -> [String: Any] {
    var out: [String: Any] = [:]
    guard let app = NSWorkspace.shared.frontmostApplication else { return out }
    out["app"] = app.localizedName ?? ""
    if Self.excluded.contains(app.bundleIdentifier ?? "") {
      out["secure"] = true
      return out
    }
    guard AXIsProcessTrusted() else { return out }

    func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
      var v: AnyObject?
      return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }
    let appElement = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(appElement, 0.25)
    if let window = attr(appElement, kAXFocusedWindowAttribute) {
      out["window"] = attr(window as! AXUIElement, kAXTitleAttribute) as? String ?? ""
    }
    guard let focused = attr(appElement, kAXFocusedUIElementAttribute) else { return out }
    let el = focused as! AXUIElement
    let role = attr(el, kAXRoleAttribute) as? String ?? ""
    let subrole = attr(el, kAXSubroleAttribute) as? String ?? ""
    if subrole == kAXSecureTextFieldSubrole {
      out["secure"] = true
      return out
    }
    let label = [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue"]
      .compactMap { attr(el, $0) as? String }
      .first { !$0.isEmpty } ?? ""
    let kind = attr(el, kAXRoleDescriptionAttribute) as? String ?? role
    out["field"] = [kind, label].filter { !$0.isEmpty }.joined(separator: " · ")

    if let value = attr(el, kAXValueAttribute) as? String,
       let rangeValue = attr(el, kAXSelectedTextRangeAttribute) {
      var range = CFRange()
      if AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) {
        let ns = value as NSString
        let start = min(max(range.location, 0), ns.length)
        let end = min(start + max(range.length, 0), ns.length)
        let from = max(0, start - 600)
        out["before"] = ns.substring(with: NSRange(location: from, length: start - from))
        out["after"] = ns.substring(with: NSRange(location: end, length: min(200, ns.length - end)))
      }
    }
    return out
  }

  /// Puts [text] where the cursor is: onto the pasteboard, then ⌘V into the
  /// frontmost app. What the pasteboard held before is put back once the
  /// paste has been read — unless something else has written to it since.
  private func insert(_ text: String) -> Bool {
    guard AXIsProcessTrusted(), !text.isEmpty else { return false }
    let pb = NSPasteboard.general
    let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { item in
      let copy = NSPasteboardItem()
      for type in item.types {
        if let data = item.data(forType: type) { copy.setData(data, forType: type) }
      }
      return copy
    }
    pb.clearContents()
    pb.setString(text, forType: .string)
    let ours = pb.changeCount

    let source = CGEventSource(stateID: .combinedSessionState)
    let v: CGKeyCode = 9  // the V key; the same position on QWERTY and QWERTZ
    let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true)
    let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
    down?.flags = .maskCommand
    up?.flags = .maskCommand
    down?.post(tap: .cghidEventTap)
    up?.post(tap: .cghidEventTap)

    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
      guard pb.changeCount == ours, !saved.isEmpty else { return }
      pb.clearContents()
      pb.writeObjects(saved)
    }
    return true
  }
}

/// A round button on the capsule. It takes the click although its panel is
/// never the key window, and shows that the pointer is over it.
final class CapsuleButton: NSView {
  var onClick: (() -> Void)?
  var isEnabled = true { didSet { refresh() } }
  private let filled: Bool
  private let image = NSImageView()
  private var over = false { didSet { refresh() } }

  init(symbol: String, filled: Bool) {
    self.filled = filled
    super.init(frame: .zero)
    wantsLayer = true
    image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 12, weight: .bold))
    image.contentTintColor = filled ? .black : .white
    image.autoresizingMask = [.width, .height]
    addSubview(image)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    refresh()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func refresh() {
    let white: CGFloat = filled ? (over ? 1 : 0.9) : (over ? 0.32 : 0.16)
    layer?.backgroundColor = NSColor.white.withAlphaComponent(white).cgColor
    alphaValue = isEnabled ? 1 : 0.35
  }

  override func layout() {
    super.layout()
    image.frame = bounds
    layer?.cornerRadius = bounds.height / 2
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
  }

  override func mouseEntered(with event: NSEvent) { over = true }
  override func mouseExited(with event: NSEvent) { over = false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  override func mouseDown(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {
    if isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
  }
  override func accessibilityPerformPress() -> Bool {
    guard isEnabled else { return false }
    onClick?()
    return true
  }
}

/// A small capsule at the bottom of the screen (#355, #358): the voice as a
/// living waveform, and the words once there are some. It floats above every
/// app and every Space and never becomes key — the text is for the app that
/// has the focus, and a click on one of its two buttons (#976: drop it, put it
/// in) leaves the focus there too. It starts as the waveform alone and
/// widens when words arrive; it rises in and sinks out.
final class FlowPanel {
  private let panel: NSPanel
  private let glass = NSVisualEffectView()
  /// Liquid Glass where the system has it (macOS 26 and later); typed as
  /// NSView so the app still runs on older systems.
  private var liquid: NSView?
  private let content = NSView()
  private let wave = WaveView()
  private let label = NSTextField(wrappingLabelWithString: "")
  private let icon = NSImageView()
  private let cancel = CapsuleButton(symbol: "xmark", filled: false)
  private let done = CapsuleButton(symbol: "checkmark", filled: true)

  /// A click on a button: `cancel` or `done`.
  var onAction: ((String) -> Void)?

  private static let height: CGFloat = 48
  /// A button at either end, and the wave with its icon between them.
  private static let button: CGFloat = 30
  private static let edge: CGFloat = 9
  private static let compactWidth: CGFloat = 2 * pad + lead + waveWidth
  private static let maxWidth: CGFloat = 620
  private static let waveWidth: CGFloat = 92
  /// The target app's icon, left of the wave: where the text goes.
  private static let iconSide: CGFloat = 24
  private static let iconGap: CGFloat = 10
  private static var lead: CGFloat { iconSide + iconGap }
  private static let pad: CGFloat = edge + button + 14
  private static let gap: CGFloat = 12
  private static let maxLines = 5
  private static let font = NSFont.systemFont(ofSize: 14, weight: .medium)
  private static var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) + 3 }
  private var text = ""
  private var bottom: CGFloat = 0

  init() {
    panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: Self.compactWidth, height: Self.height),
      styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered, defer: true)
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    panel.hasShadow = true
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hidesOnDeactivate = false
    cancel.onClick = { [weak self] in self?.onAction?("cancel") }
    done.onClick = { [weak self] in self?.onAction?("done") }

    // Dark in light and dark mode alike, as the system's own HUDs are: the
    // capsule is an instrument, not a window.
    glass.material = .hudWindow
    glass.appearance = NSAppearance(named: .vibrantDark)
    glass.state = .active
    glass.blendingMode = .behindWindow
    // Blending behind the window ignores the layer's corner radius — the
    // material fills the whole rectangle, and its corners show as pale
    // patches. A mask image is what clips it (#360); the border and the
    // shadow follow the same shape.
    glass.wantsLayer = true
    glass.maskImage = Self.mask(radius: Self.height / 2)
    glass.autoresizingMask = [.width, .height]
    glass.frame = panel.contentLayoutRect

    label.font = Self.font
    label.textColor = NSColor.white.withAlphaComponent(0.92)
    label.maximumNumberOfLines = 0
    label.alphaValue = 0

    if #available(macOS 26.0, *) {
      // Liquid Glass (#361): the system's own material, refracting what is
      // behind it. Tinted dark, so white bars and text read on any
      // background — the capsule stays an instrument over bright pages too.
      let g = NSGlassEffectView()
      g.cornerRadius = Self.height / 2
      g.tintColor = NSColor.black.withAlphaComponent(0.4)
      g.appearance = NSAppearance(named: .darkAqua)
      g.frame = panel.contentLayoutRect
      g.autoresizingMask = [.width, .height]
      content.frame = g.bounds
      content.autoresizingMask = [.width, .height]
      content.addSubview(icon)
      content.addSubview(wave)
      content.addSubview(label)
      content.addSubview(cancel)
      content.addSubview(done)
      g.contentView = content
      panel.contentView = g
      liquid = g
    } else {
      glass.addSubview(icon)
      glass.addSubview(wave)
      glass.addSubview(label)
      glass.addSubview(cancel)
      glass.addSubview(done)
      panel.contentView = glass
    }
  }

  /// What the text needs: one line as wide as it is, or up to five lines at
  /// full width — and beyond that the end of it, "…" in front: the end is
  /// what is being said now.
  private func measure(_ full: String) -> (shown: String, size: NSSize) {
    let maxLabel = Self.maxWidth - Self.pad - Self.lead - Self.waveWidth - Self.gap - Self.pad
    let attrs: [NSAttributedString.Key: Any] = [.font: Self.font]
    func height(_ s: String) -> CGFloat {
      ceil(NSAttributedString(string: s, attributes: attrs).boundingRect(
        with: NSSize(width: maxLabel, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }
    let oneLine = ceil(NSAttributedString(string: full, attributes: attrs).size().width) + 4
    if oneLine <= maxLabel { return (full, NSSize(width: oneLine, height: Self.lineHeight)) }
    let limit = Self.lineHeight * CGFloat(Self.maxLines)
    if height(full) <= limit { return (full, NSSize(width: maxLabel, height: height(full))) }
    // The longest tail that fits, found by halving; cut at a word.
    let chars = Array(full)
    var lo = 0, hi = chars.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if height("…" + String(chars[mid...])) <= limit { hi = mid } else { lo = mid + 1 }
    }
    var tail = String(chars[lo...])
    if let space = tail.firstIndex(of: " "), tail.distance(from: tail.startIndex, to: space) < 20 {
      tail = String(tail[tail.index(after: space)...])
    }
    let shown = "…" + tail
    return (shown, NSSize(width: maxLabel, height: height(shown)))
  }

  private func frame(for size: NSSize?) -> NSRect {
    let width: CGFloat, height: CGFloat
    if let size {
      width = Self.pad + Self.lead + Self.waveWidth + Self.gap + size.width + Self.pad
      height = max(Self.height, size.height + 24)
    } else {
      width = Self.compactWidth
      height = Self.height
    }
    let mouse = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    let f = screen?.visibleFrame ?? .zero
    return NSRect(x: f.midX - width / 2, y: bottom, width: width, height: height)
  }

  private func layout(_ rect: NSRect, labelSize: NSSize?) {
    let waveH = Self.height - 20
    // Icon and wave stay at the bottom, beside the last line; the text grows
    // upwards.
    let groupX = labelSize == nil ? (rect.width - Self.lead - Self.waveWidth) / 2 : Self.pad
    icon.frame = NSRect(
      x: groupX, y: (Self.height - Self.iconSide) / 2, width: Self.iconSide, height: Self.iconSide)
    wave.frame = NSRect(x: groupX + Self.lead, y: 10, width: Self.waveWidth, height: waveH)
    if let size = labelSize {
      label.frame = NSRect(
        x: Self.pad + Self.lead + Self.waveWidth + Self.gap, y: (rect.height - size.height) / 2,
        width: size.width, height: size.height)
    }
    let y = (Self.height - Self.button) / 2
    cancel.frame = NSRect(x: Self.edge, y: y, width: Self.button, height: Self.button)
    done.frame = NSRect(x: rect.width - Self.edge - Self.button, y: y, width: Self.button, height: Self.button)
    let radius = min(Self.height / 2, rect.height / 2)
    if radius != maskRadius {
      maskRadius = radius
      if #available(macOS 26.0, *), let g = liquid as? NSGlassEffectView {
        g.cornerRadius = radius
      } else {
        glass.maskImage = Self.mask(radius: radius)
      }
    }
    panel.invalidateShadow()
  }

  private var maskRadius: CGFloat = 0

  /// A rounded rectangle that stretches in the middle and keeps its corners:
  /// the shape of the capsule at any size, with a hairline edge.
  private static func mask(radius: CGFloat) -> NSImage {
    let side = radius * 2 + 1
    let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
  }

  func show(cancel cancelLabel: String, done doneLabel: String) {
    for (button, name) in [(cancel, cancelLabel), (done, doneLabel)] {
      button.toolTip = name
      button.setAccessibilityLabel(name)
    }
    done.isEnabled = true
    panel.ignoresMouseEvents = false
    icon.image = NSWorkspace.shared.frontmostApplication?.icon
    text = ""
    label.stringValue = ""
    label.alphaValue = 0
    let mouse = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    bottom = (screen?.visibleFrame.minY ?? 0) + 52
    var rect = frame(for: nil)
    panel.setFrame(rect, display: false)
    layout(rect, labelSize: nil)
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    wave.start()
    bottom += 12
    rect = frame(for: nil)
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.28
      ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.0)
      panel.animator().alphaValue = 1
      panel.animator().setFrame(rect, display: true)
    }
  }

  func update(text newText: String, level: Double, busy: Bool) {
    wave.busy = busy
    // Loading, or being cleaned up: there is nothing to put in yet, or it is
    // on its way. Dropping it stays possible.
    done.isEnabled = !busy
    wave.push(level)
    guard newText != text else { return }
    let wasEmpty = text.isEmpty
    text = newText
    let measured: (shown: String, size: NSSize)? = newText.isEmpty ? nil : measure(newText)
    label.stringValue = measured?.shown ?? ""
    let rect = frame(for: measured?.size)
    let old = panel.frame
    // Growing is animated; the shrinking of a line that whisper re-reads
    // shorter is not worth a jitter.
    if abs(rect.width - old.width) > 6 || abs(rect.height - old.height) > 2 {
      if rect.width >= old.width || rect.height != old.height || newText.isEmpty {
        NSAnimationContext.runAnimationGroup { ctx in
          ctx.duration = 0.2
          ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
          panel.animator().setFrame(rect, display: true)
        }
        layout(rect, labelSize: measured?.size)
      } else {
        layout(old, labelSize: measured.map { NSSize(width: old.width - (rect.width - $0.size.width), height: $0.size.height) })
      }
    } else {
      layout(old, labelSize: measured?.size)
    }
    if wasEmpty != newText.isEmpty {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.18
        label.animator().alphaValue = newText.isEmpty ? 0 : 1
      }
    }
  }

  func hide() {
    panel.ignoresMouseEvents = true
    bottom -= 12
    let rect = NSRect(x: panel.frame.minX, y: bottom, width: panel.frame.width, height: panel.frame.height)
    NSAnimationContext.runAnimationGroup({ ctx in
      ctx.duration = 0.2
      ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
      panel.animator().alphaValue = 0
      panel.animator().setFrame(rect, display: true)
    }, completionHandler: { [panel, wave] in
      panel.orderOut(nil)
      wave.stop()
    })
  }
}

/// The voice as bars that breathe with it: drawn sixty times a second, each
/// bar easing towards the level — quick up, slow down — shaped higher in the
/// middle, and each with a sway of its own so the whole looks alive rather
/// than stepped. Busy (the text is being cleaned up), a calm wave runs
/// through instead.
final class WaveView: NSView {
  var busy = false
  private var target: Double = 0
  private var level: Double = 0
  private var bars: [CALayer] = []
  private var heights: [Double] = []
  private var timer: Timer?
  private var t: Double = 0
  private let count = 13
  private let phases: [Double] = (0..<13).map { _ in Double.random(in: 0..<(2 * .pi)) }
  private let speeds: [Double] = (0..<13).map { _ in Double.random(in: 5.5...9.5) }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    for _ in 0..<count {
      let bar = CALayer()
      bar.backgroundColor = NSColor.white.cgColor
      bar.cornerCurve = .continuous
      layer?.addSublayer(bar)
      bars.append(bar)
      heights.append(0)
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func push(_ value: Double) { target = min(max(value, 0), 1) }

  func start() {
    level = 0
    target = 0
    t = 0
    timer?.invalidate()
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func stop() {
    timer?.invalidate()
    timer = nil
  }

  private func tick() {
    t += 1.0 / 60
    // Attack fast, release slow: speech lifts the bars at once, and a pause
    // lets them settle instead of dropping.
    let k = target > level ? 0.45 : 0.08
    level += (target - level) * k
    let w = bounds.width, h = bounds.height
    let gap: CGFloat = 3.5
    let barW = (w - gap * CGFloat(count - 1)) / CGFloat(count)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for i in 0..<count {
      let x = Double(i) / Double(count - 1)  // 0…1
      let bell = exp(-pow((x - 0.5) / 0.28, 2))  // higher in the middle
      var v: Double
      if busy {
        v = 0.18 + 0.22 * (0.5 + 0.5 * sin(t * 5 - Double(i) * 0.55))
      } else {
        let sway = 0.6 + 0.4 * sin(t * speeds[i] + phases[i])
        v = 0.12 + 0.88 * level * bell * sway
      }
      heights[i] += (v - heights[i]) * 0.35
      let bh = max(barW, CGFloat(heights[i]) * h)
      let bar = bars[i]
      bar.frame = CGRect(x: CGFloat(i) * (barW + gap), y: (h - bh) / 2, width: barW, height: bh)
      bar.cornerRadius = barW / 2
      bar.opacity = Float(0.55 + 0.45 * min(1, heights[i] * 2.2))
    }
    CATransaction.commit()
  }
}

/// The menu-bar item of the activity log (#363): visible while it records,
/// so recording is never silent, with pause and off one click away. The
/// strings come from Dart, in the app's language.
final class ActivityStatusItem {
  private var item: NSStatusItem?
  private let onAction: (String) -> Void
  private var targets: [ActionTarget] = []

  init(onAction: @escaping (String) -> Void) { self.onAction = onAction }

  /// covey's signet for the menu bar: the three birds of the app icon
  /// (lib/mark.dart), without the tile, as a template image — macOS colours
  /// it for a light or dark menu bar.
  static let mark: NSImage = {
    let birds: [[CGFloat]] = [
      [7.0, 15.0, 9.75, 11.8, 12.5, 15.0, 15.25, 11.8, 18.0, 15.0],
      [3.5, 10.0, 5.5, 7.7, 7.5, 10.0, 9.5, 7.7, 11.5, 10.0],
      [13.0, 8.0, 14.5, 6.3, 16.0, 8.0, 17.5, 6.3, 19.0, 8.0],
    ]
    let image = NSImage(size: NSSize(width: 20, height: 18), flipped: true) { _ in
      let path = NSBezierPath()
      // The birds' box is x 3.5…19, y 6.3…15: centred in the image.
      let dx: CGFloat = -1.25, dy: CGFloat = -1.65
      func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x + dx, y: y + dy) }
      // A quadratic curve as the cubic NSBezierPath draws.
      func quad(from a: NSPoint, control q: NSPoint, to b: NSPoint) {
        path.curve(
          to: b,
          controlPoint1: NSPoint(x: a.x + 2 / 3 * (q.x - a.x), y: a.y + 2 / 3 * (q.y - a.y)),
          controlPoint2: NSPoint(x: b.x + 2 / 3 * (q.x - b.x), y: b.y + 2 / 3 * (q.y - b.y)))
      }
      for b in birds {
        let start = p(b[0], b[1]), mid = p(b[4], b[5]), end = p(b[8], b[9])
        path.move(to: start)
        quad(from: start, control: p(b[2], b[3]), to: mid)
        quad(from: mid, control: p(b[6], b[7]), to: end)
      }
      path.lineWidth = 1.9
      path.lineCapStyle = .round
      path.lineJoinStyle = .round
      NSColor.black.setStroke()
      path.stroke()
      return true
    }
    image.isTemplate = true
    return image
  }()

  func update(_ args: [String: Any]) {
    guard args["visible"] as? Bool == true else {
      if let item { NSStatusBar.system.removeStatusItem(item) }
      item = nil
      return
    }
    if item == nil {
      item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    }
    let paused = args["paused"] as? Bool == true
    item?.button?.image = Self.mark
    item?.button?.image?.accessibilityDescription = args["title"] as? String
    // Paused, the birds go pale — still there, visibly not recording.
    item?.button?.appearsDisabled = paused

    let menu = NSMenu()
    let head = NSMenuItem(title: args["title"] as? String ?? "", action: nil, keyEquivalent: "")
    head.isEnabled = false
    menu.addItem(head)
    menu.addItem(.separator())
    targets = []
    for (key, id) in [("pause", "pause"), ("resume", "resume"), ("review", "review"), ("off", "off")] {
      guard let title = args[key] as? String, !title.isEmpty else { continue }
      let target = ActionTarget { [weak self] in self?.onAction(id) }
      targets.append(target)
      let mi = NSMenuItem(title: title, action: #selector(ActionTarget.fire), keyEquivalent: "")
      mi.target = target
      menu.addItem(mi)
    }
    item?.menu = menu
  }
}

final class ActionTarget: NSObject {
  private let run: () -> Void
  init(_ run: @escaping () -> Void) { self.run = run }
  @objc func fire() { run() }
}

/// The Mac's own audio for a meeting (#364): what the Mac plays — the other
/// side of a call in Teams, Zoom or Meet — taken with a Core Audio process
/// tap, converted to 16 kHz mono PCM16 and handed to Dart as it comes.
/// Listening starts the tap, cancelling stops it; macOS asks once for the
/// permission to record other apps' audio.
final class SystemAudioHandler: NSObject, FlutterStreamHandler {
  private var tap: AnyObject?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    guard #available(macOS 14.4, *) else {
      return FlutterError(code: "unsupported", message: "the Mac's audio needs macOS 14.4 or later", details: nil)
    }
    let t = SystemAudioTap()
    do {
      try t.start { data in
        DispatchQueue.main.async { events(FlutterStandardTypedData(bytes: data)) }
      }
    } catch {
      t.stop()
      return FlutterError(code: "tap", message: "\(error)", details: nil)
    }
    tap = t
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    if #available(macOS 14.4, *) { (tap as? SystemAudioTap)?.stop() }
    tap = nil
    return nil
  }
}

@available(macOS 14.4, *)
final class SystemAudioTap {
  private var tapID = AudioObjectID(kAudioObjectUnknown)
  private var aggregateID = AudioObjectID(kAudioObjectUnknown)
  private var procID: AudioDeviceIOProcID?
  private let queue = DispatchQueue(label: "work.covey.system-audio")

  struct Failure: Error, CustomStringConvertible {
    let step: String
    let status: OSStatus
    var description: String { "\(step) failed (\(status))" }
  }

  private static func check(_ status: OSStatus, _ step: String) throws {
    if status != noErr { throw Failure(step: step, status: status) }
  }

  private static func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) throws {
    var address = AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<T>.size)
    try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value), "reading property \(selector)")
  }

  func start(onChunk: @escaping (Data) -> Void) throws {
    // Everything the Mac plays, mixed to stereo; covey itself plays nothing.
    let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
    description.uuid = UUID()
    description.muteBehavior = .unmuted
    description.isPrivate = true
    description.name = "covey meeting"
    try Self.check(AudioHardwareCreateProcessTap(description, &tapID), "creating the tap")

    // The tap is read through a private aggregate device on the output.
    var output = AudioObjectID(kAudioObjectUnknown)
    try Self.property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, &output)
    var outputUID: CFString = "" as CFString
    try Self.property(output, kAudioDevicePropertyDeviceUID, &outputUID)
    let aggregate: [String: Any] = [
      kAudioAggregateDeviceNameKey: "covey meeting",
      kAudioAggregateDeviceUIDKey: UUID().uuidString,
      kAudioAggregateDeviceMainSubDeviceKey: outputUID as String,
      kAudioAggregateDeviceIsPrivateKey: true,
      kAudioAggregateDeviceIsStackedKey: false,
      kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID as String]],
      kAudioAggregateDeviceTapListKey: [[
        kAudioSubTapDriftCompensationKey: true,
        kAudioSubTapUIDKey: description.uuid.uuidString,
      ]],
    ]
    try Self.check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "creating the device")

    var format = AudioStreamBasicDescription()
    try Self.property(tapID, kAudioTapPropertyFormat, &format)
    guard let inFormat = AVAudioFormat(streamDescription: &format),
      let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
      let converter = AVAudioConverter(from: inFormat, to: outFormat)
    else { throw Failure(step: "setting up the conversion", status: -1) }

    try Self.check(
      AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, _, _, _ in
        guard let buffer = AVAudioPCMBuffer(pcmFormat: inFormat, bufferListNoCopy: input, deallocator: nil),
          buffer.frameLength > 0,
          let out = AVAudioPCMBuffer(
            pcmFormat: outFormat,
            frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 16000 / inFormat.sampleRate) + 32)
        else { return }
        var fed = false
        converter.convert(to: out, error: nil) { _, status in
          if fed {
            status.pointee = .noDataNow
            return nil
          }
          fed = true
          status.pointee = .haveData
          return buffer
        }
        if out.frameLength > 0, let samples = out.int16ChannelData?[0] {
          onChunk(Data(bytes: samples, count: Int(out.frameLength) * 2))
        }
      }, "reading the device")
    try Self.check(AudioDeviceStart(aggregateID, procID), "starting the device")
  }

  func stop() {
    if aggregateID != kAudioObjectUnknown {
      AudioDeviceStop(aggregateID, procID)
      if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
      AudioHardwareDestroyAggregateDevice(aggregateID)
      aggregateID = AudioObjectID(kAudioObjectUnknown)
    }
    procID = nil
    if tapID != kAudioObjectUnknown {
      AudioHardwareDestroyProcessTap(tapID)
      tapID = AudioObjectID(kAudioObjectUnknown)
    }
  }
}

/// The agent's voice in a call. It is the organisation's voice provider
/// (#497): its MP3 streams in through Dart, is decoded here as it arrives
/// ("decode"), and comes back as samples, which an AVAudioPlayerNode plays
/// in the order they come. Only without a provider does AVSpeechSynthesizer
/// speak what Dart hands over (#494), reporting back when it starts,
/// reaches a word, and ends — the face moves its mouth on the words.
/// NaturalLanguage tells which language a reply is in, so it is spoken in a
/// voice of that language.
///
/// For the played samples, "started" is reported when the first plays,
/// "finished" when the last marked as such has been played, "cancelled"
/// when it was stopped.
///
/// Beside the voice, two players of their own (#500), mixed with it rather
/// than replacing it: the call's short sounds ("earcon"), and what plays
/// while the agent thinks ("filler", looped with `loop` — the typing,
/// #526), which fades out when the reply begins. Neither reports events:
/// Dart knows how long each lasts.
///
/// The call's microphone runs on the same engine (#507): "micStart" turns on
/// Apple's voice processing on its input node — echo cancellation against
/// what the engine plays, noise suppression, automatic gain — and streams
/// the processed input, 16 kHz mono Float32, on `covey/voice/mic`.
/// "micStop" (mute) removes the tap and keeps voice processing; "micRelease"
/// (hang-up) stops the engine a moment later and starts from a fresh one, so
/// the microphone is closed and playback is plain again. What the system's
/// synthesiser says does not pass through the engine and is not cancelled.
final class SpeechVoice: NSObject, AVSpeechSynthesizerDelegate {
  private let channel: FlutterMethodChannel
  private let synth = AVSpeechSynthesizer()
  /// Replaced by a fresh one when a call releases the microphone.
  private var engine = AVAudioEngine()
  private let micChannel: FlutterEventChannel
  private let mic = MicSink()
  /// Voice processing on the engine's input: not asked yet, on, or failed
  /// (the microphone then runs plain on the same engine).
  private enum Processing { case off, on, failed(String) }
  private var processing = Processing.off
  private var tapped = false
  private var releaseLater: DispatchWorkItem?
  private var configObserver: NSObjectProtocol?
  private let player = AVAudioPlayerNode()
  private var playerFormat: AVAudioFormat?
  private let fillerPlayer = AVAudioPlayerNode()
  private var fillerFormat: AVAudioFormat?
  private var fillerFade: Timer?
  private let earconPlayer = AVAudioPlayerNode()
  private var earconFormat: AVAudioFormat?
  /// The utterance being played, how many of its buffers are still queued,
  /// and whether its last buffer has come.
  private var playing = 0
  private var queued = 0
  private var lastQueued = false
  /// The decoder of a compressed stream per utterance: the voice provider's
  /// MP3.
  private var decoders: [Int: StreamDecoder] = [:]
  /// Which of Dart's requests an utterance is, so a late "cancelled" of the
  /// previous one does not end the next.
  private var ids: [ObjectIdentifier: Int] = [:]

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "covey/voice", binaryMessenger: messenger)
    micChannel = FlutterEventChannel(name: "covey/voice/mic", binaryMessenger: messenger)
    super.init()
    synth.delegate = self
    micChannel.setStreamHandler(mic)
    observe()
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
  }

  // MARK: The call's microphone (#507)

  struct MicFailure: Error, CustomStringConvertible {
    let description: String
  }

  /// Watches the engine for a route or device change, which stops it.
  private func observe() {
    if let o = configObserver { NotificationCenter.default.removeObserver(o) }
    configObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { [weak self] _ in self?.configurationChanged() }
  }

  private func micStart(_ result: @escaping FlutterResult) {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized:
      break
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
        DispatchQueue.main.async {
          guard let self else { return result(nil) }
          if granted {
            self.micStart(result)
          } else {
            result(FlutterError(code: "denied", message: "the microphone is not allowed", details: nil))
          }
        }
      }
      return
    default:
      return result(FlutterError(code: "denied", message: "the microphone is not allowed", details: nil))
    }
    releaseLater?.cancel()
    releaseLater = nil
    do {
      try openMic()
      result(micInfo())
    } catch {
      NSLog("covey call: the microphone did not start: \(error)")
      removeTap()
      result(FlutterError(code: "mic", message: "\(error)", details: nil))
    }
  }

  /// Turns voice processing on (once per call), taps the input and makes
  /// sure the engine runs. Voice processing can only change while the
  /// engine is stopped; it changes the output's format too, so the mixer is
  /// connected to the output again.
  private func openMic() throws {
    if case .off = processing {
      if engine.isRunning { engine.stop() }
      do {
        try engine.inputNode.setVoiceProcessingEnabled(true)
        processing = .on
        engine.inputNode.isVoiceProcessingAGCEnabled = true
        if #available(macOS 14.0, *) {
          // Other audio on the Mac (music, a video) as loud as the API lets
          // it stay.
          engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
            AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        NSLog("covey call: voice processing on")
      } catch {
        processing = .failed("\(error)")
        NSLog("covey call: voice processing could not be turned on, the microphone runs plain: \(error)")
      }
      reconnect()
    }
    try installTap()
    if !engine.isRunning {
      engine.prepare()
      try engine.start()
    }
    NSLog("covey call: microphone open \(micInfo())")
  }

  /// The mixer to the output in the output's current format, and each
  /// player to the mixer in its own.
  private func reconnect() {
    engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
    if let f = playerFormat { engine.connect(player, to: engine.mainMixerNode, format: f) }
    if let f = fillerFormat { engine.connect(fillerPlayer, to: engine.mainMixerNode, format: f) }
    if let f = earconFormat { engine.connect(earconPlayer, to: engine.mainMixerNode, format: f) }
  }

  /// A tap on the input: its first channel — the processed voice — to
  /// 16 kHz mono Float32, sent to Dart as it comes.
  private func installTap() throws {
    if tapped { return }
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw MicFailure(description: "the input has no usable format (\(format)); is a microphone connected?")
    }
    // Deinterleaved Float32 is split to its first channel here; anything
    // else is left to the converter.
    let split = format.commonFormat == .pcmFormatFloat32 && !format.isInterleaved && format.channelCount > 1
    guard
      let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
      let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
      let converter = AVAudioConverter(from: split ? mono : format, to: target)
    else { throw MicFailure(description: "no conversion from \(format) to 16 kHz mono") }
    let sink = mic
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      var source = buffer
      if split {
        guard let m = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
          let from = buffer.floatChannelData?[0], let to = m.floatChannelData?[0]
        else { return }
        m.frameLength = buffer.frameLength
        to.update(from: from, count: Int(buffer.frameLength))
        source = m
      }
      guard source.frameLength > 0,
        let out = AVAudioPCMBuffer(
          pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(source.frameLength) * 16000 / format.sampleRate) + 32)
      else { return }
      var fed = false
      converter.convert(to: out, error: nil) { _, status in
        if fed {
          status.pointee = .noDataNow
          return nil
        }
        fed = true
        status.pointee = .haveData
        return source
      }
      guard out.frameLength > 0, let samples = out.floatChannelData?[0] else { return }
      let data = Data(bytes: samples, count: Int(out.frameLength) * MemoryLayout<Float>.size)
      DispatchQueue.main.async { sink.send(FlutterStandardTypedData(float32: data)) }
    }
    tapped = true
  }

  private func removeTap() {
    if tapped { engine.inputNode.removeTap(onBus: 0) }
    tapped = false
  }

  /// What the call's diagnostics log: whether the voice is processed, the
  /// devices and the rates.
  private func micInfo() -> [String: Any] {
    var info: [String: Any] = [
      "inputRate": engine.inputNode.outputFormat(forBus: 0).sampleRate,
      "inputChannels": Int(engine.inputNode.outputFormat(forBus: 0).channelCount),
      "outputRate": engine.outputNode.outputFormat(forBus: 0).sampleRate,
      "rate": 16000,
      "input": SpeechVoice.deviceName(kAudioHardwarePropertyDefaultInputDevice) ?? "unknown",
      "output": SpeechVoice.deviceName(kAudioHardwarePropertyDefaultOutputDevice) ?? "unknown",
    ]
    switch processing {
    case .on: info["vp"] = engine.inputNode.isVoiceProcessingEnabled
    case .off: info["vp"] = false
    case .failed(let why):
      info["vp"] = false
      info["vpError"] = why
    }
    return info
  }

  private static func deviceName(_ selector: AudioObjectPropertySelector) -> String? {
    var address = AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
    else { return nil }
    address.mSelector = kAudioObjectPropertyName
    var name: Unmanaged<CFString>?
    size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let name else { return nil }
    return name.takeRetainedValue() as String
  }

  /// A headset plugged in, AirPods connected, the default device changed:
  /// the engine has stopped. What was playing is gone — the utterance is
  /// reported cancelled — and the microphone is tapped and started again in
  /// the new format.
  private func configurationChanged() {
    let running = engine.isRunning
    NSLog("covey call: audio configuration changed (engine \(running ? "running" : "stopped"))")
    guard !running else { return }
    stopPlaying()
    stopFiller()
    if earconFormat != nil { earconPlayer.stop() }
    guard tapped else { return }
    removeTap()
    reconnect()
    do {
      try installTap()
      engine.prepare()
      try engine.start()
      var info = micInfo()
      info["event"] = "restarted"
      NSLog("covey call: microphone restarted \(info)")
      mic.send(info)
    } catch {
      NSLog("covey call: the microphone did not restart: \(error)")
      mic.send(["event": "failed", "error": "\(error)"])
    }
  }

  /// Hang-up: the tap goes at once; a moment later — the hang-up sound
  /// still plays — the engine stops and a fresh one takes its place, which
  /// closes the microphone and leaves voice processing behind.
  private func micRelease() {
    removeTap()
    releaseLater?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.freshEngine() }
    releaseLater = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
  }

  private func freshEngine() {
    releaseLater = nil
    if case .off = processing, !tapped { return }
    removeTap()
    stopPlaying()
    stopFiller()
    engine.stop()
    for (node, format) in [(player, playerFormat), (fillerPlayer, fillerFormat), (earconPlayer, earconFormat)]
    where format != nil {
      engine.detach(node)
    }
    playerFormat = nil
    fillerFormat = nil
    earconFormat = nil
    processing = .off
    engine = AVAudioEngine()
    observe()
    NSLog("covey call: microphone released")
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "voices":
      result(AVSpeechSynthesisVoice.speechVoices().map { v -> [String: Any] in
        let quality: Int
        switch v.quality {
        case .enhanced: quality = 2
        case .premium: quality = 3
        default: quality = 1
        }
        return ["id": v.identifier, "name": v.name, "language": v.language, "quality": quality]
      })
    case "language":
      let recogniser = NLLanguageRecognizer()
      recogniser.processString(args["text"] as? String ?? "")
      guard let best = recogniser.languageHypotheses(withMaximum: 1).first else { return result(nil) }
      result(["language": best.key.rawValue, "confidence": best.value])
    case "speak":
      let utterance = AVSpeechUtterance(string: args["text"] as? String ?? "")
      if let id = args["voice"] as? String, let v = AVSpeechSynthesisVoice(identifier: id) {
        utterance.voice = v
      } else if let lang = args["language"] as? String {
        utterance.voice = AVSpeechSynthesisVoice(language: lang)
      }
      stopPlaying()
      let pace = args["rate"] as? Double ?? 1
      utterance.rate = min(
        AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(pace)))
      // A short breath before a reply, as somebody draws in air to answer.
      utterance.preUtteranceDelay = 0.1
      ids[ObjectIdentifier(utterance)] = args["id"] as? Int ?? 0
      if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
      synth.speak(utterance)
      result(nil)
    case "play":
      guard let data = args["samples"] as? FlutterStandardTypedData,
        let rate = args["sampleRate"] as? Int, rate > 0
      else {
        return result(FlutterError(code: "args", message: "samples and sampleRate", details: nil))
      }
      do {
        try play(id: args["id"] as? Int ?? 0, data: data.data, rate: Double(rate), last: args["last"] as? Bool ?? true)
        result(nil)
      } catch {
        result(FlutterError(code: "play", message: error.localizedDescription, details: nil))
      }
    case "decodeOpen":
      let id = args["id"] as? Int ?? 0
      // Only the utterance being prepared keeps a decoder. Fillers decode
      // under negative ids, aside from the replies (#500).
      decoders = decoders.filter { ($0.key < 0) != (id < 0) }
      decoders[id] = StreamDecoder(hint: kAudioFileMP3Type)
      result(decoders[id] != nil)
    case "decode":
      guard let d = decoders[args["id"] as? Int ?? 0], let bytes = args["bytes"] as? FlutterStandardTypedData else {
        return result(["samples": FlutterStandardTypedData(float32: Data()), "sampleRate": 0])
      }
      let samples = d.feed(bytes.data)
      let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
      result(["samples": FlutterStandardTypedData(float32: data), "sampleRate": Int(d.sampleRate)])
    case "decodeClose":
      decoders.removeValue(forKey: args["id"] as? Int ?? 0)
      result(nil)
    case "stop":
      synth.stopSpeaking(at: .immediate)
      stopPlaying()
      stopFiller()
      decoders = decoders.filter { $0.key < 0 }
      result(nil)
    case "filler":
      guard let data = args["samples"] as? FlutterStandardTypedData, let rate = args["sampleRate"] as? Int, rate > 0 else {
        return result(FlutterError(code: "args", message: "samples and sampleRate", details: nil))
      }
      stopFiller()
      do {
        guard let buffer = SpeechVoice.buffer(data.data, rate: Double(rate)) else { return result(nil) }
        try route(fillerPlayer, buffer.format, &fillerFormat)
        fillerPlayer.volume = Float(min(max(args["volume"] as? Double ?? 1, 0), 1))
        let loop = args["loop"] as? Bool ?? false
        fillerPlayer.scheduleBuffer(buffer, at: nil, options: loop ? .loops : [], completionHandler: nil)
        fillerPlayer.play()
        result(nil)
      } catch {
        result(FlutterError(code: "filler", message: error.localizedDescription, details: nil))
      }
    case "fillerFade":
      fadeFiller(over: Double(args["ms"] as? Int ?? 120) / 1000)
      result(nil)
    case "fillerStop":
      stopFiller()
      result(nil)
    case "earcon":
      guard let data = args["samples"] as? FlutterStandardTypedData, let rate = args["sampleRate"] as? Int, rate > 0 else {
        return result(FlutterError(code: "args", message: "samples and sampleRate", details: nil))
      }
      earconPlayer.stop()
      do {
        guard let buffer = SpeechVoice.buffer(data.data, rate: Double(rate)) else { return result(nil) }
        try route(earconPlayer, buffer.format, &earconFormat)
        earconPlayer.volume = Float(min(max(args["volume"] as? Double ?? 0.35, 0), 1))
        for _ in 0..<max(1, min(args["loops"] as? Int ?? 1, 4)) {
          earconPlayer.scheduleBuffer(buffer, completionHandler: nil)
        }
        earconPlayer.play()
        result(nil)
      } catch {
        result(FlutterError(code: "earcon", message: error.localizedDescription, details: nil))
      }
    case "earconStop":
      earconPlayer.stop()
      result(nil)
    case "micStart":
      micStart(result)
    case "micStop":
      removeTap()
      NSLog("covey call: microphone tap removed")
      result(nil)
    case "micRelease":
      micRelease()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Queues one buffer of Float32 samples for utterance [id]; a new id stops
  /// what played before. Called on the main thread, as the channel is.
  private func play(id: Int, data: Data, rate: Double, last: Bool) throws {
    if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
    if id != playing { stopPlaying() }
    guard let buffer = SpeechVoice.buffer(data, rate: rate) else { return }
    try route(player, buffer.format, &playerFormat)
    let first = id != playing || queued == 0 && !player.isPlaying
    playing = id
    queued += 1
    lastQueued = last
    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
      DispatchQueue.main.async { self?.played(id) }
    }
    if first {
      player.play()
      send("started") { ["id": id] }
    }
  }

  /// Float32 mono samples as a buffer to schedule; nil for none.
  private static func buffer(_ data: Data, rate: Double) -> AVAudioPCMBuffer? {
    let count = data.count / MemoryLayout<Float>.size
    guard count > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
    else { return nil }
    buffer.frameLength = AVAudioFrameCount(count)
    data.withUnsafeBytes { raw in
      if let src = raw.bindMemory(to: Float.self).baseAddress {
        buffer.floatChannelData![0].update(from: src, count: count)
      }
    }
    return buffer
  }

  /// Connects [node] into the mixer for [format] the first time or when the
  /// format changed, and makes sure the engine runs.
  private func route(_ node: AVAudioPlayerNode, _ format: AVAudioFormat, _ current: inout AVAudioFormat?) throws {
    if current != format {
      if current == nil { engine.attach(node) }
      engine.connect(node, to: engine.mainMixerNode, format: format)
      current = format
    }
    if !engine.isRunning {
      engine.prepare()
      try engine.start()
    }
  }

  /// Lowers the filler to nothing over [seconds], then stops it.
  private func fadeFiller(over seconds: Double) {
    guard fillerFormat != nil, fillerPlayer.isPlaying else { return }
    fillerFade?.invalidate()
    let steps = max(1, Int(seconds / 0.01))
    let start = fillerPlayer.volume
    var step = 0
    fillerFade = Timer.scheduledTimer(withTimeInterval: seconds / Double(steps), repeats: true) { [weak self] t in
      guard let self else { return t.invalidate() }
      step += 1
      if step >= steps {
        t.invalidate()
        self.fillerFade = nil
        self.fillerPlayer.stop()
        self.fillerPlayer.volume = 1
      } else {
        // Equal steps in loudness rather than in amplitude.
        let left = Float(steps - step) / Float(steps)
        self.fillerPlayer.volume = start * left * left
      }
    }
  }

  private func stopFiller() {
    fillerFade?.invalidate()
    fillerFade = nil
    if fillerFormat != nil { fillerPlayer.stop() }
    fillerPlayer.volume = 1
  }

  /// One buffer of [id] has been played back, or dropped by a stop.
  private func played(_ id: Int) {
    guard id == playing, queued > 0 else { return }
    queued -= 1
    if queued == 0 && lastQueued {
      playing = 0
      send("finished") { ["id": id] }
    }
  }

  private func stopPlaying() {
    let id = playing
    let wasPlaying = queued > 0
    playing = 0
    queued = 0
    lastQueued = false
    if playerFormat != nil { player.stop() }
    if wasPlaying { send("cancelled") { ["id": id] } }
  }

  /// The synthesiser's delegate may be called off the main thread; the
  /// channel and [ids] are touched on it only.
  private func send(_ method: String, _ arguments: @escaping () -> [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      self?.channel.invokeMethod(method, arguments: arguments())
    }
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
    // A filler's synthesiser reports nothing: it is not the reply.
    guard synthesizer === synth else { return }
    let key = ObjectIdentifier(utterance)
    send("started") { [weak self] in ["id": self?.ids[key] ?? 0] }
  }

  func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance
  ) {
    guard synthesizer === synth else { return }
    let key = ObjectIdentifier(utterance)
    send("word") { [weak self] in
      ["id": self?.ids[key] ?? 0, "start": characterRange.location, "length": characterRange.length]
    }
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    guard synthesizer === synth else { return }
    let key = ObjectIdentifier(utterance)
    send("finished") { [weak self] in ["id": self?.ids.removeValue(forKey: key) ?? 0] }
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    guard synthesizer === synth else { return }
    let key = ObjectIdentifier(utterance)
    send("cancelled") { [weak self] in ["id": self?.ids.removeValue(forKey: key) ?? 0] }
  }
}

/// Where the call's microphone frames go (#507): Dart's listener on
/// `covey/voice/mic`, while there is one. Touched on the main thread only.
final class MicSink: NSObject, FlutterStreamHandler {
  private var sink: FlutterEventSink?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  func send(_ event: Any) { sink?(event) }
}

/// Decodes a compressed audio stream (MP3 from the voice provider, #497) as its
/// bytes arrive: AudioFileStream finds the packets, AVAudioConverter turns
/// them into Float32 mono samples at the stream's own rate.
final class StreamDecoder {
  private var stream: AudioFileStreamID?
  private var converter: AVAudioConverter?
  private var inFormat: AVAudioFormat?
  private var outFormat: AVAudioFormat?
  private var maxPacket: UInt32 = 0
  private var out: [Float] = []
  private(set) var sampleRate: Double = 0

  init?(hint: AudioFileTypeID) {
    let me = Unmanaged.passUnretained(self).toOpaque()
    let status = AudioFileStreamOpen(me, { client, stream, property, _ in
      Unmanaged<StreamDecoder>.fromOpaque(client).takeUnretainedValue().property(stream, property)
    }, { client, bytes, packets, data, descriptions in
      Unmanaged<StreamDecoder>.fromOpaque(client).takeUnretainedValue().packets(bytes, packets, data, descriptions)
    }, hint, &stream)
    if status != noErr { return nil }
  }

  deinit {
    if let s = stream { AudioFileStreamClose(s) }
  }

  /// The samples the bytes complete; empty until the stream's format is known.
  func feed(_ data: Data) -> [Float] {
    guard let s = stream, !data.isEmpty else { return [] }
    out.removeAll(keepingCapacity: true)
    data.withUnsafeBytes { raw in
      _ = AudioFileStreamParseBytes(s, UInt32(data.count), raw.baseAddress, [])
    }
    return out
  }

  private func property(_ s: AudioFileStreamID, _ id: AudioFileStreamPropertyID) {
    guard id == kAudioFileStreamProperty_ReadyToProducePackets else { return }
    var asbd = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    guard AudioFileStreamGetProperty(s, kAudioFileStreamProperty_DataFormat, &size, &asbd) == noErr else { return }
    var maxSize = UInt32(MemoryLayout<UInt32>.size)
    var packet: UInt32 = 0
    if AudioFileStreamGetProperty(s, kAudioFileStreamProperty_PacketSizeUpperBound, &maxSize, &packet) == noErr {
      maxPacket = packet
    }
    if maxPacket == 0 { maxPacket = 4096 }
    guard let input = AVAudioFormat(streamDescription: &asbd),
      let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: asbd.mSampleRate, channels: 1, interleaved: false)
    else { return }
    inFormat = input
    outFormat = output
    sampleRate = asbd.mSampleRate
    converter = AVAudioConverter(from: input, to: output)
  }

  private func packets(
    _ bytes: UInt32, _ count: UInt32, _ data: UnsafeRawPointer, _ descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?
  ) {
    guard let converter, let inFormat, let outFormat, count > 0, let descriptions else { return }
    let buffer = AVAudioCompressedBuffer(format: inFormat, packetCapacity: AVAudioPacketCount(count), maximumPacketSize: Int(max(maxPacket, bytes)))
    memcpy(buffer.data, data, Int(bytes))
    buffer.byteLength = bytes
    buffer.packetCount = AVAudioPacketCount(count)
    if let target = buffer.packetDescriptions {
      target.update(from: descriptions, count: Int(count))
    }
    let perPacket = inFormat.streamDescription.pointee.mFramesPerPacket
    let capacity = AVAudioFrameCount(count) * AVAudioFrameCount(perPacket == 0 ? 1152 : perPacket) + 4096
    guard let pcm = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
    var given = false
    var error: NSError?
    let status = converter.convert(to: pcm, error: &error) { _, state in
      if given {
        state.pointee = .noDataNow
        return nil
      }
      given = true
      state.pointee = .haveData
      return buffer
    }
    if status == .error { return }
    if let ch = pcm.floatChannelData?[0], pcm.frameLength > 0 {
      out.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(pcm.frameLength)))
    }
  }
}

/// A panel that takes the keyboard without bringing its app forward.
final class CornerPanelWindow: NSPanel {
  /// Only while a conversation is open: a click on a bird alone leaves the
  /// keyboard where it is.
  var takesKeys = false
  override var canBecomeKey: Bool { takesKeys }
  override var canBecomeMain: Bool { false }
}

/// The birds in a corner of the screen (#913): a clear panel above other
/// windows, drawn by a Flutter engine of its own (`cornerMain`). It lives
/// apart from the app's window, which may be closed meanwhile, and carries no
/// plugins. The engine starts when the birds are switched on and ends with
/// them; the connection it speaks through stays in this process.
final class CornerBirds: NSObject {
  private let app: FlutterMethodChannel
  /// Brings the app forward, for "open in covey".
  private let activate: () -> Void
  private var engine: FlutterEngine?
  private var panel: CornerPanelWindow?
  private var channel: FlutterMethodChannel?
  private var config: [String: Any]?
  private var size = NSSize.zero
  /// Where the panel and the pointer were when a drag began.
  private var grip: (origin: NSPoint, pointer: NSPoint)?

  private static let cornerKey = "covey.corner"
  /// `left`, `top` or both; right below unless it was dragged elsewhere.
  private var left = UserDefaults.standard.string(forKey: CornerBirds.cornerKey)?.contains("left") ?? false
  private var top = UserDefaults.standard.string(forKey: CornerBirds.cornerKey)?.contains("top") ?? false

  init(messenger: FlutterBinaryMessenger, activate: @escaping () -> Void) {
    app = FlutterMethodChannel(name: "covey/corner", binaryMessenger: messenger)
    self.activate = activate
    super.init()
    app.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "show":
        self?.show(call.arguments as? [String: Any] ?? [:])
        result(nil)
      case "hide":
        self?.hide()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(place), name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  private func show(_ next: [String: Any]) {
    config = next
    if engine != nil {
      channel?.invokeMethod("config", arguments: next)
      return
    }
    let engine = FlutterEngine(name: "corner", project: nil, allowHeadlessExecution: true)
    let controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    controller.backgroundColor = .clear
    // The panel is hardly ever the key window, and the birds answer the pointer
    // all the same.
    controller.mouseTrackingMode = .always
    let channel = FlutterMethodChannel(name: "covey/corner-panel", binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }

    let panel = CornerPanelWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered, defer: false)
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    // The birds and the conversation draw their own.
    panel.hasShadow = false
    panel.animationBehavior = .none

    self.engine = engine
    self.channel = channel
    self.panel = panel
    // Before the view appears, which would start the app's own `main`.
    engine.run(withEntrypoint: "cornerMain")
    panel.contentViewController = controller
  }

  private func hide() {
    config = nil
    grip = nil
    channel?.setMethodCallHandler(nil)
    channel = nil
    panel?.orderOut(nil)
    panel?.contentViewController = nil
    panel = nil
    engine?.shutDownEngine()
    engine = nil
    size = .zero
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "config":
      result(config)
    case "corner":
      result(["left": left, "top": top])
    case "size":
      let args = call.arguments as? [String: Double] ?? [:]
      size = NSSize(width: args["width"] ?? 0, height: args["height"] ?? 0)
      place()
      result(nil)
    case "drag":
      // Moved from here and not with performDrag: that takes the button's
      // release for itself, and Flutter, which never hears of it, then takes no
      // further click.
      drag(call.arguments as? String ?? "")
      result(nil)
    case "focus":
      focus(call.arguments as? Bool == true)
      result(nil)
    case "open":
      activate()
      app.invokeMethod("open", arguments: call.arguments)
      result(nil)
    case "read":
      app.invokeMethod("read", arguments: nil)
      result(nil)
    case "off":
      result(nil)
      // The app writes it down and answers with `hide`, which ends the engine
      // this call came from: not from inside its own message.
      DispatchQueue.main.async { self.app.invokeMethod("off", arguments: nil) }
    case "browse":
      // A link an agent wrote: the web and nothing else.
      guard let url = URL(string: call.arguments as? String ?? ""), ["https", "http"].contains(url.scheme?.lowercased())
      else { return result(false) }
      result(NSWorkspace.shared.open(url))
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Puts the panel into its corner, at its size.
  @objc private func place() {
    guard let panel, grip == nil else { return }
    guard size.width > 0, size.height > 0 else { return panel.orderOut(nil) }
    guard let area = (panel.isVisible ? panel.screen : nil)?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
    let origin = NSPoint(
      x: left ? area.minX : area.maxX - size.width, y: top ? area.maxY - size.height : area.minY)
    panel.setFrame(NSRect(origin: origin, size: size), display: true)
    if !panel.isVisible { panel.orderFrontRegardless() }
  }

  private func focus(_ on: Bool) {
    guard let panel else { return }
    panel.takesKeys = on
    if on { return panel.makeKey() }
    guard panel.isKeyWindow else { return }
    // Taken away and put back, the keyboard goes to the window in front.
    panel.orderOut(nil)
    panel.orderFrontRegardless()
  }

  private func drag(_ phase: String) {
    guard let panel else { return }
    let pointer = NSEvent.mouseLocation
    switch phase {
    case "start":
      grip = (panel.frame.origin, pointer)
    case "move":
      guard let grip else { return }
      panel.setFrameOrigin(
        NSPoint(x: grip.origin.x + pointer.x - grip.pointer.x, y: grip.origin.y + pointer.y - grip.pointer.y))
    default:
      guard grip != nil else { return }
      grip = nil
      settle()
    }
  }

  /// Let go, it goes to the corner it is nearest to.
  private func settle() {
    guard let panel, let area = panel.screen?.visibleFrame else { return }
    left = panel.frame.midX < area.midX
    top = panel.frame.midY > area.midY
    UserDefaults.standard.set([left ? "left" : "right", top ? "top" : "bottom"].joined(separator: " "), forKey: Self.cornerKey)
    channel?.invokeMethod("corner", arguments: ["left": left, "top": top])
    place()
  }
}
