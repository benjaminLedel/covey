import AuthenticationServices
#if os(macOS)
import FlutterMacOS
#else
import Flutter
#endif

/// The system's own sign-in window (#1019): it opens a page of the instance,
/// which goes on to Apple or Google, and closes with the first `covey://`
/// address the page leads to. The app sees that address and nothing of what
/// was typed.
///
/// One file for the iPhone and the Mac; Dart's side is
/// `mobile/lib/provider_signin.dart`.
///
///   open url → the address, or nil when the person closed the window
final class SignInWindow: NSObject, ASWebAuthenticationPresentationContextProviding {
  private let channel: FlutterMethodChannel
  private var session: ASWebAuthenticationSession?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "covey/signin", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "open" else { return result(FlutterMethodNotImplemented) }
      guard let self, let raw = call.arguments as? String, let url = URL(string: raw) else {
        return result(FlutterError(code: "failed", message: nil, details: nil))
      }
      self.open(url, result)
    }
  }

  private func open(_ url: URL, _ result: @escaping FlutterResult) {
    session?.cancel()
    let next = ASWebAuthenticationSession(url: url, callbackURLScheme: "covey") { [weak self] back, error in
      DispatchQueue.main.async {
        self?.session = nil
        if let back { return result(back.absoluteString) }
        if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { return result(nil) }
        result(FlutterError(code: "failed", message: error?.localizedDescription, details: nil))
      }
    }
    next.presentationContextProvider = self
    session = next
    // Where it does not start, the handler above is not called.
    if !next.start() {
      session = nil
      result(FlutterError(code: "failed", message: nil, details: nil))
    }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    #if os(macOS)
    return NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    #else
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    #endif
  }
}
