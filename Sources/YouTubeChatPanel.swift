import SwiftUI
import WebKit

/// Built-in YouTube Live Chat popout viewer (zero OAuth / API key friction!).
/// Paste your YouTube Live Video ID (or full URL) and watch viewer comments scroll
/// cleanly beside your live Saticon viewfinder over 5G / Wi-Fi.
struct YouTubeChatWebView: UIViewRepresentable {
    let videoIDOrURL: String

    private var chatURL: URL? {
        let raw = videoIDOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("http") {
            if raw.contains("live_chat") { return URL(string: raw) }
            // Extract v= or youtu.be/ video ID
            if let comps = URLComponents(string: raw),
               let v = comps.queryItems?.first(where: { $0.name == "v" })?.value {
                return URL(string: "https://www.youtube.com/live_chat?v=\(v)&is_popout=1&dark_theme=1")
            }
            if let last = URL(string: raw)?.lastPathComponent, last.count >= 8 {
                return URL(string: "https://www.youtube.com/live_chat?v=\(last)&is_popout=1&dark_theme=1")
            }
        }
        return URL(string: "https://www.youtube.com/live_chat?v=\(raw)&is_popout=1&dark_theme=1")
    }

    final class Coordinator {
        var lastRequestedKey: String = ""
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = UIColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 0.92)
        // Desktop UA ensures YouTube renders full live_chat popout cleanly!
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
        if let url = chatURL {
            context.coordinator.lastRequestedKey = videoIDOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let key = videoIDOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key != context.coordinator.lastRequestedKey else { return }
        context.coordinator.lastRequestedKey = key
        if let url = chatURL {
            web.load(URLRequest(url: url))
        }
    }
}
