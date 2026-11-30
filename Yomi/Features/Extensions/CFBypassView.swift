import SwiftUI
import WebKit
import UIKit

// MARK: - CFBypassView

/// Full-browser sheet that lets the user complete a Cloudflare challenge for any source.
/// Once cf_clearance is detected for a domain, cookies are copied into the source plugin's own jar (S192 — before,
/// into the store every plugin read) and into the shared store, which covers, reader pages and Keiyoushi read.
struct CFBypassView: View {
    var initialURL: String
    /// The JS plugin this page is for; nil for Keiyoushi sources (they read the shared store through the bridge).
    var cookieJar: PluginCookieJar? = nil
    /// Website mode (L3b, S171): a source's site opened from its extension's details page, like Mihon's WebView — same
    /// cookie store, so a Cloudflare check or a login done here also reaches the plugin. Done is always available.
    var isWebsite = false
    var onSuccess: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var urlText:   String
    @State private var committed = false
    @State private var bypassed: [String] = []
    @State private var browserStatus = "Waiting for page"
    @State private var browserEvents: [String] = []
    /// The page's web view, for saving its localStorage/sessionStorage to the plugin when the sheet closes.
    @State private var webBox = WebViewBox()

    init(initialURL: String = "https://", isWebsite: Bool = false, cookieJar: PluginCookieJar? = nil,
         onSuccess: @escaping () -> Void) {
        self.initialURL = initialURL
        self.isWebsite  = isWebsite
        self.cookieJar  = cookieJar
        self.onSuccess  = onSuccess
        _urlText = State(initialValue: initialURL)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                urlBar
                Divider()
                if !bypassed.isEmpty {
                    successBanner
                    Divider()
                }
                Text(browserStatus).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                Button("Open in Safari") {
                    if let url = URL(string: initialURL), ["http", "https"].contains(url.scheme?.lowercased() ?? "") { UIApplication.shared.open(url) }
                }.font(.caption).padding(.bottom, 8)
                Button("Copy Browser Diagnostics") {
                    UIPasteboard.general.string = browserEvents.joined(separator: "\n")
                }.font(.caption).padding(.bottom, 8)
                CFWebViewRepresentable(
                    urlText:   $urlText,
                    committed: $committed,
                    cookieJar: cookieJar,
                    webBox: webBox,
                    onStatus: { event in
                        browserStatus = event
                        browserEvents.append(event)
                        if browserEvents.count > 100 { browserEvents.removeFirst() }
                    },
                    onBypassed: { host in
                        bypassed.append(host)
                    }
                )
            }
            .navigationTitle(isWebsite ? (URL(string: initialURL)?.host() ?? "Website") : "Bypass Cloudflare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        Task {
                            await saveWebStorage()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        Task {
                            // Website mode: a login has no cf_clearance to wait for — hand the plugin this site's cookies.
                            if isWebsite { await CFCookieCopy.copySiteCookies(of: initialURL, to: cookieJar) }
                            await saveWebStorage()
                            onSuccess()
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(bypassed.isEmpty && !isWebsite)
                }
            }
        }
    }

    /// LNReader's `webStorageUtilized` (S209, WebviewScreen.tsx, MIT): what the site's page keeps in localStorage /
    /// sessionStorage (often a login token) is saved for the plugin, which reads it with
    /// `require('@libs/storage').localStorage.get()`. Only for a JS plugin's own page (it has a cookie jar).
    private func saveWebStorage() async {
        guard let jar = cookieJar, let webView = webBox.webView,
              let json = try? await webView.evaluateJavaScript(
                "JSON.stringify({l: Object.assign({}, window.localStorage), s: Object.assign({}, window.sessionStorage)})")
                as? String,
              let both = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return }
        let store = PluginStore.forPlugin(jar.id)
        for (key, part) in [(PluginStore.localStorageKey, "l"), (PluginStore.sessionStorageKey, "s")] {
            guard let object = both[part],
                  let data = try? JSONSerialization.data(withJSONObject: object) else { continue }
            store.set(key, String(data: data, encoding: .utf8))
        }
    }

    // MARK: - URL bar

    private var urlBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("https://", text: $urlText)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit { committed.toggle() }
            Button {
                committed.toggle()
            } label: {
                Text("Go")
                    .font(.subheadline)
                    .foregroundStyle(.tint)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - Success banner

    private var successBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Clearance cookie detected — access not confirmed")
                    .font(.subheadline).fontWeight(.medium)
                Text(bypassed.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.08))
    }
}

