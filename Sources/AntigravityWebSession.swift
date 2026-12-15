import AppKit
import WebKit
import Foundation

@MainActor
final class AntigravityWebSession: NSObject, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate {
    static let shared = AntigravityWebSession()

    private let portalURL = URL(string: "https://antigravity.google.com")!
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

        let webView = makeConfiguredWebView()
        webView.navigationDelegate = self
        self.loginWebView = webView

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 720),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "登录 Antigravity（打开设置/用量页后自动同步）"
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentView = webView

        self.loginWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        webView.load(URLRequest(url: portalURL))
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
            loginWebView?.stopLoading()
            loginWebView = nil
            loginWindow = nil
        }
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
            return LiveQuotaResult(
                planName: "Antigravity / agy",
                statusText: "未登录",
                isLive: false,
                windows: [],
                errorMessage: "点下方「登录 Antigravity」或「粘贴 Cookie」即可同步桌面端与 agy 共享额度"
            )
        }

        if let old = pendingContinuation {
            pendingContinuation = nil
            old.resume(returning: LiveQuotaResult(
                planName: "Antigravity / agy",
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
            webView.load(URLRequest(url: portalURL))

            hiddenPollTask?.cancel()
            hiddenPollTask = Task { @MainActor [weak self] in
                for _ in 0..<18 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, self.pendingContinuation != nil, let wv = self.hiddenWebView else { return }
                    let urlStr = wv.url?.absoluteString.lowercased() ?? ""
                    if urlStr.contains("accounts.google.com") {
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
                        await self.scrapeDOM(from: wv, isLoginWindow: false)
                    }
                }
                guard let self, self.pendingContinuation != nil else { return }
                self.finishPending(with: LiveQuotaResult(
                    planName: "Antigravity / agy",
                    statusText: "待打开用量页",
                    isLive: false,
                    windows: [],
                    errorMessage: "后台暂未捕获到额度接口；请点「登录 Antigravity」并在窗口内打开 Settings → Models / Usage 即可自动同步"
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
        controller.add(self, name: "antigravityUsage")

        let script = WKUserScript(source: Self.hookJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        controller.addUserScript(script)
        config.userContentController = controller

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 980, height: 720), configuration: config)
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
        guard message.name == "antigravityUsage",
              let payload = message.body as? [String: Any] else { return }
        let fromLogin = (message.webView === loginWebView)
        handleInterceptedPayload(payload, fromLoginWindow: fromLogin)
    }

    private func handleInterceptedPayload(_ payload: [String: Any], fromLoginWindow: Bool) {
        guard let result = parseWebPayload(payload), !result.windows.isEmpty else { return }
        if fromLoginWindow {
            loginWindow?.title = "✅ 已同步 Antigravity 额度（可关闭此窗口）"
        }
        if pendingContinuation != nil {
            finishPending(with: result)
        }
        onLiveUpdate?(result)
    }

    private func parseWebPayload(_ payload: [String: Any]) -> LiveQuotaResult? {
        let planName = (payload["planName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Antigravity / agy"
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
                if lower.contains("claude") || lower.contains("partner") || lower.contains("third") || lower.contains("第三方") {
                    title = "第三方模型池"
                    defaultWindowSec = 18000
                } else if lower.contains("week") || lower.contains("每周") {
                    title = "每周限额"
                    defaultWindowSec = 604800
                } else if lower.contains("5h") || lower.contains("five") || lower.contains("gemini") || lower.contains("当前") {
                    title = "Gemini 模型池 (5h)"
                    defaultWindowSec = 18000
                } else {
                    title = rawType.isEmpty ? "当前额度" : rawType
                    defaultWindowSec = 18000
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
        if (!/(remainingFraction|percentageUsed|usedFraction|remainingPercent|windowRefreshesAt|resetTime|retrieveUserQuota|getUsageInfo|quota)/i.test(text)) return;
        try {
          var cleaned = text.replace(/^\\)\\]\\}'\\s*/, '');
          var obj = JSON.parse(cleaned);
          var pools = [];
          scanObject(obj, 0, pools);
          if (pools.length > 0 && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.antigravityUsage) {
            window.webkit.messageHandlers.antigravityUsage.postMessage({
              source: 'network',
              planName: 'Antigravity / agy',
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
        if (/Google AI Ultra|ULTRA/i.test(text)) planName = 'Antigravity Ultra';
        else if (/Google AI Pro|\\bPRO\\b/i.test(text)) planName = 'Antigravity Pro';
        else if (/Google AI Plus|\\bPLUS\\b/i.test(text)) planName = 'Antigravity Plus';

        function parseChunk(sub) {
          var remMatch = sub.match(/(?:剩余|remaining|left)\\s*(\\d{1,3})\\s*%|(\\d{1,3})\\s*%\\s*(?:remaining|left|剩余)/i);
          var usedMatch = sub.match(/(?:已使用|used)\\s*(\\d{1,3})\\s*%|(\\d{1,3})\\s*%\\s*(?:used|已使用)/i);
          var remPct = null;
          if (remMatch) {
            remPct = parseInt(remMatch[1] || remMatch[2], 10);
          } else if (usedMatch) {
            remPct = 100 - parseInt(usedMatch[1] || usedMatch[2], 10);
          }
          if (remPct === null || isNaN(remPct)) return null;
          var resetMatch = sub.match(/(?:重置时间[：:]\\s*|Resets\\s+(?:in\\s+|at\\s+)?|Refreshes\\s+(?:in\\s+|at\\s+)?)([^\\n]+)/i);
          var resetAt = resetMatch ? resetMatch[1].trim() : '';
          return { remainingPercent: Math.max(0, Math.min(100, remPct)), resetAt: resetAt };
        }

        function extractSection(startRegex, stopRegex) {
          var startMatch = text.match(startRegex);
          if (!startMatch) return null;
          var sub = text.slice(startMatch.index);
          if (stopRegex) {
            var stopMatch = sub.slice(startMatch[0].length).match(stopRegex);
            if (stopMatch) sub = sub.slice(0, startMatch[0].length + stopMatch.index);
          }
          return parseChunk(sub.slice(0, 320));
        }

        var pools = [];
        var geminiPool = extractSection(/Gemini\\s*(?:models|4|Pro|Flash|模型)|5-hour|当前用量|Current usage/i, /Weekly|每周|Claude|Partner|Third-party|第三方|AI Credits|额外用量/i);
        if (geminiPool) {
          pools.push({ type: 'gemini_5h', remainingPercent: geminiPool.remainingPercent, resetAt: geminiPool.resetAt });
        }

        var weeklyPool = extractSection(/Weekly\\s*(?:limit|quota|usage)|每周限额|每周用量/i, /Claude|Partner|Third-party|第三方|AI Credits|额外用量|Upgrade/i);
        if (weeklyPool) {
          pools.push({ type: 'weekly', remainingPercent: weeklyPool.remainingPercent, resetAt: weeklyPool.resetAt });
        }

        var partnerPool = extractSection(/Claude|Partner\\s*models|Third-party|第三方模型/i, /AI Credits|额外用量|Upgrade|Settings/i);
        if (partnerPool) {
          pools.push({ type: 'partner', remainingPercent: partnerPool.remainingPercent, resetAt: partnerPool.resetAt });
        }

        if (pools.length === 0) return '';
        return JSON.stringify({ source: 'dom', planName: planName, pools: pools });
      } catch (e) {
        return '';
      }
    })();
    """
}
