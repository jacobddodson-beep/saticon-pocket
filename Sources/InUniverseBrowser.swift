import Combine
import Foundation
import SwiftUI
import UIKit
import WebKit

/// Broadcast output layout for the In-Universe 2002 Botanical-CRT Workstation!
enum OSBroadcastMode: Int, CaseIterable, Identifiable {
    case tubeOnly  = 0  // PRIVATE: Viewers ONLY see pure 4:3 1983 Saticon footage
    case tubeBlade = 1  // ON-AIR HERO: Huge 64% 4:3 Saticon Tube + Tall 36% Mobile-Native Web Blade!
    case webPip    = 2  // ON-AIR WEB: Wide 63% Web Browser + Floating 37% Saticon PiP
    case split     = 3  // ON-AIR SPLIT: 50/50 Saticon Tube + Live Browser

    var id: Int { rawValue }
    var shortLabel: String {
        switch self {
        case .tubeOnly:  return "PRIVATE"
        case .tubeBlade: return "TUBE+WEB"
        case .webPip:    return "WEB+PIP"
        case .split:     return "SPLIT"
        }
    }
    var isOnAir: Bool { self != .tubeOnly }
}

struct PortalBookmark: Identifiable {
    let id = UUID()
    let label: String
    let url: String
}

/// One independent persistent WKWebView browser session (`WEB 1` or `WEB 2`).
final class WebTabSession: NSObject, ObservableObject, WKNavigationDelegate {
    let label: String
    @Published var urlInput: String
    @Published var currentTitle: String
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var botanicalWebTint: Bool = false {
        didSet { applyBotanicalCSS() }
    }

    let webView: WKWebView
    private let initialURL: String
    private var hasLoadedInitial: Bool = false

