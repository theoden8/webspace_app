import UIKit
import Social
import MobileCoreServices
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        WebSpaceLog.line("viewDidLoad", carries: .noUserData)
        extractPayload { payload in
            DispatchQueue.main.async {
                if let html = payload?.html, !html.isEmpty {
                    WebSpaceLog.line("extracted HTML (\(html.count) chars)", carries: .noUserData)
                    self.handOffHtml(html, title: payload?.htmlTitle, source: payload?.htmlSource) {
                        self.finish()
                    }
                    return
                }
                guard let url = payload?.url, !url.isEmpty else {
                    WebSpaceLog.line("nothing extracted; dismissing", carries: .noUserData)
                    self.finish(); return
                }
                WebSpaceLog.line("extracted URL: \(url)", carries: .userData)
                self.handOffUrl(url) {
                    self.finish()
                }
            }
        }
    }

    private struct SharePayload {
        var url: String?
        var html: String?
        var htmlTitle: String?
        var htmlSource: String?
    }

    /// Pulls the first usable payload off the share's attachments. HTML files
    /// win over URLs (Dart dispatches HTML first), so a page shared *as a file*
    /// becomes a new site rather than being mistaken for a link.
    private func extractPayload(_ done: @escaping (SharePayload?) -> Void) {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            done(nil); return
        }
        let providers = items.compactMap { $0.attachments }.flatMap { $0 }
        guard !providers.isEmpty else { done(nil); return }

        let htmlType = UTType.html.identifier
        let urlType = UTType.url.identifier
        let fileUrlType = UTType.fileURL.identifier
        let textType = UTType.plainText.identifier

        let group = DispatchGroup()
        let lock = NSLock()
        var payload = SharePayload()

        let setHtml: (String, String?) -> Void = { content, filename in
            guard !content.isEmpty else { return }
            lock.lock(); defer { lock.unlock() }
            if payload.html == nil {
                payload.html = content
                payload.htmlTitle = ShareHandoff.guessTitle(html: content, filename: filename)
                payload.htmlSource = filename
            }
        }
        let setUrl: (String?) -> Void = { value in
            guard let value = value, !value.isEmpty else { return }
            lock.lock(); defer { lock.unlock() }
            if payload.url == nil { payload.url = value }
        }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(htmlType) {
                group.enter()
                provider.loadItem(forTypeIdentifier: htmlType, options: nil) { value, _ in
                    if let parsed = ShareViewController.htmlString(from: value) {
                        setHtml(parsed.content, parsed.filename)
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(fileUrlType) {
                group.enter()
                provider.loadItem(forTypeIdentifier: fileUrlType, options: nil) { value, _ in
                    if let url = value as? URL,
                       ShareHandoff.isHtmlName(url.lastPathComponent),
                       let data = try? Data(contentsOf: url),
                       let s = String(data: data, encoding: .utf8) {
                        setHtml(s, url.lastPathComponent)
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.data.identifier),
                      ShareHandoff.isHtmlName(provider.suggestedName) {
                // Some apps expose an .html attachment only as generic data;
                // the suggested name is the only HTML signal.
                let suggested = provider.suggestedName
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.data.identifier, options: nil) { value, _ in
                    if let parsed = ShareViewController.htmlString(from: value) {
                        setHtml(parsed.content, parsed.filename ?? suggested)
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(urlType) {
                group.enter()
                provider.loadItem(forTypeIdentifier: urlType, options: nil) { value, _ in
                    if let url = value as? URL {
                        let scheme = url.scheme?.lowercased()
                        if scheme == "http" || scheme == "https" {
                            setUrl(url.absoluteString)
                        } else if url.isFileURL,
                                  ShareHandoff.isHtmlName(url.lastPathComponent),
                                  let data = try? Data(contentsOf: url),
                                  let s = String(data: data, encoding: .utf8) {
                            setHtml(s, url.lastPathComponent)
                        }
                    } else if let s = value as? String {
                        setUrl(ShareHandoff.firstHttpUrl(in: s))
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(textType) {
                group.enter()
                provider.loadItem(forTypeIdentifier: textType, options: nil) { value, _ in
                    if let s = value as? String {
                        setUrl(ShareHandoff.firstHttpUrl(in: s))
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: .global()) { done(payload) }
    }

    private static func htmlString(from value: Any?) -> (content: String, filename: String?)? {
        if let url = value as? URL {
            guard let data = try? Data(contentsOf: url),
                  let s = String(data: data, encoding: .utf8) else { return nil }
            return (s, url.lastPathComponent)
        }
        if let data = value as? Data {
            guard let s = String(data: data, encoding: .utf8) else { return nil }
            return (s, nil)
        }
        if let s = value as? String { return (s, nil) }
        return nil
    }

    private func handOffUrl(_ url: String, completion: @escaping () -> Void) {
        if let defaults = AppGroup.defaults {
            defaults.set(url, forKey: AppGroup.pendingShareUrlKey)
            WebSpaceLog.line("wrote URL to app group", carries: .noUserData)
        } else {
            WebSpaceLog.line("app group \(AppGroup.id) unavailable; URL not persisted", carries: .noUserData)
        }
        guard let openUrl = ShareHandoff.shareUrl(for: url) else {
            completion()
            return
        }
        WebSpaceLog.line("opening host app via \(openUrl.absoluteString)", carries: .userData)
        openHostApp(openUrl, completion: completion)
    }

    /// HTML can't ride a URL scheme, so the document is written to the shared
    /// app-group container and the app is woken with a bare `webspace://openhtml`
    /// trigger; the app drains the container on its next share poll.
    private func handOffHtml(_ content: String, title: String?, source: String?, completion: @escaping () -> Void) {
        let fm = FileManager.default
        if let container = fm.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id) {
            let fileURL = container.appendingPathComponent(AppGroup.pendingShareHtmlFile)
            do {
                try content.data(using: .utf8)?.write(to: fileURL, options: .atomic)
                WebSpaceLog.line("wrote HTML to app group container", carries: .noUserData)
            } catch {
                WebSpaceLog.line("failed to write HTML: \(error.localizedDescription)", carries: .noUserData)
            }
        } else {
            WebSpaceLog.line("app group unavailable; HTML not persisted", carries: .noUserData)
        }
        if let defaults = AppGroup.defaults {
            if let title = title {
                defaults.set(title, forKey: AppGroup.pendingShareHtmlTitleKey)
            } else {
                defaults.removeObject(forKey: AppGroup.pendingShareHtmlTitleKey)
            }
            if let source = source {
                defaults.set(source, forKey: AppGroup.pendingShareHtmlSourceKey)
            } else {
                defaults.removeObject(forKey: AppGroup.pendingShareHtmlSourceKey)
            }
        }
        guard let openUrl = ShareHandoff.htmlUrl else {
            completion()
            return
        }
        WebSpaceLog.line("opening host app via \(openUrl.absoluteString)", carries: .userData)
        openHostApp(openUrl, completion: completion)
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    /// Opens the host app via the registered `webspace://` URL scheme.
    ///
    /// The trick is to walk the responder chain until we find the
    /// `UIApplication` instance attached to the extension's window, then
    /// call the **public** `application.open(_:options:completionHandler:)`
    /// API on it (iOS 18+) or fall back to `perform("openURL:")` (iOS < 18).
    ///
    /// Apple gated the private `perform(openURL:)` selector and the
    /// `extensionContext.open(_:)` path on share extensions in iOS 18+,
    /// but the public `UIApplication.open` call invoked on a
    /// responder-chain-discovered UIApplication still works — this is
    /// what `share_handler`/LocalSend use.
    ///
    /// The completion runs synchronously after the dispatch is fired off.
    /// `application.open` itself is best-effort and asynchronous; iOS
    /// will continue the launch even after we call `completeRequest`.
    private func openHostApp(_ url: URL, completion: @escaping () -> Void) {
        var responder: UIResponder? = self
        while let r = responder {
            if let application = r as? UIApplication {
                if #available(iOS 18.0, *) {
                    application.open(url, options: [:]) { success in
                        WebSpaceLog.line("UIApplication.open returned \(success)", carries: .noUserData)
                    }
                    WebSpaceLog.line("dispatched open via responder-chain UIApplication (iOS 18+ public API)", carries: .noUserData)
                } else {
                    let _ = application.perform(NSSelectorFromString("openURL:"), with: url)
                    WebSpaceLog.line("dispatched openURL via responder-chain UIApplication (legacy selector)", carries: .noUserData)
                }
                completion()
                return
            }
            responder = r.next
        }
        WebSpaceLog.line("no UIApplication on responder chain — host app fallback to app-group only", carries: .noUserData)
        completion()
    }
}
