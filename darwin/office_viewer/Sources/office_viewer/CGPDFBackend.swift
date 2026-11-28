import CoreGraphics
import Foundation

#if os(iOS)
  import Flutter
  import UIKit
#elseif os(macOS)
  import FlutterMacOS
#endif

/// The Apple PDF render backend (iOS and macOS): draws tiles with
/// CoreGraphics' `CGPDFDocument`, no frameworks beyond the system's.
///
/// * Documents open from a `CGDataProvider` over the bytes (or a memory-mapped
///   file), so nothing is copied for path sources.
/// * Passwords use `unlockWithPassword`; owner-only documents (empty user
///   password) open without one.
/// * A tile is drawn into a BGRA, premultiplied-first, little-endian
///   `CGContext` with a translate/scale and `drawPDFPage`, on an operation
///   queue of at most 3 concurrent renders.
/// * Queued tiles can be cancelled; a running one finishes but its reply is
///   the `cancelled` error.
/// * iOS memory warnings call `trimMemory`.
final class CGPDFBackend: PdfHostApi {
  static let maxConcurrentRenders = 3
  static let maxTileSide = 4096

  private final class Doc {
    let id: Int64
    let document: CGPDFDocument
    /// Keeps the backing bytes alive for the data provider.
    let backing: Data
    /// Page size in points after rotation, and the page's own rotation.
    let sizes: [CGSize]
    let rotations: [Int]
    var closed = false

    init(id: Int64, document: CGPDFDocument, backing: Data, sizes: [CGSize], rotations: [Int]) {
      self.id = id
      self.document = document
      self.backing = backing
      self.sizes = sizes
      self.rotations = rotations
    }
  }

  private final class Job {
    let requestId: Int64
    let docId: Int64
    private let lock = NSLock()
    private var started = false
    private var finished = false
    private var cancelled = false
    var continuation: CheckedContinuation<PdfTileResult, Error>?
    var operation: Operation?

    init(requestId: Int64, docId: Int64) {
      self.requestId = requestId
      self.docId = docId
    }

    /// Marks the job started. False when it was already finished (cancelled
    /// while queued).
    func begin() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      if finished { return false }
      started = true
      return true
    }

    var isCancelled: Bool {
      lock.lock()
      defer { lock.unlock() }
      return cancelled
    }

    /// Replies exactly once.
    func finish(_ result: Result<PdfTileResult, Error>) {
      lock.lock()
      if finished {
        lock.unlock()
        return
      }
      finished = true
      let c = continuation
      continuation = nil
      lock.unlock()
      c?.resume(with: result)
    }

