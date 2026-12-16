import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves the bundled editor, unmodified, under its own URL scheme.
final class SiteHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "kplug"
    static let editor = URL(string: "kplug://editor/en/codeplug/index.html")!

    private let root: URL

    init(root: URL) { self.root = root.standardizedFileURL }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let url = task.request.url!
        let file = root.appendingPathComponent(url.path).standardizedFileURL
        guard file.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: file) else {
            return answer(task, url, 404, "text/plain", Data())
        }
        let type = file.pathExtension == "js" ? "text/javascript"
            : UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        answer(task, url, 200, type, data)
    }

    private func answer(_ task: WKURLSchemeTask, _ url: URL, _ status: Int, _ type: String, _ data: Data) {
        let headers = ["Content-Type": type.hasPrefix("text/") ? type + "; charset=utf-8" : type, "Content-Length": "\(data.count)"]
        task.didReceive(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
