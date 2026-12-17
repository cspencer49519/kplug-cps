import AppKit
import WebKit

/// The window with the editor page in it.
@MainActor
final class EditorController: NSWindowController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, NSWindowDelegate {
    let web: WKWebView
    let bridge = RadioBridge()
    /// Where to save a file of this name; nil when the user cancels.
    var chooseDestination: (String) async -> URL? = { _ in nil }
    private let picker = PortPicker()

    /// The website's own header, introduction and footer, and the choice between a cable and a Bluetooth radio (the
    /// app asks itself).
    private static let style = """
    .site-header, .page-head, .creator-wrap, .site-footer, .skip,
    #editor .ed-head select[aria-label] { display: none !important; }
    """

    /// Texts of the progress bar that the editor page lacks, added before its scripts read them.
    private static let texts = """
    document.addEventListener('readystatechange', () => {
        const list = document.getElementById('i18n');
        if (list) list.textContent = JSON.stringify({
            'flash.stay_on_page': 'Keep the radio connected and turned on until this finishes.',
            'flash.progress.waiting': 'Waiting for the radio ({s} s)',
            ...JSON.parse(list.textContent) });
    }, { once: true });
    """

    init(site: URL, storage: WKWebsiteDataStore = .default()) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = storage
        config.setURLSchemeHandler(SiteHandler(root: site), forURLScheme: SiteHandler.scheme)
        // A read goes on at full speed while the window is covered.
        config.preferences.inactiveSchedulingPolicy = .none
        let controller = config.userContentController
        let addStyle = "document.addEventListener('DOMContentLoaded', () => { const s = document.createElement('style'); s.textContent = `\(Self.style)`; document.head.append(s); });"
        for source in [RadioBridge.script, Self.texts, addStyle] {
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        controller.addScriptMessageHandler(bridge, contentWorld: .page, name: "radio")
        web = WKWebView(frame: .zero, configuration: config)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "KPlug CPS"
        window.contentView = web
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("Editor")
        super.init(window: window)

        bridge.web = web
        bridge.choosePort = { [weak self, weak window] in
            guard let self, let window else { return nil }
            return await self.picker.choose(in: window)
        }
        chooseDestination = { [weak window] name in
            guard let window else { return nil }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name
            return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
        }
        web.navigationDelegate = self
        web.uiDelegate = self
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Loads the editor with every web address blocked: the page works from the bundled files alone, and nothing about
    /// the radio or its codeplug may leave the Mac.
    func load() async throws {
        let rules = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}}]"#
        guard let list = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "offline", encodedContentRuleList: rules)
        else { throw PortError("The web block list could not be made.") }
        web.configuration.userContentController.add(list)
        web.load(URLRequest(url: SiteHandler.editor))
    }

    // MARK: Closing

    /// True when nothing is being written, or the user stops it anyway.
    func mayClose() -> Bool {
        guard bridge.isWriting else { return true }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "The radio is still being written"
        alert.informativeText = "If you stop now, the radio keeps a mix of the old and the new codeplug until you write it again."
        alert.addButton(withTitle: "Keep Writing")
        alert.addButton(withTitle: "Stop Anyway").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        bridge.closeAll()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { mayClose() }

    // MARK: Navigation and files

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return .download }
        guard let url = action.request.url else { return .cancel }
        if url.scheme == SiteHandler.scheme, url.path == SiteHandler.editor.path { return .allow }
        if action.navigationType == .linkActivated { openOutside(url) }
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        action.request.url.map(openOutside)
        return nil
    }

    private func openOutside(_ url: URL) {
        if url.scheme == "https" { NSWorkspace.shared.open(url) }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let url = await chooseDestination(suggestedFilename) else { return nil }
        // The panel has already asked about replacing; WebKit itself refuses to overwrite.
        try? FileManager.default.removeItem(at: url)
        return url
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if (error as? URLError)?.code != .cancelled { show("The file wasn't saved", error.localizedDescription) }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard let window else { return nil }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        bridge.closeAll()
        webView.reload()
    }

    func show(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        if let window { alert.beginSheetModal(for: window) }
    }
}
