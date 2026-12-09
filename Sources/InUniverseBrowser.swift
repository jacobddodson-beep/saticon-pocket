import Foundation
import SwiftUI
import UIKit
import WebKit

/// Broadcast output layout for the In-Universe 2002 Botanical-CRT Workstation!
enum OSBroadcastMode: Int, CaseIterable, Identifiable {
    case tubeOnly = 0  // PRIVATE: Viewers only see clean 4:3 1983 Saticon footage (you browse privately!)
    case osDesk   = 1  // ON-AIR DESK: Live NET browser (64%) + floating 4:3 Saticon PiP (36%) + CRT frame!
    case osSplit  = 2  // ON-AIR SPLIT: 50/50 Saticon Tube + Live NET browser inside the Botanical-CRT frame!

    var id: Int { rawValue }
    var shortLabel: String {
        switch self {
        case .tubeOnly: return "PRIVATE"
        case .osDesk:   return "OS DESK"
        case .osSplit:  return "SPLIT"
        }
    }
    var isOnAir: Bool { self != .tubeOnly }
}

struct PortalBookmark: Identifiable {
    let id = UUID()
    let label: String
    let url: String
}

/// Persistent In-Universe 2002 Cyber-Botanical Web Terminal + Live GPU Snapshot Pump + Stream Log Pad.
/// Lives permanently inside SaticonPocket so you NEVER leave the app or expose iOS notifications/Safari!
final class InUniverseBrowserModel: NSObject, ObservableObject, WKNavigationDelegate {
    @Published var urlInput: String = "https://en.wikipedia.org/wiki/Saticon"
    @Published var currentTitle: String = "NET // TERMINAL"
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var botanicalWebTint: Bool = false {
        didSet { applyBotanicalCSS() }
    }
    @Published var showLogPad: Bool = false
    @Published var logPadText: String {
        didSet { UserDefaults.standard.set(logPadText, forKey: "saticon_log_pad_v1") }
    }

    let bookmarks: [PortalBookmark] = [
        PortalBookmark(label: "WIKI",    url: "https://en.wikipedia.org/wiki/Main_Page"),
        PortalBookmark(label: "SEARCH",  url: "https://duckduckgo.com"),
        PortalBookmark(label: "ARCHIVE", url: "https://archive.org"),
        PortalBookmark(label: "YT",      url: "https://m.youtube.com"),
        PortalBookmark(label: "MAPS",    url: "https://www.openstreetmap.org"),
        PortalBookmark(label: "HN",      url: "https://news.ycombinator.com")
    ]

    let webView: WKWebView
    private var captureTimer: Timer?
    private var isSnapshotting: Bool = false
    private let uploadQueue = DispatchQueue(label: "com.saticon.webupload", qos: .userInitiated)
    private weak var targetEngine: MetalSaticonEngine?

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 420, height: 560), configuration: cfg)
        wv.isOpaque = true
        wv.backgroundColor = UIColor(red: 0.02, green: 0.06, blue: 0.06, alpha: 1.0)
        wv.scrollView.backgroundColor = UIColor(red: 0.02, green: 0.06, blue: 0.06, alpha: 1.0)
        wv.allowsBackForwardNavigationGestures = true
        self.webView = wv

        let savedPad = UserDefaults.standard.string(forKey: "saticon_log_pad_v1")
            ?? "// SATICON 83 — STREAM LOG\n• Camera: 1983 Hitachi VK-C830\n• Bridge: Sony VRD-MC3 (USB-C NCM)\n• Notes: "
        self.logPadText = savedPad

        super.init()
        wv.navigationDelegate = self
        navigate(to: urlInput)
    }

    func navigate(to raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let finalURL: URL?
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            finalURL = URL(string: trimmed)
        } else if trimmed.contains(".") && !trimmed.contains(" ") {
            finalURL = URL(string: "https://\(trimmed)")
        } else {
            let q = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            finalURL = URL(string: "https://duckduckgo.com/?q=\(q)")
        }

        if let url = finalURL {
            urlInput = url.absoluteString
            webView.load(URLRequest(url: url))
        }
    }

    func goBack()    { if webView.canGoBack { webView.goBack() } }
    func goForward() { if webView.canGoForward { webView.goForward() } }
    func reload()    { webView.reload() }

    // MARK: - Live ON-AIR Snapshot Capture -> Metal OS Broadcast Compositor
    func setLiveCapture(enabled: Bool, engine: MetalSaticonEngine?) {
        targetEngine = engine
        captureTimer?.invalidate()
        captureTimer = nil
        guard enabled, engine != nil else { return }

        // Smooth 12 Hz snapshot pump keeps YouTube/Photos OS Desk crisp with zero 59.94p video stutter!
        captureTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { [weak self] _ in
            self?.captureOnce()
        }
        captureOnce()
    }

    private func captureOnce() {
        guard !isSnapshotting, let eng = targetEngine else { return }
        guard webView.bounds.width > 16, webView.bounds.height > 16 else { return }
        isSnapshotting = true

        let snapCfg = WKSnapshotConfiguration()
        snapCfg.snapshotWidth = NSNumber(value: 960)
        snapCfg.afterScreenUpdates = false

        webView.takeSnapshot(with: snapCfg) { [weak self] image, _ in
            guard let self = self else { return }
            if let cg = image?.cgImage {
                self.uploadQueue.async {
                    eng.updateBrowserSnapshot(cg)
                    DispatchQueue.main.async { self.isSnapshotting = false }
                }
            } else {
                self.isSnapshotting = false
            }
        }
    }

    // MARK: - WKNavigationDelegate
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        DispatchQueue.main.async {
            self.isLoading = true
            self.urlInput = webView.url?.absoluteString ?? self.urlInput
            self.syncNavState()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.async {
            self.isLoading = false
            self.urlInput = webView.url?.absoluteString ?? self.urlInput
            self.currentTitle = (webView.title?.isEmpty == false) ? (webView.title ?? "NET") : "NET // TERMINAL"
            self.syncNavState()
            if self.botanicalWebTint { self.applyBotanicalCSS() }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        DispatchQueue.main.async {
            self.isLoading = false
            self.syncNavState()
        }
    }

    private func syncNavState() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    /// Optional tasteful "Old-Internet / Viridian CRT" filter on web pages when toggled ON!
    private func applyBotanicalCSS() {
        let js: String
        if botanicalWebTint {
            js = """
            (function(){
                var el = document.getElementById('saticon_crt_css');
                if(!el){ el = document.createElement('style'); el.id='saticon_crt_css'; document.head.appendChild(el); }
                el.textContent = 'html { filter: invert(0.90) hue-rotate(138deg) saturate(0.88) contrast(1.06) !important; background: #071413 !important; } img, video, picture, canvas { filter: invert(1) hue-rotate(-138deg) !important; }';
            })();
            """
        } else {
            js = "var el = document.getElementById('saticon_crt_css'); if(el){ el.remove(); }"
        }
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}

/// SwiftUI host that mounts the persistent `WKWebView` cleanly without recreating it on tab switches.
struct PersistentWebViewHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let container = UIView(frame: .zero)
        container.backgroundColor = UIColor(red: 0.02, green: 0.06, blue: 0.06, alpha: 1.0)
        attach(webView, to: container)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if webView.superview !== uiView {
            attach(webView, to: uiView)
        }
    }

    private func attach(_ wv: WKWebView, to container: UIView) {
        wv.removeFromSuperview()
        wv.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            wv.topAnchor.constraint(equalTo: container.topAnchor),
            wv.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }
}