    init(label: String, initialURL: String) {
        self.label = label
        self.initialURL = initialURL
        self.urlInput = initialURL
        self.currentTitle = label

        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 420, height: 600), configuration: cfg)
        wv.isOpaque = true
        wv.backgroundColor = UIColor(red: 0.02, green: 0.06, blue: 0.06, alpha: 1.0)
        wv.scrollView.backgroundColor = UIColor(red: 0.02, green: 0.06, blue: 0.06, alpha: 1.0)
        wv.allowsBackForwardNavigationGestures = true
        self.webView = wv

        super.init()
        wv.navigationDelegate = self
    }

    /// Lazy-loads the initial page ONLY when the user first opens this web tab (eliminates launch WebKit thrash!).
    func ensureInitialLoad() {
        guard !hasLoadedInitial else { return }
        hasLoadedInitial = true
        navigate(to: initialURL)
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

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        DispatchQueue.main.async {
            self.isLoading = true
            self.urlInput = webView.url?.absoluteString ?? self.urlInput
            self.syncNav()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.async {
            self.isLoading = false
            self.urlInput = webView.url?.absoluteString ?? self.urlInput
            if let t = webView.title, !t.isEmpty { self.currentTitle = t }
            self.syncNav()
            if self.botanicalWebTint { self.applyBotanicalCSS() }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        DispatchQueue.main.async {
            self.isLoading = false
            self.syncNav()
        }
    }

    private func syncNav() {
        let back = webView.canGoBack
        let fwd = webView.canGoForward
        if canGoBack != back { canGoBack = back }
        if canGoForward != fwd { canGoForward = fwd }
    }

    /// Tasteful "Old-Internet / Viridian CRT" dark stylesheet that keeps photos natural
    /// AND prevents dark monochrome wordmarks (like Wikipedia's header logo) from vanishing!
    private func applyBotanicalCSS() {
        let js: String
        if botanicalWebTint {
            js = """
            (function(){
                var el = document.getElementById('saticon_crt_css');
                if(!el){ el = document.createElement('style'); el.id='saticon_crt_css'; document.head.appendChild(el); }
                el.textContent = `
                    html { filter: invert(0.90) hue-rotate(142deg) saturate(0.90) contrast(1.05) !important; background: #071413 !important; }
                    img, video, picture, canvas { filter: invert(1) hue-rotate(-142deg) !important; }
                    .mw-logo-wordmark, .mw-logo-tagline, img[src*="wordmark"], img[src*="logo-en"], img[alt="Wikipedia"] {
                        filter: invert(0.08) brightness(1.35) contrast(1.15) !important;
                    }
                `;
            })();
            """
        } else {
            js = "var el = document.getElementById('saticon_crt_css'); if(el){ el.remove(); }"
        }
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}

/// Manages our dual persistent in-universe browser tabs (`WEB 1`, `WEB 2`), persistent `LOG // PAD`,
/// and the live `ON-AIR` GPU snapshot pump into `MetalSaticonEngine`.
final class InUniverseBrowserModel: ObservableObject {
    @Published var activeTabIndex: Int = 0
    @Published var logPadText: String {
        didSet { UserDefaults.standard.set(logPadText, forKey: "saticon_log_pad_v1") }
    }

    let tabs: [WebTabSession]
    let bookmarks: [PortalBookmark] = [
        PortalBookmark(label: "WIKI",    url: "https://en.wikipedia.org/wiki/Main_Page"),
        PortalBookmark(label: "SEARCH",  url: "https://duckduckgo.com"),
        PortalBookmark(label: "ARCHIVE", url: "https://archive.org"),
        PortalBookmark(label: "YT",      url: "https://m.youtube.com"),
        PortalBookmark(label: "MAPS",    url: "https://www.openstreetmap.org"),
        PortalBookmark(label: "HN",      url: "https://news.ycombinator.com")
    ]

    private var cancellables = Set<AnyCancellable>()
    private var captureTimer: Timer?
    private var isSnapshotting: Bool = false
    private let uploadQueue = DispatchQueue(label: "com.saticon.webupload", qos: .userInitiated)
    private weak var targetEngine: MetalSaticonEngine?

    var activeTab: WebTabSession {
        tabs[min(max(activeTabIndex, 0), tabs.count - 1)]
    }

    init() {
        let t1 = WebTabSession(label: "WEB 1", initialURL: "https://en.wikipedia.org/wiki/Saticon")
        let t2 = WebTabSession(label: "WEB 2", initialURL: "https://duckduckgo.com")
        self.tabs = [t1, t2]
        self.logPadText = UserDefaults.standard.string(forKey: "saticon_log_pad_v1")
            ?? "// SATICON 83 — STREAM LOG\n• Camera: 1983 Hitachi VK-C830\n• Bridge: Sony VRD-MC3 (USB-C NCM)\n• Notes: "

        for tab in tabs {
            tab.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }.store(in: &cancellables)
        }
    }

    func setLiveCapture(enabled: Bool, engine: MetalSaticonEngine?) {
        targetEngine = engine
        captureTimer?.invalidate()
        captureTimer = nil
        guard enabled, engine != nil else { return }

        captureTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { [weak self] _ in
            self?.captureOnce()
        }
        captureOnce()
    }

    weak var overrideCaptureWebView: WKWebView? = nil

    private func captureOnce() {
        guard !isSnapshotting, let eng = targetEngine else { return }
        let wv = overrideCaptureWebView ?? activeTab.webView
        guard wv.bounds.width > 16, wv.bounds.height > 16 else { return }
        isSnapshotting = true

        let snapCfg = WKSnapshotConfiguration()
        snapCfg.snapshotWidth = NSNumber(value: 960)
        snapCfg.afterScreenUpdates = false

        wv.takeSnapshot(with: snapCfg) { [weak self] image, _ in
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
}

/// SwiftUI host that swaps cleanly between persistent `WEB 1` and `WEB 2` WKWebViews without reloading!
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
            for sub in uiView.subviews { sub.removeFromSuperview() }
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
