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
            let command = try Command(arguments)
            var reportOnExit = true
            defer {
                if reportOnExit { _ = HarnessMemory.report(command.memoryMode) }
            }
            switch command {
            case let .open(input):
                let controller = EPUBPreviewController()
                reportOnExit = false
                BookLookApp.runWindow(title: input.lastPathComponent, controller: controller,
                                      size: readerSize, onLaunch: {
                    controller.open(input)
                }, onQuit: {
                    controller.stop()
                    _ = HarnessMemory.report(.open)
                })
                return EXIT_SUCCESS
            case let .snapshot(input, page, output):
                try runOffscreen(input) { controller in
                    let count = try await pageCount(controller)
                    guard (1...count).contains(page) else {
                        throw HarnessError("Page \(page) is out of range; accepted pages: 1...\(count).")
                    }
                    let image = try await controller.snapshot(page: page)
                    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                        throw HarnessError("Could not read the rendered preview image.")
                    }
                    try writePNG(NSBitmapImageRep(cgImage: cgImage), to: output)
                }
            case let .pageCount(input):
                try runOffscreen(input) { controller in
                    print(try await pageCount(controller))
                }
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

    private static func pageCount(_ controller: EPUBPreviewController) async throws -> Int {
        let count = try await controller.snapshotPageCount()
        guard count > 0 else { throw HarnessError("The reader reported no snapshot pages.") }
        return count
    }

    private static func runOffscreen(_ input: URL,
                                     operation: @escaping @MainActor (EPUBPreviewController) async throws -> Void) throws -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let delegate = OffscreenDelegate {
            let controller = EPUBPreviewController()
            let size = readerSize
            // WebKit needs a window for layout and capture, but it need not be ordered.
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()

            @MainActor func finish(_ error: Error? = nil) -> Never {
                controller.stop()
                window.contentViewController = nil
                window.close()
                if let error { reportError(error.localizedDescription) }
                let withinBudget = HarnessMemory.report(.snapshot)
                exit(error == nil && withinBudget ? EXIT_SUCCESS : EXIT_FAILURE)
            }

            let timeout = HarnessError("Timed out waiting for the EPUB reader to render.")
            #if DEBUG
            if ProcessInfo.processInfo.environment["BOOKLOOK_TEST_RENDER_TIMEOUT"] == "1" {
                finish(timeout)
            }
            #endif

            // Use an independent deadline so a stuck WebKit callback cannot hold the CLI open.
            Task { @MainActor in
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                finish(timeout)
            }
            Task { @MainActor in
                controller.open(input, showsSidebar: false)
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
