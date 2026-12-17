import Combine
import Foundation
import SwiftUI
import UIKit
import WebKit

/// Broadcast output layout for the In-Universe VERDANT OS Workstation!
enum OSBroadcastMode: Int, CaseIterable, Identifiable {
    case tubeOnly  = 0  // PRIVATE: Viewers ONLY see pure 4:3 tube footage
    case tubeBlade = 1  // ON-AIR HERO: Huge 64% 4:3 Tube + Tall 36% Verdant Browser Blade
    case webPip    = 2  // ON-AIR WEB: Wide 63% Web Browser + Floating 37% Tube PiP
    case split     = 3  // ON-AIR SPLIT: 50/50 Tube + Live Browser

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

/// One independent persistent WKWebView browser tab inside VERDANT OS.
/// Supports full YouTube inline video/audio playback, persistent cookies/logins,
/// `target="_blank"` new-tab opening via WKUIDelegate, Desktop/Mobile UA switching,
/// native page zoom, and live loading progress!
final class WebTabSession: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    @Published var urlInput: String
    @Published var currentTitle: String
    @Published var isLoading: Bool = false
    @Published var loadProgress: Double = 0.0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isDesktopMode: Bool = false
    @Published var pageZoom: CGFloat = 1.0
    @Published var botanicalWebTint: Bool = false {
        didSet { applyBotanicalCSS() }
    }

    /// Callback invoked when a webpage clicks a `target="_blank"` link (spawns a real new Verdant tab!)
    var onRequestNewTab: ((URL) -> Void)?

    let webView: WKWebView
    private let initialURL: String?
    private var hasLoadedInitial: Bool = false
    private var progressObs: NSKeyValueObservation?
    private var titleObs: NSKeyValueObservation?
    private var urlObs: NSKeyValueObservation?

