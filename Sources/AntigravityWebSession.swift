import AppKit
import WebKit
import Foundation

@MainActor
final class AntigravityWebSession: NSObject, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate {
    static let shared = AntigravityWebSession()

    private let defaultPortalURL = URL(string: "https://antigravity.google.com")!
    private let safariUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private var loginWindow: NSWindow?
    private var loginWebView: WKWebView?
    private var loginPollTask: Task<Void, Never>?

    // Keep the user's already-navigated "Models & Usage" WebView warm offscreen
    // so 3-minute auto-refresh & manual refresh can click the in-page ↻ button directly.
    private var warmHostWindow: NSWindow?
    private var warmWebView: WKWebView?

    private var hiddenWebView: WKWebView?
    private var hiddenPollTask: Task<Void, Never>?
    private var pendingContinuation: CheckedContinuation<LiveQuotaResult, Never>?
    private var onLiveUpdate: ((LiveQuotaResult) -> Void)?

    private var lastLiveResult: LiveQuotaResult?
    private var lastLiveAt: Date?
    private var lastLivePoolCount: Int = 0
    private var lastDOMSyncAt: Date?

    private var lastUsageURL: URL {
        if let saved = UserDefaults.standard.string(forKey: "antigravity_last_usage_url"),
           let url = URL(string: saved),
           (url.host ?? "").lowercased().contains("antigravity.google") {
            return url
        }
        return defaultPortalURL
    }