    /// Cancels a queued job at once; a running one is flagged and replies
    /// `cancelled` when it ends.
    func cancel(code: String, message: String) {
      lock.lock()
      cancelled = true
      let wasStarted = started
      lock.unlock()
      if !wasStarted {
        operation?.cancel()
        finish(.failure(PigeonError(code: code, message: message, details: nil)))
      }
    }
  }

  private let lock = NSLock()
  private var docs: [Int64: Doc] = [:]
  private var jobs: [Int64: Job] = [:]
  private var nextDocId: Int64 = 1
  private let queue: OperationQueue = {
    let q = OperationQueue()
    q.name = "io.github.juzuli.office_viewer.pdf-render"
    q.maxConcurrentOperationCount = CGPDFBackend.maxConcurrentRenders
    q.qualityOfService = .userInitiated
    return q
  }()
  private let openQueue: OperationQueue = {
    let q = OperationQueue()
    q.name = "io.github.juzuli.office_viewer.pdf-open"
    q.maxConcurrentOperationCount = 2
    q.qualityOfService = .userInitiated
    return q
  }()
  #if os(iOS)
    private var memoryObserver: NSObjectProtocol?
  #endif

  init() {
    #if os(iOS)
      memoryObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
      ) { [weak self] _ in self?.trim() }
    #endif
  }

  deinit {
    #if os(iOS)
      if let o = memoryObserver { NotificationCenter.default.removeObserver(o) }
    #endif
  }

  // MARK: PdfHostApi

  func info() throws -> PdfBackendInfo {
    #if os(iOS)
      let name = "ios-cgpdf"
    #else
      let name = "macos-cgpdf"
    #endif
    return PdfBackendInfo(
      supportsNativePassword: true,
      maxConcurrentRenders: Int64(CGPDFBackend.maxConcurrentRenders),
      pixelFormat: 1,
      platform: name)
  }

  func openDocument(request: PdfOpenRequest) async throws -> PdfOpenResult {
    return try await withCheckedThrowingContinuation { cont in
      openQueue.addOperation { [self] in
        do {
          cont.resume(returning: try self.openBlocking(request))
        } catch {
          cont.resume(throwing: error)
        }
      }
    }
  }

  func renderTile(request: PdfTileRequest) async throws -> PdfTileResult {
    lock.lock()
    let doc = docs[request.docId]
    lock.unlock()
    guard let doc = doc else {
      throw PigeonError(code: "closed", message: "Unknown or closed document.", details: nil)
    }
    guard request.page >= 0, Int(request.page) < doc.sizes.count else {
      throw PigeonError(
        code: "bad_argument", message: "Page \(request.page) out of range.", details: nil)
    }
    let job = Job(requestId: request.requestId, docId: request.docId)
    return try await withCheckedThrowingContinuation { cont in
      job.continuation = cont
      let op = BlockOperation()
      job.operation = op
      op.addExecutionBlock { [unowned op, self] in
        self.run(job: job, doc: doc, request: request, operation: op)
      }
      lock.lock()
      jobs[request.requestId] = job
      lock.unlock()
      queue.addOperation(op)
    }
  }

  func cancel(requestId: Int64) async throws {
    lock.lock()
    let job = jobs[requestId]
    lock.unlock()
    job?.cancel(code: "cancelled", message: "The tile request was cancelled.")
  }

  func closeDocument(docId: Int64) async throws {
    lock.lock()
    let doc = docs.removeValue(forKey: docId)
    let mine = jobs.values.filter { $0.docId == docId }
    lock.unlock()
    guard let doc = doc else { return }
    doc.closed = true
    // Queued tiles fail with `closed`; a running one keeps its own reference
    // to the document and finishes first.
    for j in mine { j.cancel(code: "closed", message: "The document was closed.") }
  }

  func trimMemory() async throws {
    trim()
  }

  /// There is no pooled state to drop (each tile is a fresh buffer handed to
  /// Flutter); ask the allocator to give free pages back.
  private func trim() {
    malloc_zone_pressure_relief(nil, 0)
  }

  // MARK: open

  private func openBlocking(_ request: PdfOpenRequest) throws -> PdfOpenResult {
    let data: Data
    if let path = request.path {
      let url = URL(fileURLWithPath: path)
      guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
        let size = attrs[.size] as? NSNumber
      else {
        throw PigeonError(code: "not_found", message: "File not found: \(path)", details: nil)
      }
      if let max = request.maxBytes, size.int64Value > max {
        throw PigeonError(
          code: "limit",
          message: "Document exceeds maxBytes (\(size.int64Value) > \(max)).", details: nil)
      }
      do {
        data = try Data(contentsOf: url, options: .alwaysMapped)
      } catch {
        throw PigeonError(
          code: "not_found", message: "Cannot read \(path): \(error.localizedDescription)",
          details: nil)
      }
    } else if let bytes = request.bytes {
      data = bytes.data
    } else {
      throw PigeonError(code: "bad_argument", message: "Neither path nor bytes given.", details: nil)
    }
    guard let provider = CGDataProvider(data: data as CFData),
      let document = CGPDFDocument(provider)
    else {
      throw PigeonError(code: "corrupt", message: "Not a valid PDF.", details: nil)
    }

    if document.isEncrypted && !document.isUnlocked {
      if let password = request.password {
        if !document.unlockWithPassword(password) {
          throw PigeonError(
            code: "incorrect_password", message: "The password is incorrect.", details: nil)
        }
      } else {
        throw PigeonError(
          code: "password_required", message: "The PDF is password protected.", details: nil)
      }
    }

    let count = document.numberOfPages
    if count <= 0 {
      throw PigeonError(code: "corrupt", message: "The PDF has no pages.", details: nil)
    }
    var sizes: [CGSize] = []
    var rotations: [Int] = []
    sizes.reserveCapacity(count)
    for i in 1...count {
      guard let page = document.page(at: i) else {
        throw PigeonError(code: "corrupt", message: "Page \(i) is unreadable.", details: nil)
      }
      let box = page.getBoxRect(.cropBox).standardized
      let rot = ((Int(page.rotationAngle) % 360) + 360) % 360
      let swap = rot == 90 || rot == 270
      sizes.append(
        swap ? CGSize(width: box.height, height: box.width) : box.size)
      rotations.append(rot)
    }

    lock.lock()
    let id = nextDocId
    nextDocId += 1
    docs[id] = Doc(id: id, document: document, backing: data, sizes: sizes, rotations: rotations)
    lock.unlock()
    return PdfOpenResult(
      docId: id,
      pageWidths: sizes.map { Double($0.width) },
      pageHeights: sizes.map { Double($0.height) },
      pageRotations: rotations.map { Int64($0) })
  }

  // MARK: tiles

  private func run(job: Job, doc: Doc, request: PdfTileRequest, operation: Operation) {
    defer {
      lock.lock()
      jobs.removeValue(forKey: job.requestId)
      lock.unlock()
    }
    guard job.begin(), !operation.isCancelled else {
      job.finish(
        .failure(
          PigeonError(code: "cancelled", message: "The tile request was cancelled.", details: nil)))
      return
    }
    do {
      let tile = try autoreleasepool { try draw(doc: doc, request: request) }
      if job.isCancelled {
        let code = doc.closed ? "closed" : "cancelled"
        job.finish(
          .failure(PigeonError(code: code, message: "The tile request was cancelled.", details: nil)
          ))
      } else {
        job.finish(.success(tile))
      }
    } catch {
      job.finish(.failure(error))
    }
  }

  private func draw(doc: Doc, request: PdfTileRequest) throws -> PdfTileResult {
    let scale = request.scale
    guard scale.isFinite, scale > 0 else {
      throw PigeonError(code: "bad_argument", message: "Bad scale \(scale).", details: nil)
    }
    let w = min(max(Int((request.width * scale).rounded(.up)), 1), CGPDFBackend.maxTileSide)
    let h = min(max(Int((request.height * scale).rounded(.up)), 1), CGPDFBackend.maxTileSide)
    let page = Int(request.page)
    guard let pdfPage = doc.document.page(at: page + 1) else {
      throw PigeonError(code: "corrupt", message: "Page \(page) is unreadable.", details: nil)
    }
    let pageSize = doc.sizes[page]
    let bytesPerRow = w * 4
    let total = bytesPerRow * h
    guard let buffer = calloc(total, 1) else {
      throw PigeonError(
        code: "out_of_memory", message: "Out of memory rendering a \(w)x\(h) tile.", details: nil)
    }
    // Ownership moves to `data`, which frees the buffer.
    let data = Data(bytesNoCopy: buffer, count: total, deallocator: .free)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else {
      throw PigeonError(code: "unknown", message: "No sRGB color space.", details: nil)
    }
    let bitmapInfo =
      CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    guard
      let ctx = CGContext(
        data: buffer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
        space: space, bitmapInfo: bitmapInfo)
    else {
      throw PigeonError(
        code: "out_of_memory", message: "Cannot create a \(w)x\(h) bitmap context.", details: nil)
    }

    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.interpolationQuality = .high

    // Part points (top-left origin, y down) -> bitmap pixels. The bitmap's
    // top row is page y = `top`; Core Graphics works y-up, so the page space
    // is the page flipped: y_up = pageHeight - y.
    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    ctx.translateBy(
      x: CGFloat(-request.left),
      y: CGFloat(-(Double(pageSize.height) - request.top - Double(h) / scale)))
    // Crop box (and /Rotate) -> a (0, 0, w, h) y-up page rectangle.
    ctx.concatenate(
      pdfPage.getDrawingTransform(
        .cropBox, rect: CGRect(origin: .zero, size: pageSize), rotate: 0,
        preserveAspectRatio: true))
    ctx.drawPDFPage(pdfPage)

    return PdfTileResult(
      pixels: FlutterStandardTypedData(bytes: data), width: Int64(w), height: Int64(h),
      rowBytes: Int64(bytesPerRow))
  }
}