// Restrict source browsers to web URLs, same-site navigation and explicit address-bar loads.
private enum PanelPunkWebProtection {
    static func configuration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsInlineMediaPlayback = false
        return config
    }

    // Compile before navigation so advertising scripts cannot run during initial page load.
    @MainActor
    static func prepare(_ webView: WKWebView, url: URL) async -> Bool {
        guard let host = url.host()?.lowercased(),
              ["comichubfree.com", "xoxocomic.com", "xoxocomics.com"].contains(where: { sameSite(host, $0) })
        else { return true }
        let rules = """
        [
          {"trigger":{"url-filter":".*","load-type":["third-party"],"resource-type":["script","media","popup"]},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https://challenges[.]cloudflare[.]com/"},"action":{"type":"ignore-previous-rules"}}
        ]
        """
        do {
            guard let list = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "panelpunk-source-protection-v1", encodedContentRuleList: rules) else {
                print("PanelPunk content filter returned no rule list; loading without filter")
                return true
            }
            webView.configuration.userContentController.removeAllContentRuleLists()
            webView.configuration.userContentController.add(list)
            return true
        } catch {
            print("PanelPunk content filter failed: \(error); loading without filter")
            return true
        }
    }

    static func allows(_ action: WKNavigationAction, host: String?) -> Bool {
        guard let url = action.request.url,
              let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme),
              let destination = url.host()?.lowercased(),
              let frame = action.targetFrame else { return false }
        guard frame.isMainFrame else {
            // Keep challenge frames available; reject other third-party frame navigations.
            return sameSite(destination, host) || destination == "challenges.cloudflare.com"
        }
        return sameSite(destination, host)
    }

    static func sameSite(_ destination: String, _ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        let a = destination.hasPrefix("www.") ? String(destination.dropFirst(4)) : destination
        let b = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return a == b || a.hasSuffix("." + b)
    }
}

// MARK: - CFWebViewRepresentable

/// Lets the sheet reach its web view (to read the page's web storage on close).
@MainActor private final class WebViewBox {
    weak var webView: WKWebView?
}

private struct CFWebViewRepresentable: UIViewRepresentable {
    @Binding var urlText:   String
    @Binding var committed: Bool
    var cookieJar: PluginCookieJar?
    var webBox: WebViewBox
    var onStatus: (String) -> Void
    var onBypassed: (String) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView(frame: .zero, configuration: PanelPunkWebProtection.configuration())
        wv.customUserAgent = CFBypassConstants.userAgent
        wv.navigationDelegate = context.coordinator
        context.coordinator.webView = wv
        webBox.webView = wv
        navigate(wv, coordinator: context.coordinator)
        return wv
    }

    func updateUIView(_ wv: WKWebView, context: Context) {
        guard context.coordinator.lastCommit != committed else { return }
        context.coordinator.lastCommit = committed
        navigate(wv, coordinator: context.coordinator)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(cookieJar: cookieJar, onBypassed: onBypassed, onStatus: onStatus)
    }

    private func navigate(_ wv: WKWebView, coordinator: Coordinator) {
        let trimmed = urlText.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host() else { return }
        coordinator.allowedHost = host
        wv.stopLoading()
        Task { @MainActor in
            guard await PanelPunkWebProtection.prepare(wv, url: url),
                  coordinator.allowedHost == host else { return }
            wv.load(URLRequest(url: url))
        }
    }

    // MARK: Coordinator

    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?
        let cookieJar: PluginCookieJar?
        var onBypassed: (String) -> Void
        var onStatus: (String) -> Void
        var lastCommit = false
        var allowedHost: String?
        private var pollTimer: Timer?
        private var bypassed = Set<String>()

        init(cookieJar: PluginCookieJar?, onBypassed: @escaping (String) -> Void, onStatus: @escaping (String) -> Void) {
            self.cookieJar = cookieJar
            self.onBypassed = onBypassed
            self.onStatus = onStatus
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let allowed = PanelPunkWebProtection.allows(navigationAction, host: allowedHost)
            if !allowed {
                let host = navigationAction.request.url?.host() ?? navigationAction.request.url?.scheme ?? "Unknown"
                let frame = navigationAction.targetFrame.map { $0.isMainFrame ? "main frame" : "subframe" } ?? "new window"
                onStatus("Navigation blocked: \(host) (\(frame))")
            }
            decisionHandler(allowed ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onStatus("Page loaded — source access not yet confirmed")
            if let title = webView.title { onStatus("Page title: " + String(title.prefix(160))) }
            startPolling(webView: webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let e = error as NSError
            onStatus("Browser error: \(e.domain) (\(e.code))")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let e = error as NSError
            onStatus("Browser error: \(e.domain) (\(e.code))")
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse {
                onStatus("HTTP \(response.statusCode) — \(response.url?.host() ?? "Unknown")")
            }
            decisionHandler(.allow)
        }

        // Start (or restart) polling for cf_clearance cookies after every page load.
        private func startPolling(webView: WKWebView) {
            pollTimer?.invalidate()
            var ticks = 0
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self, weak webView] t in
                guard let self, let webView else { t.invalidate(); return }
                ticks += 1
                if ticks > 75 { t.invalidate(); return } // 60 s safety cap

                webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                    guard let self else { return }
                    for cookie in cookies where CFBypassConstants.clearanceCookieNames.contains(cookie.name) {
                        let raw    = cookie.domain
                        let domain = raw.hasPrefix(".") ? String(raw.dropFirst()) : raw
                        guard PanelPunkWebProtection.sameSite(domain, self.allowedHost),
                              !self.bypassed.contains(domain) else { continue }
                        self.bypassed.insert(domain)

                        // Copy all cookies for this domain to the plugin's jar and the shared store.
                        CFCookieCopy.store(CFCookieCopy.matching(cookies, host: domain), in: self.cookieJar)
                        DispatchQueue.main.async { self.onBypassed(domain) }
                    }
                }
            }
        }

        deinit { pollTimer?.invalidate() }
    }
}

