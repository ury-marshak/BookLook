import AppKit
import BookLookKit

@MainActor
enum PreviewHarness {
    nonisolated private static let usage = """
    Usage:
      BookLook --open <file>
      BookLook --snapshot <file> --page N --out <png>
      BookLook --page-count <file>
      BookLook --thumbnail <file> --size N --out <png>
    """

    private enum Command {
        case open(URL)
        case snapshot(URL, page: Int, output: URL)
        case pageCount(URL)
        case thumbnail(URL, size: Int, output: URL)

        init(_ arguments: [String]) throws {
            guard arguments.count >= 2, !arguments[1].isEmpty else {
                throw HarnessError(PreviewHarness.usage)
            }
            let input = URL(fileURLWithPath: arguments[1])
            if arguments[0] == "--open", arguments.count == 2 {
                self = .open(input)
                return
            }
            if arguments[0] == "--page-count", arguments.count == 2 {
                self = .pageCount(input)
                return
            }
            guard arguments.count == 6, arguments[4] == "--out", !arguments[5].isEmpty else {
                throw HarnessError(PreviewHarness.usage)
            }
            let output = URL(fileURLWithPath: arguments[5])
            switch (arguments[0], arguments[2]) {
            case ("--snapshot", "--page"):
                guard let page = Int(arguments[3]) else {
                    throw HarnessError("Snapshot page must be an integer.")
                }
                self = .snapshot(input, page: page, output: output)
            case ("--thumbnail", "--size"):
                guard let size = Int(arguments[3]), (1...2048).contains(size) else {
                    throw HarnessError("Thumbnail size must be an integer between 1 and 2048 pixels.")
                }
                self = .thumbnail(input, size: size, output: output)
            default:
                throw HarnessError(PreviewHarness.usage)
            }
        }

        var memoryMode: HarnessMemory.Mode {
            switch self {
            case .open: return .open
            case .snapshot, .pageCount: return .snapshot
            case .thumbnail: return .thumbnail
            }
        }
    }

