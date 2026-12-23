import AppKit
import ScreenCaptureKit
import Vision

struct TextBox {
    let text: String
    let frame: CGRect
    let confidence: Float
}

struct Capture {
    let image: CGImage
    let screenRect: CGRect
}

final class ScreenReader {
    private var cachedContent: SCShareableContent?
    private var cachedAt = 0.0
    private(set) var lastBoxes: [TextBox] = []

    static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    static func requestPermission() {
        _ = CGRequestScreenCaptureAccess()
        Task.detached { _ = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) }
    }

    func capture(app: NSRunningApplication?, region: CGRect?, prefer: CGRect? = nil, displayIndex: Int? = nil, includeSelf: Bool = false) throws -> Capture {
        guard ScreenReader.permitted else { throw AgentError("sem permissão de Gravação de Tela: libere o Cosmos Vision em Ajustes > Privacidade e Segurança > Gravação de Tela") }
        let content = try shareableContent()
        let filter: SCContentFilter
        let rect: CGRect
        let config = SCStreamConfiguration()
        if let app, region == nil, let window = bestWindow(content: content, pid: app.processIdentifier, prefer: prefer),
           let display = content.displays.first(where: { $0.frame.intersects(window.frame) }) ?? content.displays.first {
            let group = content.windows.filter {
                $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 && $0.isOnScreen
                    && abs($0.frame.minX - window.frame.minX) < 3 && abs($0.frame.width - window.frame.width) < 3
                    && $0.frame.insetBy(dx: 0, dy: -4).intersects(window.frame.insetBy(dx: 0, dy: -4).union($0.frame))
            }
            let union = group.reduce(window.frame) { $0.union($1.frame) }
            filter = SCContentFilter(display: display, including: group.isEmpty ? [window] : group)
            rect = union.intersection(display.frame)
            config.sourceRect = rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        } else {
            let mainFrame = content.displays.first?.frame ?? .zero
            let target = region ?? displayIndex.flatMap { index in content.displays.indices.contains(index) ? content.displays[index].frame : nil } ?? mainFrame
            guard let display = content.displays.first(where: { $0.frame.intersects(target) }) ?? content.displays.first else {
                throw AgentError("nenhuma tela disponível")
            }
            let ownApps = includeSelf ? [] : content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            rect = target.intersection(display.frame)
            config.sourceRect = rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        }
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(rect.width * scale)
        config.height = Int(rect.height * scale)
        config.showsCursor = false
        config.captureResolution = .best
        let image = try wait { try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }
        return Capture(image: image, screenRect: rect)
    }

    func recognize(_ capture: Capture, accurate: Bool) throws -> [TextBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        request.recognitionLanguages = ["pt-BR", "en-US", "es-ES"]
        request.usesLanguageCorrection = accurate
        try VNImageRequestHandler(cgImage: capture.image).perform([request])
        let rect = capture.screenRect
        let boxes = (request.results ?? []).compactMap { observation -> TextBox? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            let frame = CGRect(
                x: rect.minX + box.minX * rect.width,
                y: rect.minY + (1 - box.maxY) * rect.height,
                width: box.width * rect.width,
                height: box.height * rect.height
            )
            return TextBox(text: candidate.string, frame: frame, confidence: candidate.confidence)
        }
        lastBoxes = boxes.sorted { abs($0.frame.midY - $1.frame.midY) > 6 ? $0.frame.midY < $1.frame.midY : $0.frame.minX < $1.frame.minX }
        return lastBoxes
    }

    func render(_ boxes: [TextBox]) -> String {
        boxes.enumerated().map { index, box in "[o\(index)] \"\(box.text)\" @\(Int(box.frame.midX)),\(Int(box.frame.midY))" }.joined(separator: "\n")
    }

    func box(_ ref: String) throws -> TextBox {
        guard ref.hasPrefix("o"), let index = Int(ref.dropFirst()), lastBoxes.indices.contains(index) else {
            throw AgentError("texto \(ref) não existe no último OCR")
        }
        return lastBoxes[index]
    }

    func jpeg(_ capture: Capture, maxWidth: Int, quality: Double) throws -> (Data, Int, Int) {
        let width = capture.image.width
        let height = capture.image.height
        let factor = min(1, Double(maxWidth) / Double(width))
        let targetWidth = Int(Double(width) * factor)
        let targetHeight = Int(Double(height) * factor)
        guard let context = CGContext(data: nil, width: targetWidth, height: targetHeight, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw AgentError("falha ao redimensionar")
        }
        context.interpolationQuality = .high
        context.draw(capture.image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        guard let scaled = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
            throw AgentError("falha ao gerar JPEG")
        }
        return (data, targetWidth, targetHeight)
    }

    private func shareableContent() throws -> SCShareableContent {
        if let cachedContent, now() - cachedAt < 1500 { return cachedContent }
        let content = try wait { try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) }
        cachedContent = content
        cachedAt = now()
        return content
    }

    private func bestWindow(content: SCShareableContent, pid: pid_t, prefer: CGRect?) -> SCWindow? {
        let candidates = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 80 && $0.isOnScreen }
        if let prefer {
            return candidates.min { distance($0.frame, prefer) < distance($1.frame, prefer) }
        }
        return candidates.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    private func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }
}

private final class Box<T>: @unchecked Sendable { var value: Result<T, Error>? }

func wait<T>(_ operation: @escaping @Sendable () async throws -> T) throws -> T {
    let semaphore = DispatchSemaphore(value: 0)
    let box = Box<T>()
    Task.detached {
        do { box.value = .success(try await operation()) } catch { box.value = .failure(error) }
        semaphore.signal()
    }
    if semaphore.wait(timeout: .now() + 10) == .timedOut { throw AgentError("captura demorou mais de 10s") }
    return try box.value!.get()
}