    private static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    init(title: String = "NEW TAB", initialURL: String? = nil, sharedProcessPool: WKProcessPool) {
        self.initialURL = initialURL
        self.urlInput = initialURL ?? ""
        self.currentTitle = title

        let cfg = WKWebViewConfiguration()
        cfg.processPool = sharedProcessPool
        cfg.websiteDataStore = .default()
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.allowsAirPlayForMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 420, height: 600), configuration: cfg)
        wv.isOpaque = true
        wv.backgroundColor = UIColor(red: 0.02, green: 0.06, blue: 0.06, alpha: 1.0)
        wv.scrollView.backgroundColor = UIColor(red: 0.02, green: 0.06, blue: 0.06, alpha: 1.0)
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsLinkPreview = true
        self.webView = wv

        super.init()
        wv.navigationDelegate = self
        wv.uiDelegate = self

        // Live KVO for SPA sites like YouTube (where title & URL change without full page reloads!)
        progressObs = wv.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            let p = wv.estimatedProgress
            DispatchQueue.main.async {
                guard let self = self else { return }
                if abs(self.loadProgress - p) > 0.04 || p >= 0.99 {
                    self.loadProgress = p
                }
            }
        }
        titleObs = wv.observe(\.title, options: [.new]) { [weak self] wv, _ in
            let t = wv.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !t.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self = self, self.currentTitle != t else { return }
                self.currentTitle = t
            }
        }
        urlObs = wv.observe(\.url, options: [.new]) { [weak self] wv, _ in
            guard let s = wv.url?.absoluteString, s != "about:blank" else { return }
            DispatchQueue.main.async {
                guard let self = self, self.urlInput != s else { return }
                self.urlInput = s
                self.syncNav()
            }
        }
    }

    deinit {
        progressObs?.invalidate()
        titleObs?.invalidate()
        urlObs?.invalidate()
    }

    /// Cleanly terminates any playing YouTube video/audio before closing this tab (zero ghost audio!).
    func teardownMedia() {
        webView.stopLoading()
        webView.evaluateJavaScript("document.querySelectorAll('video,audio').forEach(m=>{try{m.pause();m.src='';}catch(e){}});", completionHandler: nil)
        webView.loadHTMLString("", baseURL: nil)
    }

    /// Lazy-loads the initial page (or styled VERDANT start portal) ONLY when first displayed!
    func ensureInitialLoad() {
        guard !hasLoadedInitial else { return }
        hasLoadedInitial = true
        if let u = initialURL, !u.isEmpty {
            navigate(to: u)
        } else {
            loadVerdantStartPortal()
        }
    }

    func loadVerdantStartPortal() {
        hasLoadedInitial = true
        urlInput = ""
        currentTitle = "SATICON // NET"
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <style>
        *{box-sizing:border-box;margin:0;padding:0;}
        body{background:#051010;color:#eefaf4;font-family:ui-monospace,Menlo,-apple-system,monospace;min-height:100vh;padding:18px 14px;
          background-image:linear-gradient(rgba(114,242,188,0.05) 1px,transparent 1px),linear-gradient(90deg,rgba(114,242,188,0.05) 1px,transparent 1px);background-size:22px 22px;}
        .hdr{display:flex;align-items:center;justify-content:space-between;border-bottom:1px solid rgba(240,178,92,0.5);padding-bottom:8px;margin-bottom:14px;}
        .brand{font-size:13px;font-weight:800;letter-spacing:2.4px;color:#ffd48e;}
        .tag{font-size:9px;color:#62fab2;letter-spacing:1.2px;}
        form{display:flex;gap:6px;margin-bottom:16px;}
        input{flex:1;background:rgba(4,14,14,0.88);border:1px solid rgba(240,178,92,0.55);color:#f0faf5;padding:9px 10px;font-family:inherit;font-size:12px;outline:none;}
        input:focus{border-color:#62fab2;}
        button{background:#62fab2;color:#041210;border:none;padding:0 14px;font-family:inherit;font-size:10px;font-weight:800;letter-spacing:1px;cursor:pointer;}
        .grid{display:grid;grid-template-columns:repeat(2,1fr);gap:8px;}
        a.tile{display:flex;flex-direction:column;gap:3px;text-decoration:none;background:rgba(8,26,26,0.78);border:1px solid rgba(168,248,216,0.25);padding:11px 10px;color:#eefaf4;}
        a.tile:active{border-color:#62fab2;background:rgba(98,250,178,0.14);}
        .tk{font-size:8px;letter-spacing:1.3px;color:#f0b25c;font-weight:700;}
        .tn{font-size:12px;font-weight:800;color:#e8faf2;}
        .td{font-size:9px;color:#98c2b4;}
        .ft{margin-top:16px;font-size:8.5px;color:#6e968a;letter-spacing:1px;text-align:center;}
        </style></head><body>
          <div class="hdr"><div class="brand">SATICON // NET</div><div class="tag">OPEN TERMINAL</div></div>
          <form onsubmit="event.preventDefault();var q=document.getElementById('q').value.trim();if(!q)return;if(q.indexOf('.')>-1&&q.indexOf(' ')===-1){location.href=q.startsWith('http')?q:'https://'+q;}else{location.href='https://www.google.com/search?q='+encodeURIComponent(q);}">
            <input id="q" type="text" placeholder="Search Google or enter any URL..." autocomplete="off" autocapitalize="none" />
            <button type="submit">GO</button>
          </form>
          <div class="grid">
            <a class="tile" href="https://m.youtube.com"><span class="tk">01 // VIDEO</span><span class="tn">YOUTUBE</span><span class="td">Watch videos inline</span></a>
            <a class="tile" href="https://www.google.com"><span class="tk">02 // INDEX</span><span class="tn">GOOGLE</span><span class="td">Web & image search</span></a>
            <a class="tile" href="https://en.wikipedia.org/wiki/Main_Page"><span class="tk">03 // ARCHIVE</span><span class="tn">WIKIPEDIA</span><span class="td">Free encyclopedia</span></a>
            <a class="tile" href="https://www.reddit.com"><span class="tk">04 // FORUMS</span><span class="tn">REDDIT</span><span class="td">Threads & communities</span></a>
            <a class="tile" href="https://archive.org"><span class="tk">05 // VAULT</span><span class="tn">ARCHIVE.ORG</span><span class="td">Wayback & retro media</span></a>
            <a class="tile" href="https://www.openstreetmap.org"><span class="tk">06 // ATLAS</span><span class="tn">MAPS</span><span class="td">World cartography</span></a>
            <a class="tile" href="https://pubchem.ncbi.nlm.nih.gov"><span class="tk">07 // CHEM</span><span class="tn">PUBCHEM</span><span class="td">Molecular database</span></a>
            <a class="tile" href="https://news.ycombinator.com"><span class="tk">08 // WIRE</span><span class="tn">HACKER NEWS</span><span class="td">Tech & culture links</span></a>
          </div>
          <div class="ft">SATICON // FULL WEB & MEDIA RUNTIME</div>
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    func navigate(to raw: String) {
        hasLoadedInitial = true
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            loadVerdantStartPortal()
            return
        }

        let finalURL: URL?
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            finalURL = URL(string: trimmed)
        } else if trimmed.contains(".") && !trimmed.contains(" ") {
            finalURL = URL(string: "https://\(trimmed)")
        } else {
            let q = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            finalURL = URL(string: "https://www.google.com/search?q=\(q)")
        }

        if let url = finalURL {
            urlInput = url.absoluteString
            webView.load(URLRequest(url: url))
        }
    }

    func goBack()    { if webView.canGoBack { webView.goBack() } }
    func goForward() { if webView.canGoForward { webView.goForward() } }
    func reloadOrStop() {
        if isLoading {
            webView.stopLoading()
        } else {
            webView.reload()
        }
    }

    func toggleDesktopMode() {
        isDesktopMode.toggle()
        webView.customUserAgent = isDesktopMode ? Self.desktopUA : nil
        if let cur = webView.url, cur.scheme?.hasPrefix("http") == true {
            // Switch mobile YouTube <-> desktop YouTube cleanly when toggling!
            var str = cur.absoluteString
            if isDesktopMode {
                str = str.replacingOccurrences(of: "://m.youtube.com", with: "://www.youtube.com")
            } else {
                str = str.replacingOccurrences(of: "://www.youtube.com", with: "://m.youtube.com")
            }
            if let u = URL(string: str) {
                webView.load(URLRequest(url: u))
                return
            }
        }
        webView.reload()
    }

    func adjustZoom(delta: CGFloat) {
        let next = min(1.5, max(0.65, (pageZoom + delta).rounded(toPlaces: 2)))
        pageZoom = next
        webView.pageZoom = next
    }

    /// Compact tab strip title (e.g. "YOUTUBE", "WIKIPEDIA", "NEW TAB")
    var shortTabTitle: String {
        let cleaned = currentTitle
            .replacingOccurrences(of: " - YouTube", with: "")
            .replacingOccurrences(of: " - Wikipedia", with: "")
            .replacingOccurrences(of: " - Google Search", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { return "TAB" }
        return String(cleaned.prefix(14)).uppercased()
    }

    // MARK: - WKNavigationDelegate
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        DispatchQueue.main.async {
            self.isLoading = true
            if let s = webView.url?.absoluteString, s != "about:blank" {
                self.urlInput = s
            }
            self.syncNav()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.async {
            self.isLoading = false
            self.loadProgress = 1.0
            if let s = webView.url?.absoluteString, s != "about:blank" {
                self.urlInput = s
            }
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

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        DispatchQueue.main.async {
            self.isLoading = false
            self.syncNav()
        }
    }

    // MARK: - WKUIDelegate (Handles `target="_blank"` links & JS popups cleanly!)
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            if let opener = onRequestNewTab {
                DispatchQueue.main.async { opener(url) }
            } else {
                webView.load(navigationAction.request)
            }
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }

    private func syncNav() {
        let back = webView.canGoBack
        let fwd = webView.canGoForward
        if canGoBack != back { canGoBack = back }
        if canGoForward != fwd { canGoForward = fwd }
    }

    /// Tasteful "Old-Internet / Viridian CRT" dark stylesheet that keeps photos & YouTube videos natural!
    private func applyBotanicalCSS() {
        let js: String
        if botanicalWebTint {
            js = """
            (function(){
                var el = document.getElementById('verdant_crt_css');
                if(!el){ el = document.createElement('style'); el.id='verdant_crt_css'; document.head.appendChild(el); }
                el.textContent = `
                    html { filter: invert(0.90) hue-rotate(142deg) saturate(0.90) contrast(1.05) !important; background: #071413 !important; }
                    img, video, picture, canvas, iframe { filter: invert(1) hue-rotate(-142deg) !important; }
                    .mw-logo-wordmark, .mw-logo-tagline, img[src*="wordmark"], img[src*="logo-en"], img[alt="Wikipedia"] {
                        filter: invert(0.08) brightness(1.35) contrast(1.15) !important;
                    }
                `;
            })();
            """
        } else {
            js = "var el = document.getElementById('verdant_crt_css'); if(el){ el.remove(); }"
        }
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let d = pow(10.0, CGFloat(places))
        return (self * d).rounded() / d
    }
}

/// Dynamic Multi-Tab Browser Manager for VERDANT OS (`+` Add Tab, `×` Close Tab, YouTube Inline Playback,
/// Persistent `LOG // PAD`, and live `ON-AIR` GPU snapshot pump into `MetalSaticonEngine`).
final class InUniverseBrowserModel: ObservableObject {
    @Published var tabs: [WebTabSession] = []
    @Published var activeTabIndex: Int = 0
    @Published var logPadText: String {
        didSet { UserDefaults.standard.set(logPadText, forKey: "saticon_log_pad_v1") }
    }

    let bookmarks: [PortalBookmark] = [
        PortalBookmark(label: "YT",      url: "https://m.youtube.com"),
        PortalBookmark(label: "GOOGLE",  url: "https://www.google.com"),
        PortalBookmark(label: "WIKI",    url: "https://en.wikipedia.org/wiki/Main_Page"),
        PortalBookmark(label: "REDDIT",  url: "https://www.reddit.com"),
        PortalBookmark(label: "ARCHIVE", url: "https://archive.org"),
        PortalBookmark(label: "MAPS",    url: "https://www.openstreetmap.org"),
        PortalBookmark(label: "HN",      url: "https://news.ycombinator.com")
    ]

    /// Optional sound hook fired when adding/closing browser tabs!
    var onTabAdded: (() -> Void)?
    var onTabClosed: (() -> Void)?

    private let sharedProcessPool = WKProcessPool()
    private var tabCancellables: [UUID: AnyCancellable] = [:]
    private var captureTimer: Timer?
    private var isSnapshotting: Bool = false
    private var snapshotStartedAt: CFAbsoluteTime = 0
    private let uploadQueue = DispatchQueue(label: "com.saticon.webupload", qos: .userInitiated)
    private weak var targetEngine: MetalSaticonEngine?
    private let fallbackTab: WebTabSession

    var activeTab: WebTabSession {
        guard !tabs.isEmpty else { return fallbackTab }
        return tabs[min(max(activeTabIndex, 0), tabs.count - 1)]
    }

    init() {
        self.logPadText = UserDefaults.standard.string(forKey: "saticon_log_pad_v1")
            ?? "// SATICON — STREAM LOG\n• Notes: "
        self.fallbackTab = WebTabSession(title: "SATICON // NET", initialURL: nil, sharedProcessPool: sharedProcessPool)

        let t1 = makeTab(title: "YOUTUBE", url: "https://m.youtube.com")
        let t2 = makeTab(title: "SATICON // NET", url: nil)
        self.tabs = [t1, t2]
        self.activeTabIndex = 0
    }

    deinit {
        captureTimer?.invalidate()
        captureTimer = nil
    }

    private func makeTab(title: String, url: String?) -> WebTabSession {
        let tab = WebTabSession(title: title, initialURL: url, sharedProcessPool: sharedProcessPool)
        tab.onRequestNewTab = { [weak self] targetURL in
            self?.addTab(url: targetURL.absoluteString, select: true)
        }
        tabCancellables[tab.id] = tab.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        return tab
    }

    /// Spawns a new browser tab (with optional URL, or VERDANT Start Portal) and switches to it!
    @discardableResult
    func addTab(url: String? = nil, title: String? = nil, select: Bool = true) -> WebTabSession {
        // Cap at 10 live WebViews to protect iOS memory while streaming 1080p60 + CoreML!
        if tabs.count >= 10, let oldest = tabs.first {
            closeTab(id: oldest.id, playSFX: false)
        }
        let label = title ?? (url == nil ? "SATICON // NET" : "LOADING…")
        let tab = makeTab(title: label, url: url)
        tabs.append(tab)
        if select {
            activeTabIndex = tabs.count - 1
            tab.ensureInitialLoad()
        }
        onTabAdded?()
        return tab
    }

    /// Closes a tab cleanly (stops any playing YouTube audio immediately!) and keeps at least 1 tab alive.
    func closeTab(id: UUID, playSFX: Bool = true) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let removed = tabs.remove(at: idx)
        removed.teardownMedia()
        tabCancellables.removeValue(forKey: removed.id)

        if tabs.isEmpty {
            let fresh = makeTab(title: "SATICON // NET", url: nil)
            tabs = [fresh]
            activeTabIndex = 0
            fresh.ensureInitialLoad()
        } else if activeTabIndex >= tabs.count {
            activeTabIndex = tabs.count - 1
        } else if idx < activeTabIndex {
            activeTabIndex = max(0, activeTabIndex - 1)
        }
        tabs[activeTabIndex].ensureInitialLoad()
        if playSFX { onTabClosed?() }
    }

    func selectTab(index: Int) {
        guard index >= 0 && index < tabs.count else { return }
        activeTabIndex = index
        tabs[index].ensureInitialLoad()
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
        let now = CFAbsoluteTimeGetCurrent()
        // Auto-recover if a previous WebKit snapshot callback was ever dropped during tab/window teardown!
        if isSnapshotting && (now - snapshotStartedAt) > 2.0 {
            isSnapshotting = false
        }
        guard !isSnapshotting, let eng = targetEngine else { return }
        let wv = overrideCaptureWebView ?? activeTab.webView
        // Skip snapshotting unattached off-screen WebViews (saves WebKit IPC when viewing CAM/AUD/REC tabs!)
        guard wv.window != nil, wv.bounds.width > 16, wv.bounds.height > 16 else { return }
        isSnapshotting = true
        snapshotStartedAt = now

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
                DispatchQueue.main.async { self.isSnapshotting = false }
            }
        }
    }
}

/// SwiftUI host that swaps cleanly between persistent dynamic WKWebViews without reloading!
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
