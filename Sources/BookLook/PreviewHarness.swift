import AppKit
import BookLookKit

@MainActor
enum PreviewHarness {
    nonisolated private static let usage = """
    Usage:
      BookLook --open <file>
      BookLook --snapshot <file> --page N --out <png>
      BookLook --thumbnail <file> --size N --out <png>
    """

    private enum Command {
        case open(URL)
        case snapshot(URL, output: URL)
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
            guard arguments.count == 6, arguments[4] == "--out", !arguments[5].isEmpty else {
                throw HarnessError(PreviewHarness.usage)
            }
            let output = URL(fileURLWithPath: arguments[5])
            switch (arguments[0], arguments[2]) {
            case ("--snapshot", "--page"):
                guard Int(arguments[3]) == 1 else {
                    throw HarnessError("Only page 1 is available for the placeholder preview.")
                }
                self = .snapshot(input, output: output)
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
            case .snapshot: return .snapshot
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
                let file = try readInput(input)
                let controller = PlaceholderPreviewController(file: file)
                reportOnExit = false
                BookLookApp.runWindow(title: file.name, controller: controller, size: controller.preferredContentSize) {
                    _ = HarnessMemory.report(.open)
                }
                return EXIT_SUCCESS
            case let .snapshot(input, output):
                let file = try readInput(input)
                try writePNG(snapshot(file), to: output)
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

    private static func snapshot(_ file: BookFile) throws -> NSBitmapImageRep {
        _ = NSApplication.shared
        let controller = PlaceholderPreviewController(file: file)
        let view = controller.view
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw HarnessError("Could not allocate a bitmap for the preview.")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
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
