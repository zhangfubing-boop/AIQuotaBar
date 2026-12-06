import AppKit
import WebKit
import Foundation

enum WorkBuddyRegion: String, CaseIterable, Identifiable {
    case cn = "国内版"
    case global = "海外版"

    var id: String { rawValue }

    var baseURL: URL {
        switch self {
        case .cn: return URL(string: "https://www.workbuddy.cn/")!
        case .global: return URL(string: "https://www.workbuddy.ai/")!
        }
    }

    var allowedDomains: [String] {
        switch self {
        case .cn: return ["workbuddy.cn", "codebuddy.cn"]
        case .global: return ["workbuddy.ai"]
        }
    }

    var cookieDomains: [String] {
        switch self {
        case .cn: return [".workbuddy.cn", "www.workbuddy.cn", ".codebuddy.cn", "www.codebuddy.cn"]
        case .global: return [".workbuddy.ai", "www.workbuddy.ai"]
        }
    }

    var savedURLKey: String {
        "workbuddyUsageURL_\(self == .cn ? "cn" : "global")"
    }
}

@MainActor
final class WorkBuddyWebSession: NSObject, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate {
    static let shared = WorkBuddyWebSession()

    private let safariUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private var activeRegion: WorkBuddyRegion = .cn
    private var loginWindow: NSWindow?
    private var loginWebView: WKWebView?
    private var loginPollTask: Task<Void, Never>?

    private var hiddenWebView: WKWebView?
    private var hiddenPollTask: Task<Void, Never>?
    private var pendingContinuation: CheckedContinuation<LiveQuotaResult, Never>?
    private var onLiveUpdate: ((LiveQuotaResult) -> Void)?

    private func targetURL(for region: WorkBuddyRegion) -> URL {
        if let saved = UserDefaults.standard.string(forKey: region.savedURLKey),
           let url = URL(string: saved),
           region.allowedDomains.contains(where: { saved.lowercased().contains($0) }) {
            return url
        }
        return region.baseURL
    }