    static func run(_ arguments: [String]) -> Int32 {
        do {
            #if DEBUG
            if arguments.count == 3, arguments[0] == "--epub-thumbnail-probe",
               ["--baseline", "--capture"].contains(arguments[2]) {
                let input = URL(fileURLWithPath: arguments[1])
                try runOffscreen(controller: EPUBPreviewController(), open: { _ in }, stop: { $0.stop() }) { reader in
                    try await EPUBThumbnailCaptureProbe.run(reader, file: input, capture: arguments[2] == "--capture")
                }
            }
            if arguments.count == 4, arguments[0] == "--epub-sidebar-performance",
               ["--baseline", "--browse", "--resize"].contains(arguments[3]) {
                let input = URL(fileURLWithPath: arguments[1])
                let replacement = URL(fileURLWithPath: arguments[2])
                try runOffscreen(controller: EPUBPreviewController(), open: { _ in }, stop: { $0.stop() },
                                 timeoutSeconds: 45) { reader in
                    try await EPUBThumbnailCaptureProbe.sidebar(reader, file: input, replacement: replacement, mode: arguments[3])
                }
            }
            if arguments.count == 2, arguments[0] == "--djvu-batch-performance" {
                let input = URL(fileURLWithPath: arguments[1])
                try runOffscreen(controller: DjVuPreviewController(), open: { _ in }, stop: { $0.stop() },
                                 timeoutSeconds: 60) { reader in
                    try await DjVuBatchPerformance.run(reader, input: input)
                }
            }
            if arguments.count == 2, arguments[0] == "--djvu-worker-check" {
                try DjVuWorkerCheck.run(URL(fileURLWithPath: arguments[1]))
                return EXIT_SUCCESS
            }
            if arguments.count == 3, arguments[0] == "--djvu-batch-worker-check" {
                try DjVuWorkerCheck.batch(URL(fileURLWithPath: arguments[1]),
                                          indirect: URL(fileURLWithPath: arguments[2]))
                return EXIT_SUCCESS
            }
            if arguments.count == 3, ["--djvu-batch-reader-check", "--djvu-batch-high-density-check"].contains(arguments[0]) {
                let input = URL(fileURLWithPath: arguments[1])
                let replacement = URL(fileURLWithPath: arguments[2])
                try runOffscreen(controller: DjVuPreviewController(), open: { _ in }, stop: { $0.stop() },
                                 timeoutSeconds: 60) { reader in
                    try await DjVuReaderCheck.batches(reader, input: input, replacement: replacement,
                                                      highDensity: arguments[0] == "--djvu-batch-high-density-check")
                }
            }
            if arguments.count == 3, arguments[0] == "--djvu-worker-lifecycle-check" {
                try DjVuWorkerCheck.lifecycle(URL(fileURLWithPath: arguments[1]),
                                              truncated: URL(fileURLWithPath: arguments[2]))
                return EXIT_SUCCESS
            }
            if arguments.count == 2, arguments[0] == "--djvu-worker-memory-check" {
                try DjVuWorkerCheck.memory(URL(fileURLWithPath: arguments[1]))
                return EXIT_SUCCESS
            }
            if arguments.count == 2, arguments[0] == "--djvu-reader-check" {
                let input = URL(fileURLWithPath: arguments[1])
                try runOffscreen(controller: DjVuPreviewController(),
                                 open: { $0.open(input, showsSidebar: false) }, stop: { $0.stop() }) { reader in
                    try await DjVuReaderCheck.geometry(reader)
                }
            }
            if arguments.count == 3, arguments[0] == "--djvu-tiles-check" {
                let input = URL(fileURLWithPath: arguments[1])
                let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
                try runOffscreen(controller: DjVuPreviewController(),
                                 open: { $0.open(input, showsSidebar: false) }, stop: { $0.stop() }) { reader in
                    try await DjVuReaderCheck.tiles(reader, output: output)
                }
            }
            if arguments.count == 3, arguments[0] == "--djvu-sidebar-check" {
                let input = URL(fileURLWithPath: arguments[1])
                let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
                try runOffscreen(controller: DjVuPreviewController(),
                                 open: { $0.open(input) }, stop: { $0.stop() }) { reader in
                    try await DjVuReaderCheck.sidebar(reader, output: output)
                }
            }
            if arguments.count == 3, arguments[0] == "--djvu-text-check" {
                let input = URL(fileURLWithPath: arguments[1])
                let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
                try runOffscreen(controller: DjVuPreviewController(),
                                 open: { $0.open(input, showsSidebar: false) }, stop: { $0.stop() }) { reader in
                    try await DjVuReaderCheck.text(reader, output: output)
                }
            }
            if arguments.count == 3, arguments[0] == "--djvu-traversal-check" {
                let input = URL(fileURLWithPath: arguments[1])
                let large = URL(fileURLWithPath: arguments[2])
                try runOffscreen(controller: DjVuPreviewController(),
                                 open: { $0.open(input) }, stop: { $0.stop() }, timeoutSeconds: 720) { reader in
                    try await DjVuReaderCheck.traversal(reader, large: large)
                }
            }
            #endif
            let command = try Command(arguments)
            var reportOnExit = true
            defer {
                if reportOnExit { _ = HarnessMemory.report(command.memoryMode) }
            }
            switch command {
            case let .open(input):
                let preview = BookPreview(url: input)
                reportOnExit = false
                BookLookApp.runWindow(title: input.lastPathComponent, controller: preview.controller,
                                      size: readerSize, onLaunch: {
                    preview.open(input)
                }, onQuit: {
                    preview.stop()
                    _ = HarnessMemory.report(.open)
                })
                return EXIT_SUCCESS
            case let .snapshot(input, page, output):
                try runOffscreenBook(input, page: page, output: output)
            case let .pageCount(input):
                try runOffscreenBook(input, page: nil, output: nil)
            case let .thumbnail(input, size, output):
                let file = try readInput(input)
                try writePNG(thumbnail(file, size: size), to: output)
            }
            reportOnExit = false
            return HarnessMemory.report(command.memoryMode) ? EXIT_SUCCESS : EXIT_FAILURE
        } catch {
            reportError(error.localizedDescription)
            return EXIT_FAILURE
        }
    }

