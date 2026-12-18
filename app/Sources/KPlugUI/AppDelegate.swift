import AppKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var editor: EditorController?

    nonisolated public override init() { super.init() }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = menu()
        guard let site = Bundle.main.url(forResource: "site", withExtension: nil) else {
            fatalError("The editor's files are missing. Build the app with build.sh.")
        }
        let editor = EditorController(site: site, data: Bundle.main.url(forResource: "data", withExtension: nil))
        self.editor = editor
        editor.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task {
            do { try await editor.load() } catch { editor.show("The editor couldn't be opened", error.localizedDescription) }
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        editor?.mayClose() ?? true ? .terminateNow : .terminateCancel
    }

    public func applicationWillTerminate(_ notification: Notification) { editor?.bridge.closeAll() }

    @objc private func openProject() {
        NSWorkspace.shared.open(URL(string: "https://github.com/donttellmeimcute/dm32-web-cps-flasher")!)
    }

    private func menu() -> NSMenu {
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let item = NSMenuItem()
            item.submenu = NSMenu(title: title)
            items.forEach { item.submenu!.addItem($0) }
            return item
        }
        func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            NSMenuItem(title: title, action: action, keyEquivalent: key)
        }
        let project = item("Open25 Codeplug Editor Project", #selector(openProject))
        project.target = self
        let main = NSMenu()
        main.addItem(submenu("KPlug CPS", [
            item("About KPlug CPS", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(),
            item("Hide KPlug CPS", #selector(NSApplication.hide(_:)), "h"), .separator(),
            item("Quit KPlug CPS", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        main.addItem(submenu("Edit", [
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ]))
        main.addItem(submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ]))
        main.addItem(submenu("Help", [project]))
        return main
    }
}