// MARK: - CFBypassManager

/// Shared constants for the CF bypass system.
enum CFBypassConstants {
    /// User-Agent used by both JSBridge (SOURCE._fetchSync) and the bypass WKWebView.
    /// Cloudflare binds cf_clearance to the UA that solved the challenge — they must match.
    nonisolated static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    /// Cookies that mean "the site's bot check passed". Cloudflare sets cf_clearance; Batcave's own guard (S208, its
    /// Keiyoushi extension opens a WebView on a redirect to /_c) sets __guard_trust.
    nonisolated static let clearanceCookieNames: Set<String> = ["cf_clearance", "__guard_trust"]
}

enum CFBypassManager {
    /// Passes in flight, by host: Browse, a detail page and the reader can hit the same blocked site at once — they
    /// share one hidden web view instead of starting three (A5, S209).
    @MainActor private static var inFlight: [String: Task<Bool, Never>] = [:]
    /// When a hidden pass last failed, by host. A site that needs a human (a captcha) would otherwise cost 30 s on
    /// every chapter opened; for 5 minutes Yomi goes straight to the manual "Bypass Cloudflare" instead.
    @MainActor private static var lastFailure: [String: Date] = [:]
    static let failureCooldown: TimeInterval = 300

    /// Loads url in an off-screen full-size WKWebView, polls for cf_clearance for up to 30 s.
    /// Copies the site's cookies to the plugin's jar and HTTPCookieStorage.shared on success.
    /// Uses CFBypassConstants.userAgent so the clearance cookie is valid for URLSession requests too.
    @MainActor
    static func autoBypass(url: URL, cookieJar: PluginCookieJar?) async -> Bool {
        let host = url.host()?.lowercased() ?? url.absoluteString
        if let running = inFlight[host] { return await running.value }
        if let failed = lastFailure[host], Date().timeIntervalSince(failed) < failureCooldown { return false }
        let task = Task { @MainActor in
            let helper = AutoBypassHelper(cookieJar: cookieJar)   // held for the whole wait; `run` captures it weakly
            let passed = await helper.run(url: url)
            withExtendedLifetime(helper) {}
            return passed
        }
        inFlight[host] = task
        let success = await task.value
        inFlight[host] = nil
        lastFailure[host] = success ? nil : Date()
        return success
    }
}

// MARK: - AutoBypassHelper

