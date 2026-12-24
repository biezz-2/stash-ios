import SwiftUI
import WebKit

/// A service's own sign-in page. Once it has signed the user in, hands the session's cookies over, once.
struct SignInPage: View {
    let service: Service
    let done: (String) -> Void
    let cancel: () -> Void
    @Environment(\.palette) private var palette
    @State private var loading = true
    @State private var pasting = false
    @State private var pasted = ""

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Sign in to \(service.name)").stashFont(.titleSmall).lineLimit(1).padding(.horizontal, 72)
                HStack {
                    Button("Cancel", action: cancel)
                    Spacer()
                }
                .stashFont(.body)
                .padding(.horizontal, 16)
            }
            .frame(minHeight: 52)
            .background(Color(palette.surface))
            SignInWeb(service: service, loading: $loading, done: done)
                .overlay(alignment: .top) { if loading { ProgressView().padding(24) } }
            // Spotify's bot check stops some phones: the way round it is always in sight. YouTube's page hides its sign-in.
            HStack {
                Text(service == .spotify ? "Sign-in blocked or not working?" : "Tap You, then Sign in.")
                    .stashFont(.bodySmall)
                    .foregroundStyle(Color(palette.textSecondary))
                Spacer()
                Button("Paste cookie instead") { pasting = true }.stashFont(.body).frame(minHeight: 44)
            }
            .padding(.horizontal, 16)
            .background(Color(palette.surface))
        }
        .background(Color(palette.surface).ignoresSafeArea())
        .alert("Connect \(service.name)", isPresented: $pasting) {
            SecureField(service == .spotify ? "sp_dc cookie" : "Cookie", text: $pasted)
            Button("Cancel", role: .cancel) { pasted = "" }
            Button("Connect") { if !pasted.isEmpty { done(pasted) } }
        } message: {
            Text(service == .spotify
                ? "Log into Spotify in a real browser and paste your sp_dc cookie. This works even when in-app sign-in is blocked by Spotify's bot check."
                : "Paste your YouTube Music cookies to connect.")
        }
    }
}

extension Service {
    var signInURL: URL {
        // YouTube's own page: its Sign in button gets through where Google's sign-in address is often refused.
        URL(string: self == .spotify ? "https://accounts.spotify.com/login" : "https://m.youtube.com/")!
    }

    /// What Stash keeps from a browser session, or nil while nobody is signed in.
    func secret(in cookies: [HTTPCookie]) -> String? {
        let host = self == .spotify ? "open.spotify.com" : "music.youtube.com"
        let sent = cookies.filter { c in
            guard !c.value.isEmpty, c.path == "/" else { return false }
            return c.domain == host || (c.domain.hasPrefix(".") && ("." + host).hasSuffix(c.domain))
        }
        func has(_ name: String) -> Bool { sent.contains { $0.name == name } }
        switch self {
        case .spotify: return sent.first { $0.name == "sp_dc" }?.value
        case .youtubeMusic:
            guard has("SAPISID") || has("__Secure-3PAPISID"), has("LOGIN_INFO") else { return nil }
            return sent.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
    }
}

/// The web view. Its session lives in memory only: every sign-in starts fresh, and nothing is left behind on the phone.
struct SignInWeb: UIViewRepresentable {
    let service: Service
    @Binding var loading: Bool
    let done: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // As Safari on this phone names itself: both services turn away what looks like an app's web view.
        let version = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        config.applicationNameForUserAgent = "Version/\(version) Mobile/15E148 Safari/604.1"
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        config.websiteDataStore.httpCookieStore.add(context.coordinator)
        web.load(URLRequest(url: service.signInURL))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.finished = true
        web.stopLoading()
        web.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
        private let page: SignInWeb
        var finished = false
        init(_ page: SignInWeb) { self.page = page }

        func cookiesDidChange(in store: WKHTTPCookieStore) {
            store.getAllCookies { [weak self] cookies in
                guard let self, !self.finished, let secret = self.page.service.secret(in: cookies) else { return }
                self.finished = true
                self.page.done(secret)
            }
        }

        /// Keeps the sign-in on this page. An address the YouTube app has claimed would open in that app otherwise, as the ones YouTube goes
        /// on to after its cookie question and after Google's password do.
        func takenOut(_ web: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(Self.policy(for: action.request.url))
        }

        static func policy(for address: URL?) -> WKNavigationActionPolicy {
            // Any other kind opens an app, not a page.
            guard ["http", "https", "about", "blob", "data"].contains(address?.scheme?.lowercased() ?? "") else { return .cancel }
            // WebKit's "allow without trying app link": the SDK has no name for it.
            return WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow
        }

        func webView(_ web: WKWebView, didStartProvisionalNavigation: WKNavigation!) { page.loading = true }
        func webView(_ web: WKWebView, didFinish: WKNavigation!) { page.loading = false }
        func webView(_ web: WKWebView, didFail: WKNavigation!, withError: Error) { page.loading = false }
        func webView(_ web: WKWebView, didFailProvisionalNavigation: WKNavigation!, withError error: Error) {
            page.loading = false
            // A page replaced by the next one isn't a failure.
            guard let code = (error as? URLError)?.code, code != .cancelled, !finished else { return }
            web.loadHTMLString("<meta name=viewport content='width=device-width'><p style='font:17px -apple-system;text-align:center;margin:30vh 24px'>This page couldn't be loaded. Check your connection and try again.</p>", baseURL: nil)
        }

        /// "Continue with Google" opens a window of its own: shown here instead.
        func webView(_ web: WKWebView, createWebViewWith: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            web.load(action.request)
            return nil
        }
    }
}