    private func cookieFilePath(for region: WorkBuddyRegion) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let suffix = region == .cn ? "cn" : "global"
        return "\(home)/.config/aiquotabar/workbuddy_\(suffix)_cookie"
    }

    func setLiveUpdateHandler(_ handler: @escaping (LiveQuotaResult) -> Void) {
        self.onLiveUpdate = handler
    }

    // MARK: - Open Interactive Login Window

    func openLoginWindow(region: WorkBuddyRegion) {
        activeRegion = region

        if let existing = loginWindow {
            existing.title = "登录 WorkBuddy \(region.rawValue)（进入「个人中心 → 套餐与用量」后自动同步）"
            loginWebView?.load(URLRequest(url: targetURL(for: region)))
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
        win.title = "登录 WorkBuddy \(region.rawValue)（进入「个人中心 → 套餐与用量」后自动同步）"
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentView = webView

        self.loginWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        webView.load(URLRequest(url: targetURL(for: region)))
        startLoginWindowPolling()
    }

    private func startLoginWindowPolling() {
        loginPollTask?.cancel()
        loginPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, let webView = self.loginWebView else { break }
                let urlStr = (webView.url?.absoluteString ?? "").lowercased()
                if self.activeRegion.allowedDomains.contains(where: { urlStr.contains($0) }) {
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

    func promptPasteCookie(region: WorkBuddyRegion) {
        activeRegion = region
        let hostHint = region == .cn ? "workbuddy.cn / codebuddy.cn" : "workbuddy.ai"

        let alert = NSAlert()
        alert.messageText = "粘贴 WorkBuddy \(region.rawValue) Cookie"
        alert.informativeText = "在浏览器打开 \(hostHint) 个人中心 → 套餐与用量页 → 开发者工具(⌥⌘I) → Network → 复制请求的 Cookie 请求头粘贴到下方（仅保存在本机 0600 权限文件）。"
        alert.addButton(withTitle: "保存并同步")
        alert.addButton(withTitle: "取消")

        let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        input.placeholderString = "粘贴 Cookie 字符串..."
        alert.accessoryView = input

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        let raw = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        saveCookieHeader(raw, region: region)
        Task {
            await injectCookieHeaderIntoStore(raw, region: region)
            let result = await fetchSilently(region: region)
            onLiveUpdate?(result)
        }
    }

    private func saveCookieHeader(_ raw: String, region: WorkBuddyRegion) {
        let path = cookieFilePath(for: region)
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: Data(raw.utf8), attributes: [.posixPermissions: 0o600])
    }

    private func loadSavedCookieHeader(region: WorkBuddyRegion) -> String? {
        let path = cookieFilePath(for: region)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty else {
            return nil
        }
        return str
    }

    private func injectCookieHeaderIntoStore(_ header: String, region: WorkBuddyRegion) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cleaned = header.replacingOccurrences(of: "Cookie:", with: "", options: [.caseInsensitive, .anchored])
        let pairs = cleaned.split(separator: ";")
        for pair in pairs {
            let trimmed = pair.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }

            for domain in region.cookieDomains {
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

    private func hasWorkBuddyCookies(region: WorkBuddyRegion) async -> Bool {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return cookies.contains { cookie in
            let d = cookie.domain.lowercased()
            return region.allowedDomains.contains(where: { d.contains($0) })
        }
    }

    // MARK: - Silent Background Fetch

    func fetchSilently(region: WorkBuddyRegion) async -> LiveQuotaResult {
        activeRegion = region

        if let saved = loadSavedCookieHeader(region: region) {
            await injectCookieHeaderIntoStore(saved, region: region)
        }

        let hasSession = await hasWorkBuddyCookies(region: region)
        if !hasSession {
            let host = region == .cn ? "workbuddy.cn" : "workbuddy.ai"
            return LiveQuotaResult(
                planName: "WorkBuddy \(region.rawValue)",
                statusText: "未登录",
                isLive: false,
                windows: [],
                errorMessage: "点下方「登录 WorkBuddy」打开 \(host) 个人中心 → 套餐与用量页即可同步积分"
            )
        }

        if let old = pendingContinuation {
            pendingContinuation = nil
            old.resume(returning: LiveQuotaResult(
                planName: "WorkBuddy \(region.rawValue)",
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
            webView.load(URLRequest(url: targetURL(for: region)))

            hiddenPollTask?.cancel()
            hiddenPollTask = Task { @MainActor [weak self] in
                for _ in 0..<15 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, self.pendingContinuation != nil, let wv = self.hiddenWebView else { return }
                    let urlStr = (wv.url?.absoluteString ?? "").lowercased()
                    if region.allowedDomains.contains(where: { urlStr.contains($0) }) {
                        await self.scrapeDOM(from: wv, isLoginWindow: false)
                    }
                }
                guard let self, self.pendingContinuation != nil else { return }
                self.finishPending(with: LiveQuotaResult(
                    planName: "WorkBuddy \(region.rawValue)",
                    statusText: "待进入用量页",
                    isLive: false,
                    windows: [],
                    errorMessage: "点「登录 WorkBuddy」进入「个人中心 → 套餐与用量」页，同步后会自动记住页面地址"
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

    // MARK: - WKWebView Setup & Scraper

    private func makeConfiguredWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()

        let controller = WKUserContentController()
        controller.add(self, name: "workbuddyUsage")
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
        handlePayload(payload, fromLoginWindow: isLoginWindow, currentURL: webView.url)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "workbuddyUsage",
              let payload = message.body as? [String: Any] else { return }
        let fromLogin = (message.webView === loginWebView)
        handlePayload(payload, fromLoginWindow: fromLogin, currentURL: message.webView?.url)
    }

    private func handlePayload(_ payload: [String: Any], fromLoginWindow: Bool, currentURL: URL?) {
        guard let result = parsePayload(payload), !result.windows.isEmpty else { return }

        if let urlStr = currentURL?.absoluteString,
           activeRegion.allowedDomains.contains(where: { urlStr.lowercased().contains($0) }) {
            UserDefaults.standard.set(urlStr, forKey: activeRegion.savedURLKey)
        }

        if fromLoginWindow {
            loginWindow?.title = "✅ 已同步 WorkBuddy 积分（可关闭此窗口）"
        }
        if pendingContinuation != nil {
            finishPending(with: result)
        }
        onLiveUpdate?(result)
    }

    private func parsePayload(_ payload: [String: Any]) -> LiveQuotaResult? {
        let planName = (payload["planName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "WorkBuddy \(activeRegion.rawValue)"
        let remainingCredits = numberValue(payload["remaining"])
        let totalCredits = numberValue(payload["total"])
        let explicitPct = numberValue(payload["remainingPercent"])

        let pct: Int
        let subtitle: String
        if let rem = remainingCredits, let tot = totalCredits, tot > 0 {
            pct = max(0, min(100, Int((rem / tot * 100.0).rounded())))
            subtitle = "剩 \(formatCredits(rem)) / \(formatCredits(tot)) 积分"
        } else if let rem = remainingCredits {
            pct = explicitPct.map { max(0, min(100, Int($0.rounded()))) } ?? 100
            subtitle = "剩 \(formatCredits(rem)) 积分"
        } else if let p = explicitPct {
            pct = max(0, min(100, Int(p.rounded())))
            subtitle = "积分余额"
        } else {
            return nil
        }

        let window = QuotaWindow(
            title: "剩余积分",
            remainingPercent: pct,
            resetText: subtitle,
            paceMarkerPercent: 50,
            compactValueText: remainingCredits.map { formatShortCredits($0) }
        )

        return LiveQuotaResult(
            planName: planName,
            statusText: "实时已连接",
            isLive: true,
            windows: [window],
            errorMessage: nil
        )
    }

    private func numberValue(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String {
            return Double(s.replacingOccurrences(of: ",", with: ""))
        }
        return nil
    }

    private func formatCredits(_ v: Double) -> String {
        if abs(v - v.rounded()) < 0.01 {
            return String(format: "%.0f", v)
        }
        return String(format: "%.1f", v)
    }

    private func formatShortCredits(_ v: Double) -> String {
        if v >= 10_000 {
            return String(format: "%.1fw", v / 10_000.0)
        } else if v >= 1_000 {
            return String(format: "%.1fk", v / 1_000.0)
        }
        return String(format: "%.0f", v)
    }

    // MARK: - Passive Fetch/XHR Hook + CN/Global DOM Credit Extractor

    private static let hookJS = """
    (function() {
      if (window.__wbQuotaHooked) return;
      window.__wbQuotaHooked = true;

      function scanObject(obj, depth) {
        if (!obj || typeof obj !== 'object' || depth > 5) return null;
        var keys = Object.keys(obj);
        var rem = null, tot = null, used = null;
        for (var i = 0; i < keys.length; i++) {
          var k = keys[i];
          var lk = k.toLowerCase();
          var v = obj[k];
          if (typeof v === 'number' && isFinite(v)) {
            if (lk.includes('remain') && (lk.includes('credit') || lk.includes('point') || lk.includes('quota') || lk === 'remaining')) rem = v;
            else if (lk === 'balance' || lk === 'available' || lk === 'availablecredits' || lk === 'available_credits' || lk === 'creditbalance' || lk === 'credit_balance' || lk === 'leftcredits' || lk === 'left_credits') rem = v;
            else if (lk.includes('total') && (lk.includes('credit') || lk.includes('point') || lk.includes('quota'))) tot = v;
            else if (lk.includes('used') && (lk.includes('credit') || lk.includes('point') || lk.includes('quota'))) used = v;
          }
        }
        if (rem !== null || (tot !== null && used !== null)) {
          if (rem === null && tot !== null && used !== null) rem = Math.max(0, tot - used);
          return { remaining: rem, total: tot };
        }
        for (var j = 0; j < keys.length; j++) {
          var child = obj[keys[j]];
          if (child && typeof child === 'object') {
            var found = scanObject(child, depth + 1);
            if (found) return found;
          }
        }
        return null;
      }

      function tryExtract(text) {
        if (!text || typeof text !== 'string' || text.length > 300000) return;
        if (!/credit|quota|balance|积分/i.test(text)) return;
        try {
          var obj = JSON.parse(text);
          var found = scanObject(obj, 0);
          if (found && found.remaining !== null && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.workbuddyUsage) {
            window.webkit.messageHandlers.workbuddyUsage.postMessage({
              source: 'api',
              planName: 'WorkBuddy',
              remaining: found.remaining,
              total: found.total
            });
          }
        } catch (e) {}
      }

      var origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function() {
          return origFetch.apply(this, arguments).then(function(resp) {
            try { resp.clone().text().then(tryExtract).catch(function(){}); } catch (e) {}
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
        if (!text) return '';
        if (!/积分|Credits|用量|额度/i.test(text)) return '';

        var planName = 'WorkBuddy';
        if (/Buddy\\s*One\\s*VIP/i.test(text)) planName = 'Buddy One VIP';
        else if (/旗舰版/i.test(text)) planName = 'WorkBuddy 旗舰版';
        else if (/高级版/i.test(text)) planName = 'WorkBuddy 高级版';
        else if (/标准版/i.test(text)) planName = 'WorkBuddy 标准版';
        else if (/Team\\s*版|Team\\s*Plan/i.test(text)) planName = 'WorkBuddy Team';
        else if (/Pro\\s*版|Pro\\s*Plan/i.test(text)) planName = 'WorkBuddy Pro';

        var remaining = null;
        var total = null;

        // Pattern 1: "剩余积分 680 / 1000" or "可用积分：680/1,000"
        var fracMatch = text.match(/(?:剩余积分|可用积分|当前积分|积分余额|可用额度|Remaining\\s*Credits|Credits)\\s*[：:\\n]?\\s*([\\d,]+(?:\\.\\d+)?)\\s*\\/\\s*([\\d,]+(?:\\.\\d+)?)/i);
        if (fracMatch) {
          remaining = parseFloat(fracMatch[1].replace(/,/g, ''));
          total = parseFloat(fracMatch[2].replace(/,/g, ''));
        }

        // Pattern 2: "剩余积分 680" / "可用积分 680"
        if (remaining === null) {
          var singleMatch = text.match(/(?:剩余积分|可用积分|当前积分|积分余额|可用额度|Remaining\\s*Credits)\\s*[：:\\n]?\\s*([\\d,]+(?:\\.\\d+)?)/i);
          if (singleMatch) {
            remaining = parseFloat(singleMatch[1].replace(/,/g, ''));
          }
        }

        // Pattern 3: "总积分 1000" / "基础积分 20000"
        if (total === null) {
          var totMatch = text.match(/(?:总积分|本月积分|月度积分|总配额|基础积分|Total\\s*Credits)\\s*[：:\\n]?\\s*([\\d,]+(?:\\.\\d+)?)/i);
          if (totMatch) {
            total = parseFloat(totMatch[1].replace(/,/g, ''));
          }
        }

        if (remaining === null || isNaN(remaining)) return '';
        return JSON.stringify({
          source: 'dom',
          planName: planName,
          remaining: remaining,
          total: total
        });
      } catch (e) {
        return '';
      }
    })();
    """
}