private final class AutoBypassHelper: NSObject, WKNavigationDelegate {
    private let cookieJar: PluginCookieJar?
    private var url: URL?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var webView: WKWebView?
    private var pollTimer: Timer?
    private var finished = false
    private var collectedCookies: [HTTPCookie] = []
    private var timeoutTask: Task<Void, Never>?

    init(cookieJar: PluginCookieJar?) { self.cookieJar = cookieJar }

    @MainActor
    func run(url: URL) async -> Bool {
        let windowScene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
        // keyWindow available on UIWindowScene since iOS 15.
        guard let window = windowScene?.keyWindow ?? windowScene?.windows.first else { return false }

        // Full-size off-screen — Cloudflare Turnstile needs a real viewport to run its JS.
        // Use windowScene.screen to avoid deprecated UIScreen.main (iOS 26+).
        let screenBounds = windowScene?.screen.bounds ?? window.bounds
        let frame = CGRect(x: 0, y: screenBounds.height + 1,
                           width: screenBounds.width, height: screenBounds.height)
        let wv = WKWebView(frame: frame, configuration: PanelPunkWebProtection.configuration())
        // UA must match CFBypassConstants.userAgent — cf_clearance is bound to the UA that solved the challenge.
        wv.customUserAgent = CFBypassConstants.userAgent
        wv.navigationDelegate = self
        webView = wv
        self.url = url
        guard await PanelPunkWebProtection.prepare(wv, url: url) else { return false }
        window.addSubview(wv)
        wv.load(URLRequest(url: url))

        return await withCheckedContinuation { [weak self] cont in
            self?.continuation = cont
            self?.timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                DispatchQueue.main.async { self?.finish(success: false) }
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        startPolling(webView: webView)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(PanelPunkWebProtection.allows(navigationAction, host: url?.host()) ? .allow : .cancel)
    }

    // Also restart polling on server redirects (CF sometimes redirects before didFinish).
    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        startPolling(webView: webView)
    }

    private func startPolling(webView: WKWebView) {
        pollTimer?.invalidate()
        var ticks = 0
        // Poll every 0.5 s for up to 30 s (60 ticks), matching the timeout task.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self, weak webView] t in
            guard let self, let webView, !self.finished else { t.invalidate(); return }
            ticks += 1
            if ticks > 60 { t.invalidate(); return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                DispatchQueue.main.async {
                    guard !self.finished else { return }
                    // This site's clearance only: WebKit's store is shared, so another site's old cf_clearance used
                    // to end the wait at once as a "success" (A5, S209).
                    let site = CFCookieCopy.matching(cookies, host: self.url?.host() ?? "")
                    guard site.contains(where: { CFBypassConstants.clearanceCookieNames.contains($0.name) }) else { return }
                    self.collectedCookies = cookies
                    t.invalidate()
                    self.finish(success: true)
                }
            }
        }
    }

    private func finish(success: Bool) {
        guard !finished else { return }
        finished = true
        pollTimer?.invalidate()
        timeoutTask?.cancel()
        webView?.removeFromSuperview()
        webView = nil
        if success {
            // Only the challenged site's cookies — the off-screen view shares WebKit's store with every other page.
            CFCookieCopy.store(CFCookieCopy.matching(collectedCookies, host: url?.host() ?? ""), in: cookieJar)
        }
        continuation?.resume(returning: success)
        continuation = nil
    }

    deinit { pollTimer?.invalidate() }
}

// MARK: - CFCookieCopy

/// Moving WebKit cookies to where requests read them (S192).
enum CFCookieCopy {
    nonisolated static func matching(_ cookies: [HTTPCookie], host: String) -> [HTTPCookie] {
        PluginCookieJar.matching(cookies, host: host)
    }

    /// The plugin's jar (when there is one) and the shared store — covers, reader pages and Keiyoushi read that one.
    nonisolated static func store(_ cookies: [HTTPCookie], in jar: PluginCookieJar?) {
        for c in cookies { HTTPCookieStorage.shared.setCookie(c) }
        jar?.importCookies(cookies)
    }

    /// Website mode's Done: everything WebKit holds for that site.
    @MainActor
    static func copySiteCookies(of urlString: String, to jar: PluginCookieJar?) async {
        guard let host = URL(string: urlString)?.host() else { return }
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        store(matching(all, host: host), in: jar)
    }
}
