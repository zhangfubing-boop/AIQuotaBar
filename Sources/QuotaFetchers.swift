import Foundation

struct LiveQuotaResult: Sendable {
    let planName: String
    let statusText: String
    let isLive: Bool
    let windows: [QuotaWindow]
    let errorMessage: String?
}

enum QuotaFetchers {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    // MARK: - Gemini (Local CLI OAuth -> Cloud Code Assist retrieveUserQuota)

    static func fetchGemini() async -> LiveQuotaResult {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let credPath = "\(home)/.gemini/oauth_creds.json"

        guard FileManager.default.fileExists(atPath: credPath) else {
            return LiveQuotaResult(
                planName: "Gemini CLI",
                statusText: "未登录",
                isLive: false,
                windows: [],
                errorMessage: "未找到 ~/.gemini/oauth_creds.json，请在终端运行 gemini 完成登录"
            )
        }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: credPath)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String,
              !accessToken.isEmpty else {
            return LiveQuotaResult(
                planName: "Gemini CLI",
                statusText: "凭证无效",
                isLive: false,
                windows: [],
                errorMessage: "无法解析 ~/.gemini/oauth_creds.json 中的 access_token"
            )
        }

        if let expiryMs = json["expiry_date"] as? Double {
            let expiryDate = Date(timeIntervalSince1970: expiryMs / 1000.0)
            if expiryDate < Date() {
                return LiveQuotaResult(
                    planName: "Gemini CLI",
                    statusText: "Token 已过期",
                    isLive: false,
                    windows: [],
                    errorMessage: "本地 OAuth Token 已过期，请在终端运行一次 gemini 自动续期"
                )
            }
        }

        // Step 1: Discover project ID and tier via loadCodeAssist
        var projectId: String?
        var planLabel = "Gemini CLI"
        if let loadURL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist") {
            var req = URLRequest(url: loadURL)
            req.httpMethod = "POST"
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data("{\"metadata\":{\"ideType\":\"IDE_UNSPECIFIED\",\"platform\":\"PLATFORM_UNSPECIFIED\",\"pluginType\":\"GEMINI\"}}".utf8)