    private static func readInput(_ url: URL) throws -> BookFile {
        do {
            return try BookFile(url: url)
        } catch {
            throw HarnessError("Cannot read input \(url.path): \(error.localizedDescription)")
        }
    }

    private static let readerSize = NSSize(width: 800, height: 560)

    private static func runOffscreenBook(_ input: URL, page: Int?, output: URL?) throws -> Never {
        func finish(count: Int, snapshot: (Int) async throws -> NSImage) async throws {
            guard count > 0 else { throw HarnessError("The reader reported no snapshot pages.") }
            guard let page, let output else { print(count); return }
            guard (1...count).contains(page) else {
                throw HarnessError("Page \(page) is out of range; accepted pages: 1...\(count).")
            }
            let image = try await snapshot(page)
            guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw HarnessError("Could not read the rendered preview image.")
            }
            try writePNG(NSBitmapImageRep(cgImage: cgImage), to: output)
        }
        switch BookPreview(url: input) {
        case .epub(let reader):
            try runOffscreen(controller: reader, open: { $0.open(input, showsSidebar: false) }, stop: { $0.stop() }) { reader in
                try await finish(count: reader.snapshotPageCount()) { try await reader.snapshot(page: $0) }
            }
        case .djvu(let reader):
            try runOffscreen(controller: reader, open: { $0.open(input, showsSidebar: false, snapshotOnly: true) },
                             stop: { $0.stop() }) { reader in
                try await finish(count: reader.snapshotPageCount()) { try await reader.snapshot(page: $0, canvas: readerSize) }
            }
        }
    }
    private static func runOffscreen<Reader: NSViewController>(controller: Reader,
                            open: @escaping (Reader) -> Void, stop: @escaping (Reader) -> Void,
                            timeoutSeconds: Int = 30,
                            operation: @escaping @MainActor (Reader) async throws -> Void) throws -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let delegate = OffscreenDelegate {
            let size = readerSize
            // Give the reader a window for layout without ordering it onscreen.
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()

            @MainActor func finish(_ error: Error? = nil) -> Never {
                stop(controller)
                window.contentViewController = nil
                window.close()
                if let error { reportError(error.localizedDescription) }
                let withinBudget = HarnessMemory.report(.snapshot)
                exit(error == nil && withinBudget ? EXIT_SUCCESS : EXIT_FAILURE)
            }

            let timeout = HarnessError("Timed out waiting for the preview reader to render.")
            #if DEBUG
            if ProcessInfo.processInfo.environment["BOOKLOOK_TEST_RENDER_TIMEOUT"] == "1" {
                finish(timeout)
            }
            #endif

            // Use an independent deadline so a stuck WebKit callback cannot hold the CLI open.
            Task { @MainActor in
                do { try await Task.sleep(for: .seconds(timeoutSeconds)) } catch { return }
                finish(timeout)
            }
            Task { @MainActor in
                open(controller)
                do { try await operation(controller) }
                catch { finish(error) }
                finish()
            }
        }
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        throw HarnessError("AppKit stopped before the offscreen preview finished.")
    }

    private final class OffscreenDelegate: NSObject, NSApplicationDelegate {
        private let launch: @MainActor () -> Void

        init(launch: @escaping @MainActor () -> Void) { self.launch = launch }

        func applicationDidFinishLaunching(_ notification: Notification) { launch() }
    }

    private static func thumbnail(_ file: BookFile, size: Int) throws -> NSBitmapImageRep {
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              PlaceholderThumbnail.draw(file: file, in: context, size: CGSize(width: size, height: size)),
              let image = context.makeImage() else {
            throw HarnessError("Could not render a \(size) px thumbnail.")
        }
        return NSBitmapImageRep(cgImage: image)
    }

    private static func writePNG(_ bitmap: NSBitmapImageRep, to url: URL) throws {
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw HarnessError("Could not encode the rendered image as PNG.")
        }
        do {
            try png.write(to: url, options: .atomic)
        } catch {
            throw HarnessError("Cannot write PNG to \(url.path): \(error.localizedDescription)")
        }
    }

    private static func reportError(_ message: String) {
        FileHandle.standardError.write(Data("BookLook: \(message)\n".utf8))
    }

    private struct HarnessError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