    private var cookieFilePath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.config/aiquotabar/antigravity_cookie"
    }

    func setLiveUpdateHandler(_ handler: @escaping (LiveQuotaResult) -> Void) {
        self.onLiveUpdate = handler
    }

    // MARK: - Open Interactive Login Window

    func openLoginWindow() {
        if let existing = loginWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        // Reuse the warm WebView if we already have one on Models & Usage
        let webView: WKWebView
        let shouldLoad: Bool
        if let warm = warmWebView {
            warmWebView = nil
            warmHostWindow?.contentView = nil
            warmHostWindow?.orderOut(nil)
            webView = warm
            shouldLoad = false
        } else {
            webView = makeConfiguredWebView()
            shouldLoad = true
        }
        webView.navigationDelegate = self
        self.loginWebView = webView

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1020, height: 740),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "登录 Antigravity（打开 Settings → Models 后自动同步）"
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentView = webView

        self.loginWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        if shouldLoad {
            webView.load(URLRequest(url: lastUsageURL))
        } else {
            Task {
                _ = try? await webView.evaluateJavaScript(Self.clickRefreshModelsJS)
            }
        }
        startLoginWindowPolling()
    }

    private func startLoginWindowPolling() {
        loginPollTask?.cancel()
        loginPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, let webView = self.loginWebView else { break }
                let urlStr = webView.url?.absoluteString.lowercased() ?? ""
                if urlStr.contains("antigravity.google") {
                    await self.scrapeDOM(from: webView, isLoginWindow: true)
                }
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === loginWindow {
            loginPollTask?.cancel()
            loginPollTask = nil

            // Preserve the live WebView in an offscreen host window if it's on antigravity.google
            if let wv = loginWebView,
               (wv.url?.absoluteString.lowercased() ?? "").contains("antigravity.google") {
                loginWindow?.contentView = nil
                parkWarmWebView(wv)
            } else {
                loginWebView?.stopLoading()
            }

            loginWebView = nil
            loginWindow = nil
        }
    }

    private func parkWarmWebView(_ webView: WKWebView) {
        let host: NSWindow
        if let existing = warmHostWindow {
            host = existing
        } else {
            let w = NSWindow(
                contentRect: NSRect(x: -3000, y: -3000, width: 1080, height: 760),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            w.alphaValue = 0.0
            w.ignoresMouseEvents = true
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
            warmHostWindow = w
            host = w
        }
        webView.frame = NSRect(x: 0, y: 0, width: 1080, height: 760)
        host.contentView = webView
        host.orderBack(nil)
        self.warmWebView = webView
    }

    // MARK: - Paste Cookie Dialog

    func promptPasteCookie() {
        let alert = NSAlert()
        alert.messageText = "粘贴 Antigravity 网页 Cookie"
        alert.informativeText = "在 Chrome/Safari 打开 antigravity.google.com → 开发者工具(⌥⌘I) → Network → 复制任意请求的 Cookie 请求头粘贴到下方（仅保存在本机 0600 权限文件，不读取系统钥匙串）。"
        alert.addButton(withTitle: "保存并同步")
        alert.addButton(withTitle: "取消")

        let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        input.placeholderString = "例如：SID=...; __Secure-1PSID=...; ..."
        alert.accessoryView = input

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        let raw = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        saveCookieHeader(raw)
        Task {
            await injectCookieHeaderIntoStore(raw)
            let result = await fetchSilently()
            onLiveUpdate?(result)
        }
    }

    private func saveCookieHeader(_ raw: String) {
        let dir = (cookieFilePath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: cookieFilePath, contents: Data(raw.utf8), attributes: [.posixPermissions: 0o600])
    }

    private func loadSavedCookieHeader() -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: cookieFilePath)),
              let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty else {
            return nil
        }
        return str
    }

    private func injectCookieHeaderIntoStore(_ header: String) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cleaned = header.replacingOccurrences(of: "Cookie:", with: "", options: [.caseInsensitive, .anchored])
        let pairs = cleaned.split(separator: ";")
        for pair in pairs {
            let trimmed = pair.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }

            for domain in [".google.com", "antigravity.google.com"] {
                let props: [HTTPCookiePropertyKey: Any] = [
                    .domain: domain,
                    .path: "/",
                    .name: name,
                    .value: value,
                    .secure: "TRUE"
                ]
                if let cookie = HTTPCookie(properties: props) {
                    await store.setCookie(cookie)
                }
            }
        }
    }

    private func hasGoogleAuthCookies() async -> Bool {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return cookies.contains { cookie in
            let d = cookie.domain.lowercased()
            let n = cookie.name
            return d.contains("google.com") && (n == "SID" || n == "__Secure-1PSID" || n == "__Secure-3PSID")
        }
    }

    // MARK: - Silent Background Fetch

    func fetchSilently() async -> LiveQuotaResult {
        if let saved = loadSavedCookieHeader() {
            await injectCookieHeaderIntoStore(saved)
        }

        let loggedIn = await hasGoogleAuthCookies()
        if !loggedIn {
            lastLiveResult = nil
            lastLiveAt = nil
            return LiveQuotaResult(
                planName: "Antigravity / agy",
                statusText: "未登录",
                isLive: false,
                windows: [],
                errorMessage: "点下方「登录 Antigravity」或「粘贴 Cookie」即可同步桌面端与 agy 共享额度"
            )
        }

        // Fast path: if we already have an active loginWebView or parked warmWebView on Models & Usage,
        // click its in-page ↻ refresh button and scrape fresh values directly!
        if let activeWV = loginWebView ?? warmWebView {
            let urlStr = activeWV.url?.absoluteString.lowercased() ?? ""
            if urlStr.contains("antigravity.google") {
                _ = try? await activeWV.evaluateJavaScript(Self.autoOpenModelsJS)
                _ = try? await activeWV.evaluateJavaScript(Self.clickRefreshModelsJS)
                for _ in 0..<5 {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    if let fresh = await scrapeDOMReturningResult(from: activeWV, isLoginWindow: activeWV === loginWebView) {
                        return fresh
                    }
                }
            }
        }

        if let old = pendingContinuation {
            pendingContinuation = nil
            old.resume(returning: cachedOrFallbackResult(
                statusText: "已取消",
                errorMessage: "已发起新的刷新请求"
            ))
        }

        return await withCheckedContinuation { continuation in
            self.pendingContinuation = continuation

            let webView = makeConfiguredWebView()
            webView.navigationDelegate = self
            self.hiddenWebView = webView
            webView.load(URLRequest(url: lastUsageURL))

            hiddenPollTask?.cancel()
            hiddenPollTask = Task { @MainActor [weak self] in
                for step in 0..<18 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, self.pendingContinuation != nil, let wv = self.hiddenWebView else { return }
                    let urlStr = wv.url?.absoluteString.lowercased() ?? ""
                    if urlStr.contains("accounts.google.com") {
                        self.lastLiveResult = nil
                        self.lastLiveAt = nil
                        self.finishPending(with: LiveQuotaResult(
                            planName: "Antigravity / agy",
                            statusText: "登录已失效",
                            isLive: false,
                            windows: [],
                            errorMessage: "Google 会话已过期，请点击「登录 Antigravity」重新登录"
                        ))
                        return
                    }
                    if urlStr.contains("antigravity.google") {
                        if step == 3 || step == 7 || step == 11 {
                            _ = try? await wv.evaluateJavaScript(Self.autoOpenModelsJS)
                        }
                        if let fresh = await self.scrapeDOMReturningResult(from: wv, isLoginWindow: false) {
                            // Promote this working WebView to warmWebView so subsequent refreshes are instant!
                            self.hiddenWebView = nil
                            self.parkWarmWebView(wv)
                            self.finishPending(with: fresh)
                            return
                        }
                    }
                }
                guard let self, self.pendingContinuation != nil else { return }
                self.finishPending(with: self.cachedOrFallbackResult(
                    statusText: "待打开用量页",
                    errorMessage: "后台暂未自动打开 Models 面板；请点「登录 Antigravity」打开 Settings → Models 即可自动保活并定时刷新"
                ))
            }
        }
    }

    private func cachedOrFallbackResult(statusText: String, errorMessage: String) -> LiveQuotaResult {
        if let cached = lastLiveResult {
            let timeStr: String
            if let at = lastLiveAt {
                let fmt = DateFormatter()
                fmt.dateFormat = "HH:mm"
                timeStr = "已同步 \(fmt.string(from: at))"
            } else {
                timeStr = "已同步"
            }
            return LiveQuotaResult(
                planName: cached.planName,
                statusText: timeStr,
                isLive: true,
                windows: cached.windows,
                errorMessage: nil
            )
        }
        return LiveQuotaResult(
            planName: "Antigravity / agy",
            statusText: statusText,
            isLive: false,
            windows: [],
            errorMessage: errorMessage
        )
    }

    private func finishPending(with result: LiveQuotaResult) {
        hiddenPollTask?.cancel()
        hiddenPollTask = nil
        hiddenWebView?.stopLoading()
        hiddenWebView = nil

        if let cont = pendingContinuation {
            pendingContinuation = nil
            cont.resume(returning: result)
        }
    }

    // MARK: - WKWebView Setup & DOM Scraper

    private func makeConfiguredWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()

        let controller = WKUserContentController()
        controller.add(self, name: "antigravityUsage")

        let script = WKUserScript(source: Self.hookJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        controller.addUserScript(script)
        config.userContentController = controller

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1080, height: 760), configuration: config)
        webView.customUserAgent = safariUA
        return webView
    }

    private func scrapeDOM(from webView: WKWebView, isLoginWindow: Bool) async {
        _ = await scrapeDOMReturningResult(from: webView, isLoginWindow: isLoginWindow)
    }

    private func scrapeDOMReturningResult(from webView: WKWebView, isLoginWindow: Bool) async -> LiveQuotaResult? {
        guard let raw = try? await webView.evaluateJavaScript(Self.domExtractJS) as? String,
              let data = raw.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let currentURL = webView.url?.absoluteString,
           currentURL.lowercased().contains("antigravity.google") {
            UserDefaults.standard.set(currentURL, forKey: "antigravity_last_usage_url")
        }
        return handleInterceptedPayload(payload, fromLoginWindow: isLoginWindow)
    }

    // MARK: - Receive Intercepted Quota Payload

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "antigravityUsage",
              let payload = message.body as? [String: Any] else { return }
        let fromLogin = (message.webView === loginWebView)
        _ = handleInterceptedPayload(payload, fromLoginWindow: fromLogin)
    }

    @discardableResult
    private func handleInterceptedPayload(_ payload: [String: Any], fromLoginWindow: Bool) -> LiveQuotaResult? {
        guard let result = parseWebPayload(payload), !result.windows.isEmpty else { return nil }
        let source = (payload["source"] as? String) ?? ""

        // Avoid letting a partial network response clobber a richer DOM snapshot taken moments ago
        if source == "network",
           let domAt = lastDOMSyncAt,
           Date().timeIntervalSince(domAt) < 120,
           result.windows.count < lastLivePoolCount {
            return nil
        }

        if source == "dom" {
            lastDOMSyncAt = Date()
        }
        self.lastLiveResult = result
        self.lastLiveAt = Date()
        self.lastLivePoolCount = result.windows.count

        if fromLoginWindow {
            loginWindow?.title = "✅ 已同步 Antigravity 额度（关闭窗口后仍会后台自动刷新）"
        }
        if pendingContinuation != nil {
            finishPending(with: result)
        }
        onLiveUpdate?(result)
        return result
    }

    private func parseWebPayload(_ payload: [String: Any]) -> LiveQuotaResult? {
        let planName = (payload["planName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? lastLiveResult?.planName
            ?? "Antigravity / agy"
        var windows: [QuotaWindow] = []
        var seenTitles = Set<String>()

        if let pools = payload["pools"] as? [[String: Any]] {
            for pool in pools {
                let rawType = ((pool["type"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let remainingVal: Int?
                if let rem = pool["remainingPercent"] as? Double {
                    remainingVal = Int(rem.rounded())
                } else if let rem = pool["remainingPercent"] as? Int {
                    remainingVal = rem
                } else if let used = pool["usedFraction"] as? Double {
                    let norm = used > 1.0 ? (used / 100.0) : used
                    remainingVal = Int(((1.0 - norm) * 100.0).rounded())
                } else if let used = pool["usedFraction"] as? Int {
                    let norm = used > 1 ? (Double(used) / 100.0) : Double(used)
                    remainingVal = Int(((1.0 - norm) * 100.0).rounded())
                } else {
                    remainingVal = nil
                }

                guard let remRaw = remainingVal else { continue }
                let remaining = max(0, min(100, remRaw))

                let lower = rawType.lowercased()
                let title: String
                let defaultWindowSec: Double
                switch lower {
                case "gemini_5h":
                    title = "Gemini 5 小时"
                    defaultWindowSec = 18000
                case "gemini_weekly":
                    title = "Gemini 每周"
                    defaultWindowSec = 604800
                case "partner_5h":
                    title = "Claude/GPT 5 小时"
                    defaultWindowSec = 18000
                case "partner_weekly":
                    title = "Claude/GPT 每周"
                    defaultWindowSec = 604800
                default:
                    if lower.contains("claude") || lower.contains("gpt") || lower.contains("partner") || lower.contains("third") || lower.contains("第三方") {
                        if lower.contains("week") || lower.contains("每周") {
                            title = "Claude/GPT 每周"
                            defaultWindowSec = 604800
                        } else {
                            title = "Claude/GPT 5 小时"
                            defaultWindowSec = 18000
                        }
                    } else if lower.contains("week") || lower.contains("每周") {
                        title = "Gemini 每周"
                        defaultWindowSec = 604800
                    } else if lower.contains("5h") || lower.contains("five") || lower.contains("gemini") || lower.contains("当前") {
                        title = "Gemini 5 小时"
                        defaultWindowSec = 18000
                    } else {
                        title = rawType.isEmpty ? "当前额度" : rawType
                        defaultWindowSec = 18000
                    }
                }

                guard !seenTitles.contains(title) else { continue }
                seenTitles.insert(title)

                let resetRaw = (pool["resetAt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let (resetText, pace) = formatWebReset(resetRaw, windowSec: defaultWindowSec)
                windows.append(QuotaWindow(
                    title: title,
                    remainingPercent: remaining,
                    resetText: resetText,
                    paceMarkerPercent: pace
                ))
            }
        }

        guard !windows.isEmpty else { return nil }
        return LiveQuotaResult(
            planName: planName,
            statusText: "实时已连接",
            isLive: true,
            windows: windows,
            errorMessage: nil
        )
    }

    private func formatWebReset(_ raw: String?, windowSec: Double) -> (String, Int) {
        guard let raw, !raw.isEmpty else { return ("满额未消耗", 50) }

        let fmtFrac = ISO8601DateFormatter()
        fmtFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fmtPlain = ISO8601DateFormatter()
        fmtPlain.formatOptions = [.withInternetDateTime]

        if let date = fmtFrac.date(from: raw) ?? fmtPlain.date(from: raw) {
            let sec = max(0, Int(date.timeIntervalSinceNow))
            let pace = max(0, min(100, Int((Double(sec) / windowSec * 100.0).rounded())))
            return (formatCountdown(seconds: sec), pace)
        }

        if let num = Double(raw) {
            let epochSec = num > 10_000_000_000 ? (num / 1000.0) : num
            let sec = max(0, Int(epochSec - Date().timeIntervalSince1970))
            let pace = max(0, min(100, Int((Double(sec) / windowSec * 100.0).rounded())))
            return (formatCountdown(seconds: sec), pace)
        }

        if let sec = parseEnglishDurationSeconds(raw) {
            let pace = max(0, min(100, Int((Double(sec) / windowSec * 100.0).rounded())))
            return (formatCountdown(seconds: sec), pace)
        }

        let clean = raw
            .replacingOccurrences(of: "重置时间：", with: "")
            .replacingOccurrences(of: "重置时间:", with: "")
            .replacingOccurrences(of: "Resets in ", with: "")
            .replacingOccurrences(of: "Resets at ", with: "")
            .replacingOccurrences(of: "Resets ", with: "")
            .replacingOccurrences(of: "Refreshes in ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return (clean.isEmpty ? "网页已同步" : "\(clean) 重置", 50)
    }

    private func parseEnglishDurationSeconds(_ text: String) -> Int? {
        let lower = text.lowercased()
        let pattern = #"(\d+)\s*(day|days|d|hour|hours|hr|hrs|h|minute|minutes|min|mins|m)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = lower as NSString
        let matches = regex.matches(in: lower, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }

        var total = 0
        for m in matches {
            let numStr = ns.substring(with: m.range(at: 1))
            let unit = ns.substring(with: m.range(at: 2))
            guard let v = Int(numStr) else { continue }
            if unit.hasPrefix("d") {
                total += v * 86400
            } else if unit.hasPrefix("h") {
                total += v * 3600
            } else if unit.hasPrefix("m") {
                total += v * 60
            }
        }
        return total > 0 ? total : nil
    }

    private func formatCountdown(seconds: Int) -> String {
        if seconds <= 60 { return "即将重置" }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let mins = (seconds % 3600) / 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h 后重置" : "\(days) 天后重置"
        } else if hours > 0 {
            return "\(hours)h \(mins)m 后重置"
        } else {
            return "\(mins)m 后重置"
        }
    }

    // MARK: - Injected JavaScript

    // Click the in-page ↻ refresh button next to "Models & Usage"
    private static let clickRefreshModelsJS = """
    (function() {
      try {
        var headings = Array.from(document.querySelectorAll('h1, h2, h3, div, span'));
        var header = headings.find(function(el) {
          var t = (el.innerText || '').trim();
          return /^Models\\s*&\\s*Usage$/i.test(t) && el.children.length === 0;
        });
        if (header && header.parentElement) {
          var btn = header.parentElement.querySelector('button, [role="button"], svg');
          if (btn) {
            btn.click();
            return 'clicked_header_refresh';
          }
        }
        var btns = Array.from(document.querySelectorAll('button, [role="button"]'));
        var refBtn = btns.find(function(b) {
          var label = (b.getAttribute('aria-label') || b.getAttribute('title') || b.innerText || '').toLowerCase();
          return /refresh|reload|sync|刷新/.test(label);
        });
        if (refBtn) {
          refBtn.click();
          return 'clicked_refresh_btn';
        }
        return 'no_refresh_btn';
      } catch (e) {
        return 'err';
      }
    })();
    """

    private static let autoOpenModelsJS = """
    (function() {
      try {
        var text = document.body ? document.body.innerText : '';
        if (/Models\\s*&\\s*Usage|Five Hour Limit Remaining|Weekly Limit Remaining/i.test(text)) {
          return 'already_open';
        }
        var clickable = Array.from(document.querySelectorAll('button, a, [role="button"], [role="menuitem"], [role="tab"]'));
        var modelsTab = clickable.find(function(el) {
          var t = (el.innerText || el.getAttribute('aria-label') || '').trim();
          return /^Models$/i.test(t) || /^Models\\s*&\\s*Usage$/i.test(t);
        });
        if (modelsTab) {
          modelsTab.click();
          return 'clicked_models';
        }
        var settingsBtn = clickable.find(function(el) {
          var t = (el.innerText || el.getAttribute('aria-label') || el.getAttribute('title') || el.getAttribute('data-tooltip') || '').trim();
          return /settings|设置|preferences/i.test(t);
        });
        if (settingsBtn) {
          settingsBtn.click();
          return 'clicked_settings';
        }
        document.dispatchEvent(new KeyboardEvent('keydown', { key: ',', code: 'Comma', metaKey: true, bubbles: true }));
        return 'dispatched_shortcut';
      } catch (e) {
        return 'err';
      }
    })();
    """

    private static let hookJS = """
    (function() {
      if (window.__aiQuotaBarAntigravityHooked) return;
      window.__aiQuotaBarAntigravityHooked = true;

      function scanObject(node, depth, out) {
        if (!node || typeof node !== 'object' || depth > 7) return;
        if (Array.isArray(node)) {
          for (var i = 0; i < node.length; i++) scanObject(node[i], depth + 1, out);
          return;
        }
        var remFrac = (typeof node.remainingFraction === 'number') ? node.remainingFraction
                    : (typeof node.remaining_fraction === 'number' ? node.remaining_fraction : null);
        var pctUsed = (typeof node.percentageUsed === 'number') ? node.percentageUsed
                    : (typeof node.usedFraction === 'number' ? node.usedFraction
                    : (typeof node.usedPercent === 'number' ? node.usedPercent : null));
        var remPct  = (typeof node.remainingPercent === 'number') ? node.remainingPercent
                    : (typeof node.percentRemaining === 'number' ? node.percentRemaining : null);

        if (remFrac !== null || pctUsed !== null || remPct !== null) {
          var label = node.poolType || node.modelId || node.model || node.pool || node.name || node.title || node.type || '';
          var resetAt = node.resetTime || node.resetAt || node.windowRefreshesAt || node.refreshesAt || (node.gxu && node.gxu.windowRefreshesAt) || '';
          if (remFrac !== null) {
            var rp = remFrac <= 1.0 ? Math.round(remFrac * 100) : Math.round(remFrac);
            out.push({ type: String(label), remainingPercent: rp, resetAt: String(resetAt) });
          } else if (remPct !== null) {
            out.push({ type: String(label), remainingPercent: Math.round(remPct), resetAt: String(resetAt) });
          } else if (pctUsed !== null) {
            out.push({ type: String(label), usedFraction: pctUsed, resetAt: String(resetAt) });
          }
        }

        var keys = Object.keys(node);
        for (var k = 0; k < keys.length; k++) {
          var v = node[keys[k]];
          if (v && typeof v === 'object') scanObject(v, depth + 1, out);
        }
      }

      function tryExtract(text) {
        if (!text || typeof text !== 'string' || text.length < 20) return;
        if (!/(remainingFraction|percentageUsed|usedFraction|remainingPercent|windowRefreshesAt|resetTime|retrieveUserQuota|getUsageInfo)/i.test(text)) return;
        try {
          var cleaned = text.replace(/^\\)\\]\\}'\\s*/, '');
          var obj = JSON.parse(cleaned);
          var pools = [];
          scanObject(obj, 0, pools);
          if (pools.length > 0 && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.antigravityUsage) {
            window.webkit.messageHandlers.antigravityUsage.postMessage({
              source: 'network',
              planName: '',
              pools: pools
            });
          }
        } catch (e) {}
      }

      var origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function() {
          return origFetch.apply(this, arguments).then(function(resp) {
            try {
              var clone = resp.clone();
              clone.text().then(tryExtract).catch(function(){});
            } catch (e) {}
            return resp;
          });
        };
      }

      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function() {
        this.addEventListener('load', function() {
          try { tryExtract(this.responseText); } catch (e) {}
        });
        return origSend.apply(this, arguments);
      };
    })();
    """

    private static let domExtractJS = """
    (function() {
      try {
        var text = document.body ? document.body.innerText : '';
        if (!text || text.length < 20) return '';

        var planName = 'Antigravity / agy';
        var exactPlan = text.match(/Your plan\\s*:\\s*([^\\n]+)/i) || text.match(/当前方案[：:]\\s*([^\\n]+)/i);
        if (exactPlan && exactPlan[1]) {
          planName = exactPlan[1].trim();
        }

        function extractWindow(sectionText, startRegex, stopRegex) {
          var m = sectionText.match(startRegex);
          if (!m) return null;
          var sub = sectionText.slice(m.index + m[0].length);
          if (stopRegex) {
            var sm = sub.match(stopRegex);
            if (sm) sub = sub.slice(0, sm.index);
          }
          sub = sub.slice(0, 260);
          var pctMatch = sub.match(/(\\d{1,3})\\s*%/);
          if (!pctMatch) return null;
          var pct = parseInt(pctMatch[1], 10);
          if (isNaN(pct)) return null;

          var resetAt = '';
          var refreshMatch = sub.match(/refresh(?:es)?\\s+in\\s+([^.\\n]+)/i)
                          || sub.match(/resets?\\s+(?:in|at)\\s+([^.\\n]+)/i)
                          || sub.match(/重置时间[：:]\\s*([^\\n]+)/i);
          if (refreshMatch && refreshMatch[1]) {
            resetAt = refreshMatch[1].trim();
          }
          return { remainingPercent: Math.max(0, Math.min(100, pct)), resetAt: resetAt };
        }

        function sliceBetween(startRegex, stopRegex) {
          var m = text.match(startRegex);
          if (!m) return '';
          var sub = text.slice(m.index + m[0].length);
          if (stopRegex) {
            var sm = sub.match(stopRegex);
            if (sm) sub = sub.slice(0, sm.index);
          }
          return sub;
        }

        var pools = [];

        var geminiSec = sliceBetween(/Gemini\\s+Models/i, /Claude\\s+and\\s+GPT\\s+models|Partner\\s+models|Third-party|AI\\s+Credits/i);
        if (geminiSec) {
          var g5h = extractWindow(geminiSec, /Five\\s+Hour\\s+Limit\\s+Remaining|5-hour\\s+limit/i, /Weekly\\s+Limit|Claude|AI\\s+Credits/i);
          if (g5h) pools.push({ type: 'gemini_5h', remainingPercent: g5h.remainingPercent, resetAt: g5h.resetAt });

          var gwk = extractWindow(geminiSec, /Weekly\\s+Limit\\s+Remaining|Weekly\\s+limit/i, /Five\\s+Hour\\s+Limit|Claude|AI\\s+Credits/i);
          if (gwk) pools.push({ type: 'gemini_weekly', remainingPercent: gwk.remainingPercent, resetAt: gwk.resetAt });
        }

        var partnerSec = sliceBetween(/Claude\\s+and\\s+GPT\\s+models|Partner\\s+models|Third-party\\s+models/i, /AI\\s+Credits|Extra\\s+usage|Give\\s+Feedback/i);
        if (partnerSec) {
          var p5h = extractWindow(partnerSec, /Five\\s+Hour\\s+Limit\\s+Remaining|5-hour\\s+limit/i, /Weekly\\s+Limit|AI\\s+Credits|Give\\s+Feedback/i);
          if (p5h) pools.push({ type: 'partner_5h', remainingPercent: p5h.remainingPercent, resetAt: p5h.resetAt });

          var pwk = extractWindow(partnerSec, /Weekly\\s+Limit\\s+Remaining|Weekly\\s+limit/i, /Five\\s+Hour\\s+Limit|AI\\s+Credits|Give\\s+Feedback/i);
          if (pwk) pools.push({ type: 'partner_weekly', remainingPercent: pwk.remainingPercent, resetAt: pwk.resetAt });
        }

        if (pools.length === 0) return '';
        return JSON.stringify({ source: 'dom', planName: planName, pools: pools });
      } catch (e) {
        return '';
      }
    })();
    """
}
