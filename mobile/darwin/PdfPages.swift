import Foundation
import ImageIO
import PDFKit
#if os(macOS)
import FlutterMacOS
#else
import Flutter
#endif

/// A PDF's pages as pictures (#874): PDFKit, which every iPhone, iPad and Mac
/// carries, reads the document from memory and draws the page Dart asks for,
/// when it asks for it. What PDFKit does not open (a damaged file, one behind
/// a password) is refused with the code `unsupported`.
///
/// One file for the iPhone and the Mac (Runner.xcodeproj of each refers to
/// it): Dart's side is `mobile/lib/pdf.dart`.
///
///   open  {bytes}            → {id, pages: [width, height, width, height, …]}
///   page  {id, page, width}  → PNG bytes, [width] pixels wide
///   close {id}
final class PdfPages {
  private let channel: FlutterMethodChannel
  /// Drawing runs here, off the main thread; the documents are only touched
  /// on it.
  private let queue = DispatchQueue(label: "work.covey.pdf", qos: .userInitiated)
  private var documents: [Int: PDFDocument] = [:]
  private var next = 1

  /// The most pixels one page is drawn with, whatever its shape.
  private static let mostPixels: CGFloat = 16_000_000

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "covey/pdf", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let reply: (Any?) -> Void = { value in DispatchQueue.main.async { result(value) } }
    queue.async { [self] in
      switch call.method {
      case "open":
        guard let bytes = args["bytes"] as? FlutterStandardTypedData,
          let document = PDFDocument(data: bytes.data), !document.isLocked, document.pageCount > 0
        else {
          return reply(FlutterError(code: "unsupported", message: nil, details: nil))
        }
        var sizes: [Double] = []
        for i in 0..<document.pageCount {
          let size = document.page(at: i).map(PdfPages.size) ?? CGSize(width: 1, height: 1)
          sizes += [Double(size.width), Double(size.height)]
        }
        let id = next
        next += 1
        documents[id] = document
        reply(["id": id, "pages": sizes])
      case "page":
        guard let id = args["id"] as? Int, let at = args["page"] as? Int, let width = args["width"] as? Int,
          let document = documents[id], at >= 0, at < document.pageCount, let page = document.page(at: at),
          let png = PdfPages.png(page, width: CGFloat(max(width, 1)))
        else {
          return reply(FlutterError(code: "unsupported", message: nil, details: nil))
        }
        reply(FlutterStandardTypedData(bytes: png))
      case "close":
        if let id = args["id"] as? Int { documents[id] = nil }
        reply(nil)
      default:
        reply(FlutterMethodNotImplemented)
      }
    }
  }

  /// The page as it is read: cropped, and turned the way it says.
  private static func size(_ page: PDFPage) -> CGSize {
    let box = page.bounds(for: .cropBox)
    guard box.width > 0, box.height > 0 else { return CGSize(width: 1, height: 1) }
    return page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
  }

  private static func png(_ page: PDFPage, width: CGFloat) -> Data? {
    let size = size(page)
    var scale = width / size.width
    let pixels = size.width * size.height * scale * scale
    if pixels > mostPixels { scale *= (mostPixels / pixels).squareRoot() }
    let w = max(Int((size.width * scale).rounded()), 1)
    let h = max(Int((size.height * scale).rounded()), 1)
    guard
      let context = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    // Paper is white; a page draws only its ink.
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: w, height: h))
    context.interpolationQuality = .high
    context.scaleBy(x: scale, y: scale)
    page.draw(with: .cropBox, to: context)
    guard let image = context.makeImage() else { return nil }
    let out = NSMutableData()
    guard let file = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(file, image, nil)
    return CGImageDestinationFinalize(file) ? out as Data : nil
  }
}
