import AppKit
import WebKit
import Foundation

@MainActor
final class GeminiWebSession: NSObject, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate {
    static let shared = GeminiWebSession()

    private let usageURL = URL(string: "https://gemini.google.com/usage")!
    private let safariUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private var loginWindow: NSWindow?
    private var loginWebView: WKWebView?
    private var loginPollTask: Task<Void, Never>?

    private var hiddenWebView: WKWebView?
    private var hiddenPollTask: Task<Void, Never>?
    private var pendingContinuation: CheckedContinuation<LiveQuotaResult, Never>?
    private var onLiveUpdate: ((LiveQuotaResult) -> Void)?

    private var cookieFilePath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.config/aiquotabar/gemini_cookie"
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

        let webView = makeConfiguredWebView()
        webView.navigationDelegate = self
        self.loginWebView = webView

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 700),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "登录 Gemini 网页版（看到用量后自动同步）"
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentView = webView

        self.loginWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        webView.load(URLRequest(url: usageURL))
        startLoginWindowPolling()
    }

    private func startLoginWindowPolling() {
        loginPollTask?.cancel()
        loginPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, let webView = self.loginWebView else { break }
                let urlStr = webView.url?.absoluteString.lowercased() ?? ""
                if urlStr.contains("gemini.google.com") {
                    await self.scrapeDOM(from: webView, isLoginWindow: true)
                }
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === loginWindow {
            loginPollTask?.cancel()
            loginPollTask = nil
            loginWebView?.stopLoading()
            loginWebView = nil
            loginWindow = nil
        }
    }

    // MARK: - Paste Cookie Dialog

    func promptPasteCookie() {
        let alert = NSAlert()
        alert.messageText = "粘贴 Gemini 网页版 Cookie"
        alert.informativeText = "在 Chrome/Safari 打开 gemini.google.com/usage → 开发者工具(⌥⌘I) → Network → 复制任意请求的 Cookie 请求头粘贴到下方（仅保存在本机 0600 权限文件）。"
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

            for domain in [".google.com", "gemini.google.com"] {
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
            return LiveQuotaResult(
                planName: "Gemini 网页版",
                statusText: "未登录",
                isLive: false,
                windows: [],
                errorMessage: "点下方「登录网页版」或「粘贴 Cookie」即可同步 5 小时与每周额度"
            )
        }

        if let old = pendingContinuation {
            pendingContinuation = nil
            old.resume(returning: LiveQuotaResult(
                planName: "Gemini 网页版",
                statusText: "已取消",
                isLive: false,
                windows: [],
                errorMessage: "已发起新的刷新请求"
            ))
        }

        return await withCheckedContinuation { continuation in
            self.pendingContinuation = continuation

            let webView = makeConfiguredWebView()
            webView.navigationDelegate = self
            self.hiddenWebView = webView
            webView.load(URLRequest(url: usageURL))

            hiddenPollTask?.cancel()
            hiddenPollTask = Task { @MainActor [weak self] in
                for _ in 0..<15 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, self.pendingContinuation != nil, let wv = self.hiddenWebView else { return }
                    let urlStr = wv.url?.absoluteString.lowercased() ?? ""
                    if urlStr.contains("accounts.google.com") {
                        self.finishPending(with: LiveQuotaResult(
                            planName: "Gemini 网页版",
                            statusText: "登录已失效",
                            isLive: false,
                            windows: [],
                            errorMessage: "网页会话已过期，请点击「登录网页版」重新登录"
                        ))
                        return
                    }
                    if urlStr.contains("gemini.google.com") {
                        await self.scrapeDOM(from: wv, isLoginWindow: false)
                    }
                }
                guard let self, self.pendingContinuation != nil else { return }
                self.finishPending(with: LiveQuotaResult(
                    planName: "Gemini 网页版",
                    statusText: "同步超时",
                    isLive: false,
                    windows: [],
                    errorMessage: "未能从 gemini.google.com/usage 解析到用量，请点「登录网页版」确认页面正常显示"
                ))
            }
        }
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
        controller.add(self, name: "geminiUsage")

        let script = WKUserScript(source: Self.hookJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        controller.addUserScript(script)
        config.userContentController = controller

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 920, height: 700), configuration: config)
        webView.customUserAgent = safariUA
        return webView
    }

    private func scrapeDOM(from webView: WKWebView, isLoginWindow: Bool) async {
        guard let raw = try? await webView.evaluateJavaScript(Self.domExtractJS) as? String,
              let data = raw.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        handleInterceptedPayload(payload, fromLoginWindow: isLoginWindow)
    }

    // MARK: - Receive Intercepted Quota Payload

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "geminiUsage",
              let payload = message.body as? [String: Any] else { return }
        let fromLogin = (message.webView === loginWebView)
        handleInterceptedPayload(payload, fromLoginWindow: fromLogin)
    }

    private func handleInterceptedPayload(_ payload: [String: Any], fromLoginWindow: Bool) {
        guard let result = parseWebPayload(payload), !result.windows.isEmpty else { return }
        if fromLoginWindow {
            loginWindow?.title = "✅ 已同步 Gemini 额度（可关闭此窗口）"
        }
        if pendingContinuation != nil {
            finishPending(with: result)
        }
        onLiveUpdate?(result)
    }

    private func parseWebPayload(_ payload: [String: Any]) -> LiveQuotaResult? {
        let planName = (payload["planName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Gemini 网页版"
        var windows: [QuotaWindow] = []

        if let pools = payload["pools"] as? [[String: Any]] {
            for pool in pools {
                let type = (pool["type"] as? String) ?? ""
                let usedFrac: Double?
                if let d = pool["usedFraction"] as? Double {
                    usedFrac = d
                } else if let i = pool["usedFraction"] as? Int {
                    usedFrac = Double(i)
                } else {
                    usedFrac = nil
                }
                guard let frac = usedFrac else { continue }
                let normalizedUsed = frac > 1.0 ? (frac / 100.0) : frac
                let remaining = max(0, min(100, Int(((1.0 - normalizedUsed) * 100.0).rounded())))

                let title: String
                let defaultWindowSec: Double
                if type.contains("FIVE_HOURLY") || type.contains("5h") {
                    title = "当前用量 (5h)"
                    defaultWindowSec = 18000
                } else if type.contains("WEEKLY") || type.contains("week") {
                    title = "每周限额"
                    defaultWindowSec = 604800
                } else {
                    title = type.isEmpty ? "当前用量" : type
                    defaultWindowSec = 18000
                }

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
        guard let raw, !raw.isEmpty else { return ("网页已同步", 50) }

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

        // Clean human-readable reset text scraped from page (e.g. "3:15" or "12月8日12:15")
        let clean = raw
            .replacingOccurrences(of: "重置时间：", with: "")
            .replacingOccurrences(of: "重置时间:", with: "")
            .replacingOccurrences(of: "Resets at ", with: "")
            .replacingOccurrences(of: "Resets ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return (clean.isEmpty ? "网页已同步" : "\(clean) 重置", 50)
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

    private static let hookJS = """
    (function() {
      if (window.__aiQuotaBarHooked) return;
      window.__aiQuotaBarHooked = true;

      function tryExtract(text) {
        if (!text || typeof text !== 'string') return;
        if (!text.includes('getUsageInfo') && !text.includes('GXU_FIVE_HOURLY') && !text.includes('GXU_WEEKLY')) return;
        try {
          var cleaned = text.replace(/^\\)\\]\\}'\\s*/, '');
          var obj = JSON.parse(cleaned);
          var info = obj && obj.data && obj.data.viewer && obj.data.viewer.rpcs && obj.data.viewer.rpcs.getUsageInfo;
          if (!info || !Array.isArray(info.pools)) return;
          var pools = [];
          for (var i = 0; i < info.pools.length; i++) {
            var p = info.pools[i];
            var poolType = p.poolType || p.type || p.id || (p.gxu && p.gxu.poolType) || '';
            var used = (typeof p.percentageUsed === 'number') ? p.percentageUsed : (p.gxu && typeof p.gxu.percentageUsed === 'number' ? p.gxu.percentageUsed : null);
            var resetAt = (p.gxu && p.gxu.windowRefreshesAt) || p.windowRefreshesAt || p.resetTime || '';
            if (used !== null) {
              pools.push({ type: String(poolType), usedFraction: used, resetAt: String(resetAt) });
            }
          }
          if (pools.length > 0 && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.geminiUsage) {
            window.webkit.messageHandlers.geminiUsage.postMessage({
              source: 'graphql',
              planName: 'Gemini 网页版',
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

      var origOpen = XMLHttpRequest.prototype.open;
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(method, url) {
        return origOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function() {
        this.addEventListener('load', function() {
          try { tryExtract(this.responseText); } catch (e) {}
        });
        return origSend.apply(this, arguments);
      };
    })();
    """

    // Tailored for both Chinese ("当前用量 / 每周限额 / 已使用 2% / 重置时间：3:15") and English ("Current usage / Weekly limit / 2% used / Resets ...")
    private static let domExtractJS = """
    (function() {
      try {
        var text = document.body ? document.body.innerText : '';
        if (!text) return '';

        var planName = 'Gemini 网页版';
        if (/用量限额\\s+ULTRA|Usage limits\\s+ULTRA/i.test(text)) planName = 'Gemini Ultra';
        else if (/用量限额\\s+PRO|Usage limits\\s+PRO/i.test(text)) planName = 'Gemini Pro';
        else if (/用量限额\\s+PLUS|Usage limits\\s+PLUS/i.test(text)) planName = 'Gemini Plus';

        function extractSection(startRegex, stopRegex) {
          var startMatch = text.match(startRegex);
          if (!startMatch) return null;
          var sub = text.slice(startMatch.index);
          if (stopRegex) {
            var stopMatch = sub.slice(startMatch[0].length).match(stopRegex);
            if (stopMatch) {
              sub = sub.slice(0, startMatch[0].length + stopMatch.index);
            }
          }
          var pctMatch = sub.match(/(?:已使用|used)\\s*(\\d{1,3})\\s*%|(\\d{1,3})\\s*%\\s*(?:used|已使用)/i);
          var remMatch = sub.match(/(?:剩余|remaining|left)\\s*(\\d{1,3})\\s*%|(\\d{1,3})\\s*%\\s*(?:remaining|left|剩余)/i);
          var anyPct = sub.match(/(\\d{1,3})\\s*%/);

          var usedFrac = null;
          if (pctMatch) {
            var v = parseInt(pctMatch[1] || pctMatch[2], 10);
            usedFrac = v / 100.0;
          } else if (remMatch) {
            var r = parseInt(remMatch[1] || remMatch[2], 10);
            usedFrac = (100 - r) / 100.0;
          } else if (anyPct) {
            usedFrac = parseInt(anyPct[1], 10) / 100.0;
          }
          if (usedFrac === null || isNaN(usedFrac)) return null;

          var resetMatch = sub.match(/(?:重置时间[：:]\\s*|Resets\\s+(?:at\\s+)?)([^\\n]+)/i);
          var resetAt = resetMatch ? resetMatch[1].trim() : '';
          return { usedFraction: usedFrac, resetAt: resetAt };
        }

        var pools = [];
        var current = extractSection(/当前用量|Current usage|5-hour/i, /每周限额|Weekly limit|使用\\s*AI|额外用量/i);
        if (current) {
          pools.push({ type: 'GXU_FIVE_HOURLY', usedFraction: current.usedFraction, resetAt: current.resetAt });
        }
        var weekly = extractSection(/每周限额|Weekly limit/i, /使用\\s*AI|Upgrade|额外用量|Extra usage/i);
        if (weekly) {
          pools.push({ type: 'GXU_WEEKLY', usedFraction: weekly.usedFraction, resetAt: weekly.resetAt });
        }

        if (pools.length === 0) return '';
        return JSON.stringify({ source: 'dom', planName: planName, pools: pools });
      } catch (e) {
        return '';
      }
    })();
    """
}