            if let (respData, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any] {
                if let proj = obj["cloudaicompanionProject"] as? String, !proj.isEmpty {
                    projectId = proj
                }
                if let paidTier = obj["paidTier"] as? [String: Any],
                   let name = paidTier["name"] as? String, !name.isEmpty {
                    planLabel = name
                } else if let currentTier = obj["currentTier"] as? [String: Any],
                          let name = currentTier["name"] as? String, !name.isEmpty {
                    planLabel = name
                } else if let currentTierStr = obj["currentTier"] as? String, !currentTierStr.isEmpty {
                    planLabel = currentTierStr
                }
            }
        }

        // Step 2: Retrieve quota buckets
        guard let quotaURL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota") else {
            return LiveQuotaResult(planName: planLabel, statusText: "URL 错误", isLive: false, windows: [], errorMessage: "内部地址构造失败")
        }

        var quotaReq = URLRequest(url: quotaURL)
        quotaReq.httpMethod = "POST"
        quotaReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        quotaReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let projectId {
            quotaReq.httpBody = try? JSONSerialization.data(withJSONObject: ["project": projectId])
        } else {
            quotaReq.httpBody = Data("{}".utf8)
        }

        do {
            let (respData, resp) = try await session.data(for: quotaReq)
            guard let http = resp as? HTTPURLResponse else {
                return LiveQuotaResult(planName: planLabel, statusText: "网络异常", isLive: false, windows: [], errorMessage: "未收到有效 HTTP 响应")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return LiveQuotaResult(
                    planName: planLabel,
                    statusText: "鉴权过期 (\(http.statusCode))",
                    isLive: false,
                    windows: [],
                    errorMessage: "OAuth 凭证失效，请在终端运行一次 gemini 刷新登录"
                )
            }
            guard (200...299).contains(http.statusCode) else {
                return LiveQuotaResult(
                    planName: planLabel,
                    statusText: "HTTP \(http.statusCode)",
                    isLive: false,
                    windows: [],
                    errorMessage: "Gemini 额度接口返回 HTTP \(http.statusCode)"
                )
            }

            guard let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
                  let buckets = obj["buckets"] as? [[String: Any]] else {
                return LiveQuotaResult(
                    planName: planLabel,
                    statusText: "解析失败",
                    isLive: false,
                    windows: [],
                    errorMessage: "接口返回中未包含 buckets 字段"
                )
            }

            var proMin: (frac: Double, reset: String?)?
            var flashMin: (frac: Double, reset: String?)?
            var liteMin: (frac: Double, reset: String?)?

            for bucket in buckets {
                guard let modelId = (bucket["modelId"] as? String)?.lowercased(),
                      let frac = bucket["remainingFraction"] as? Double else { continue }
                let reset = bucket["resetTime"] as? String

                if modelId.contains("lite") {
                    if liteMin == nil || frac < liteMin!.frac { liteMin = (frac, reset) }
                } else if modelId.contains("flash") {
                    if flashMin == nil || frac < flashMin!.frac { flashMin = (frac, reset) }
                } else if modelId.contains("pro") {
                    if proMin == nil || frac < proMin!.frac { proMin = (frac, reset) }
                }
            }

            var windows: [QuotaWindow] = []
            if let pro = proMin {
                windows.append(makeGeminiWindow(title: "Gemini Pro", fraction: pro.frac, resetISO: pro.reset))
            }
            if let flash = flashMin {
                windows.append(makeGeminiWindow(title: "Gemini Flash", fraction: flash.frac, resetISO: flash.reset))
            }
            if let lite = liteMin, windows.count < 2 {
                windows.append(makeGeminiWindow(title: "Flash Lite", fraction: lite.frac, resetISO: lite.reset))
            }

            if windows.isEmpty {
                return LiveQuotaResult(
                    planName: planLabel,
                    statusText: "无额度窗口",
                    isLive: false,
                    windows: [],
                    errorMessage: "账号当前未返回可用模型配额窗口"
                )
            }

            return LiveQuotaResult(
                planName: planLabel,
                statusText: "实时已连接",
                isLive: true,
                windows: windows,
                errorMessage: nil
            )
        } catch {
            return LiveQuotaResult(
                planName: planLabel,
                statusText: "连接超时",
                isLive: false,
                windows: [],
                errorMessage: "请求失败：\(error.localizedDescription)"
            )
        }
    }

    private static func makeGeminiWindow(title: String, fraction: Double, resetISO: String?) -> QuotaWindow {
        let pct = max(0, min(100, Int((fraction * 100.0).rounded())))
        let (resetText, pacePct) = parseISOReset(resetISO, defaultWindowSeconds: 86400)
        return QuotaWindow(title: title, remainingPercent: pct, resetText: resetText, paceMarkerPercent: pacePct)
    }

    // MARK: - ChatGPT Codex (Local ~/.codex/auth.json -> chatgpt.com/backend-api/wham/usage)

    static func fetchCodex() async -> LiveQuotaResult {
        let envCodexHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let codexDir = (envCodexHome?.isEmpty == false) ? envCodexHome! : "\(home)/.codex"
        let authPath = "\(codexDir)/auth.json"

        guard FileManager.default.fileExists(atPath: authPath) else {
            return LiveQuotaResult(
                planName: "Codex CLI",
                statusText: "未登录",
                isLive: false,
                windows: [],
                errorMessage: "未找到 ~/.codex/auth.json，请在终端运行 codex login"
            )
        }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: authPath)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return LiveQuotaResult(
                planName: "Codex CLI",
                statusText: "读取失败",
                isLive: false,
                windows: [],
                errorMessage: "无法读取 ~/.codex/auth.json"
            )
        }

        let tokensObj = json["tokens"] as? [String: Any]
        var accessToken = (tokensObj?["access_token"] as? String) ?? (json["access_token"] as? String) ?? ""
        let refreshToken = (tokensObj?["refresh_token"] as? String) ?? (json["refresh_token"] as? String)
        let idToken = (tokensObj?["id_token"] as? String) ?? (json["id_token"] as? String)
        let accountId = (tokensObj?["account_id"] as? String) ?? extractAccountIdFromJWT(idToken)

        guard !accessToken.isEmpty else {
            return LiveQuotaResult(
                planName: "Codex CLI",
                statusText: "凭证无效",
                isLive: false,
                windows: [],
                errorMessage: "auth.json 中缺少 access_token，请重新运行 codex login"
            )
        }

        let firstAttempt = await requestCodexUsage(accessToken: accessToken, accountId: accountId)
        if case .unauthorized = firstAttempt, let refreshToken, !refreshToken.isEmpty {
            if let refreshed = await refreshCodexTokenInMemory(refreshToken: refreshToken) {
                accessToken = refreshed
                let retry = await requestCodexUsage(accessToken: accessToken, accountId: accountId)
                return mapCodexAttempt(retry)
            }
        }
        return mapCodexAttempt(firstAttempt)
    }

    private enum CodexAttempt {
        case success(LiveQuotaResult)
        case unauthorized
        case failure(status: String, message: String)
    }

    private static func mapCodexAttempt(_ attempt: CodexAttempt) -> LiveQuotaResult {
        switch attempt {
        case .success(let res):
            return res
        case .unauthorized:
            return LiveQuotaResult(
                planName: "Codex CLI",
                statusText: "Token 已过期",
                isLive: false,
                windows: [],
                errorMessage: "ChatGPT OAuth 已失效，请在终端运行 codex login 重新登录"
            )
        case .failure(let status, let message):
            return LiveQuotaResult(
                planName: "Codex CLI",
                statusText: status,
                isLive: false,
                windows: [],
                errorMessage: message
            )
        }
    }

    private static func requestCodexUsage(accessToken: String, accountId: String?) async -> CodexAttempt {
        guard let url = URL(string: "https://chatgpt.com/backend-api/wham/usage") else {
            return .failure(status: "URL 错误", message: "内部地址构造失败")
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("codex_cli_rs", forHTTPHeaderField: "User-Agent")
        if let accountId, !accountId.isEmpty {
            req.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(status: "网络异常", message: "未收到有效 HTTP 响应")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .unauthorized
            }
            guard (200...299).contains(http.statusCode) else {
                return .failure(status: "HTTP \(http.statusCode)", message: "Codex 额度接口返回 HTTP \(http.statusCode)")
            }

            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure(status: "解析失败", message: "无法解析 Codex 额度 JSON")
            }

            let rawPlan = (obj["plan_type"] as? String) ?? "Codex"
            let planName = "ChatGPT \(rawPlan.capitalized)"
            var windows: [QuotaWindow] = []

            if let rateLimit = obj["rate_limit"] as? [String: Any] {
                if let primary = rateLimit["primary_window"] as? [String: Any],
                   let w = parseCodexWindow(primary, fallbackTitle: "5 小时窗口") {
                    windows.append(w)
                }
                if let secondary = rateLimit["secondary_window"] as? [String: Any],
                   let w = parseCodexWindow(secondary, fallbackTitle: "每周限额") {
                    windows.append(w)
                }
            }

            if windows.isEmpty {
                return .failure(status: "无额度窗口", message: "接口未返回 rate_limit 窗口数据")
            }

            return .success(LiveQuotaResult(
                planName: planName,
                statusText: "实时已连接",
                isLive: true,
                windows: windows,
                errorMessage: nil
            ))
        } catch {
            return .failure(status: "连接失败", message: "请求失败：\(error.localizedDescription)")
        }
    }

    private static func refreshCodexTokenInMemory(refreshToken: String) async -> String? {
        guard let url = URL(string: "https://auth.openai.com/oauth/token") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        let encoded = refreshToken.addingPercentEncoding(withAllowedCharacters: allowed) ?? refreshToken
        let body = "grant_type=refresh_token&client_id=app_EMoamEEZ73f0CkXaXp7hrann&refresh_token=\(encoded)"
        req.httpBody = Data(body.utf8)

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newToken = obj["access_token"] as? String,
              !newToken.isEmpty else {
            return nil
        }
        return newToken
    }

    private static func parseCodexWindow(_ dict: [String: Any], fallbackTitle: String) -> QuotaWindow? {
        let usedPercent: Double
        if let d = dict["used_percent"] as? Double {
            usedPercent = d
        } else if let i = dict["used_percent"] as? Int {
            usedPercent = Double(i)
        } else {
            return nil
        }

        let remaining = max(0, min(100, Int((100.0 - usedPercent).rounded())))
        let windowSec = (dict["limit_window_seconds"] as? Int) ?? 18000
        let resetAfter: Int
        if let ra = dict["reset_after_seconds"] as? Int {
            resetAfter = max(0, ra)
        } else if let resetAt = dict["reset_at"] as? Double {
            resetAfter = max(0, Int(resetAt - Date().timeIntervalSince1970))
        } else {
            resetAfter = 0
        }

        let title: String
        if windowSec >= 2_000_000 {
            title = "30 天限额"
        } else if windowSec >= 400_000 {
            title = "每周限额"
        } else if windowSec >= 10_000 && windowSec <= 25_000 {
            title = "5 小时窗口"
        } else {
            title = fallbackTitle
        }

        let pace = windowSec > 0 ? max(0, min(100, Int((Double(resetAfter) / Double(windowSec) * 100.0).rounded()))) : 50
        return QuotaWindow(
            title: title,
            remainingPercent: remaining,
            resetText: formatCountdown(seconds: resetAfter),
            paceMarkerPercent: pace
        )
    }

    private static func extractAccountIdFromJWT(_ jwt: String?) -> String? {
        guard let jwt else { return nil }
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = base64.count % 4
        if rem > 0 { base64 += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: base64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let authClaim = obj["https://api.openai.com/auth"] as? [String: Any],
              let accountId = authClaim["chatgpt_account_id"] as? String else {
            return nil
        }
        return accountId
    }

    // MARK: - Formatting Helpers

    private static func parseISOReset(_ iso: String?, defaultWindowSeconds: Double) -> (String, Int) {
        guard let iso else { return ("重置时间未知", 50) }
        let fmtWithFrac = ISO8601DateFormatter()
        fmtWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fmtPlain = ISO8601DateFormatter()
        fmtPlain.formatOptions = [.withInternetDateTime]

        guard let resetDate = fmtWithFrac.date(from: iso) ?? fmtPlain.date(from: iso) else {
            return ("重置时间未知", 50)
        }
        let sec = max(0, Int(resetDate.timeIntervalSinceNow))
        let pace = max(0, min(100, Int((Double(sec) / defaultWindowSeconds * 100.0).rounded())))
        return (formatCountdown(seconds: sec), pace)
    }

    private static func formatCountdown(seconds: Int) -> String {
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
}
