import AppKit

@main
@MainActor
struct BookLookApp {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if !arguments.isEmpty {
            exit(PreviewHarness.run(arguments))
        }
        runWindow(title: "BookLook", controller: SetupViewController(), size: SetupViewController.windowSize)
    }

    static func runWindow(title: String, controller: NSViewController, size: NSSize,
                          onLaunch: (() -> Void)? = nil, onQuit: (() -> Void)? = nil) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit BookLook", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        menu.addItem(fileItem)
        app.mainMenu = menu

        let delegate = WindowDelegate(title: title, controller: controller, size: size,
                                      onLaunch: onLaunch, onQuit: onQuit)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class WindowDelegate: NSObject, NSApplicationDelegate {
    private let window: NSWindow
    private let onLaunch: (() -> Void)?
    private let onQuit: (() -> Void)?

    init(title: String, controller: NSViewController, size: NSSize,
         onLaunch: (() -> Void)?, onQuit: (() -> Void)?) {
        self.onLaunch = onLaunch
        self.onQuit = onQuit
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(size)
        window.contentMinSize = NSSize(width: 320, height: 200)
        window.title = title
        window.center()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        onLaunch?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onQuit?()
    }
}
