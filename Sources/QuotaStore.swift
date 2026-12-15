import Foundation
import Combine
import SwiftUI
import AppKit
import ServiceManagement

enum AppColorTheme: String, CaseIterable, Identifiable {
    case vibrant = "活力双色"
    case ocean = "深海青蓝"
    case minimal = "极简黑白"

    var id: String { rawValue }

    var geminiColor: Color {
        switch self {
        case .vibrant: return .blue
        case .ocean: return .cyan
        case .minimal: return .primary.opacity(0.75)
        }
    }

    var antigravityColor: Color {
        switch self {
        case .vibrant: return .indigo
        case .ocean: return .teal
        case .minimal: return .primary.opacity(0.68)
        }
    }

    var codexColor: Color {
        switch self {
        case .vibrant: return .green
        case .ocean: return .indigo
        case .minimal: return .primary.opacity(0.55)
        }
    }

    var workbuddyColor: Color {
        switch self {
        case .vibrant: return .orange
        case .ocean: return .mint
        case .minimal: return .primary.opacity(0.65)
        }
    }

    var downloadColor: Color {
        switch self {
        case .vibrant: return .blue
        case .ocean: return .cyan
        case .minimal: return .primary.opacity(0.75)
        }
    }

    var uploadColor: Color {
        switch self {
        case .vibrant: return .purple
        case .ocean: return .teal
        case .minimal: return .secondary
        }
    }

    var nsGeminiDot: NSColor {
        switch self {
        case .vibrant: return NSColor(calibratedRed: 0.32, green: 0.72, blue: 1.0, alpha: 1.0)
        case .ocean: return NSColor(calibratedRed: 0.30, green: 0.85, blue: 0.96, alpha: 1.0)
        case .minimal: return .labelColor
        }
    }

    var nsAntigravityDot: NSColor {
        switch self {
        case .vibrant: return NSColor(calibratedRed: 0.58, green: 0.44, blue: 1.0, alpha: 1.0)
        case .ocean: return NSColor(calibratedRed: 0.22, green: 0.82, blue: 0.80, alpha: 1.0)
        case .minimal: return .labelColor
        }
    }

    var nsCodexDot: NSColor {
        switch self {
        case .vibrant: return NSColor(calibratedRed: 0.28, green: 0.88, blue: 0.56, alpha: 1.0)
        case .ocean: return NSColor(calibratedRed: 0.54, green: 0.62, blue: 1.0, alpha: 1.0)
        case .minimal: return .labelColor
        }
    }

    var nsWorkBuddyDot: NSColor {
        switch self {
        case .vibrant: return NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.25, alpha: 1.0)
        case .ocean: return NSColor(calibratedRed: 0.35, green: 0.92, blue: 0.76, alpha: 1.0)
        case .minimal: return .labelColor
        }
    }

    var nsDownloadArrow: NSColor {
        switch self {
        case .vibrant: return NSColor(calibratedRed: 0.36, green: 0.76, blue: 1.0, alpha: 1.0)
        case .ocean: return NSColor(calibratedRed: 0.30, green: 0.85, blue: 0.96, alpha: 1.0)
        case .minimal: return .labelColor
        }
    }

    var nsUploadArrow: NSColor {
        switch self {
        case .vibrant: return NSColor(calibratedRed: 0.78, green: 0.56, blue: 1.0, alpha: 1.0)
        case .ocean: return NSColor(calibratedRed: 0.35, green: 0.92, blue: 0.76, alpha: 1.0)
        case .minimal: return .labelColor
        }
    }
}

struct MenuBarVisibility: Equatable {
    var showGemini: Bool
    var showAntigravity: Bool
    var showCodex: Bool
    var showWorkBuddy: Bool
    var showDownload: Bool
    var showUpload: Bool
    var showCPU: Bool
    var showGPU: Bool
    var showMemory: Bool
    var showLatency: Bool
}

enum GeminiSourceMode: String, CaseIterable, Identifiable {
    case web = "网页版"
    case cli = "CLI"

    var id: String { rawValue }
}

struct QuotaWindow: Identifiable, Sendable {
    let id = UUID()
    let title: String
    let remainingPercent: Int      // 0...100
    let resetText: String
    let paceMarkerPercent: Int     // Ideal remaining % at current time in window
    let compactValueText: String?

    init(title: String, remainingPercent: Int, resetText: String, paceMarkerPercent: Int, compactValueText: String? = nil) {
        self.title = title
        self.remainingPercent = remainingPercent
        self.resetText = resetText
        self.paceMarkerPercent = paceMarkerPercent
        self.compactValueText = compactValueText
    }
}

struct ProviderQuota: Identifiable, Sendable {
    let id: String
    let name: String
    let shortTag: String
    let planName: String
    let authStatus: String
    let isConnected: Bool
    let windows: [QuotaWindow]
    let errorMessage: String?

    var primaryRemaining: Int? {
        windows.first?.remainingPercent
    }

    var primaryCompactValue: String? {
        windows.first?.compactValueText
    }
}

@MainActor
final class QuotaStore: ObservableObject {
    @Published var visibility: MenuBarVisibility {
        didSet {
            let d = UserDefaults.standard
            d.set(visibility.showGemini, forKey: "vis_showGemini")
            d.set(visibility.showAntigravity, forKey: "vis_showAntigravity")
            d.set(visibility.showCodex, forKey: "vis_showCodex")
            d.set(visibility.showWorkBuddy, forKey: "vis_showWorkBuddy")
            d.set(visibility.showDownload, forKey: "vis_showDownload")
            d.set(visibility.showUpload, forKey: "vis_showUpload")
            d.set(visibility.showCPU, forKey: "vis_showCPU")
            d.set(visibility.showGPU, forKey: "vis_showGPU")
            d.set(visibility.showMemory, forKey: "vis_showMemory")
            d.set(visibility.showLatency, forKey: "vis_showLatency")
        }
    }
    @Published var colorTheme: AppColorTheme {
        didSet { UserDefaults.standard.set(colorTheme.rawValue, forKey: "appColorTheme") }
    }
    @Published var coloredMenuBar: Bool {
        didSet { UserDefaults.standard.set(coloredMenuBar, forKey: "coloredMenuBar") }
    }
    @Published var showSettings: Bool = false
    @Published var showHeatmap: Bool = true
    @Published var popoverContentHeight: CGFloat = 560
    @Published var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @Published var geminiSource: GeminiSourceMode {
        didSet {
            UserDefaults.standard.set(geminiSource.rawValue, forKey: "geminiSourceMode")
            if !isDemoMode {
                Task { await refreshGeminiOnly() }
            }
        }
    }
    @Published var workbuddyRegion: WorkBuddyRegion {
        didSet {
            UserDefaults.standard.set(workbuddyRegion.rawValue, forKey: "workbuddyRegion")
            if !isDemoMode {
                Task { await refreshWorkBuddyOnly() }
            }
        }
    }
    @Published var isDemoMode: Bool = false
    @Published var isRefreshing: Bool = false
    @Published var gemini: ProviderQuota
    @Published var antigravity: ProviderQuota
    @Published var codex: ProviderQuota
    @Published var workbuddy: ProviderQuota
    @Published var lastUpdated: Date?

    private var pollTimer: Timer?

    init() {
        let d = UserDefaults.standard
        func boolDefault(_ key: String, defaultValue: Bool) -> Bool {
            d.object(forKey: key) == nil ? defaultValue : d.bool(forKey: key)
        }

        self.visibility = MenuBarVisibility(
            showGemini: boolDefault("vis_showGemini", defaultValue: true),
            showAntigravity: boolDefault("vis_showAntigravity", defaultValue: true),
            showCodex: boolDefault("vis_showCodex", defaultValue: true),
            showWorkBuddy: boolDefault("vis_showWorkBuddy", defaultValue: true),
            showDownload: boolDefault("vis_showDownload", defaultValue: true),
            showUpload: boolDefault("vis_showUpload", defaultValue: false),
            showCPU: boolDefault("vis_showCPU", defaultValue: false),
            showGPU: boolDefault("vis_showGPU", defaultValue: false),
            showMemory: boolDefault("vis_showMemory", defaultValue: false),
            showLatency: boolDefault("vis_showLatency", defaultValue: false)
        )

        self.coloredMenuBar = boolDefault("coloredMenuBar", defaultValue: true)

        let savedTheme = d.string(forKey: "appColorTheme")
        self.colorTheme = savedTheme.flatMap(AppColorTheme.init(rawValue:)) ?? .vibrant

        let savedSource = d.string(forKey: "geminiSourceMode")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let hasCLI = FileManager.default.fileExists(atPath: "\(home)/.gemini/oauth_creds.json")

        if let savedSource, let parsed = GeminiSourceMode(rawValue: savedSource) {
            self.geminiSource = parsed
        } else {
            self.geminiSource = hasCLI ? .cli : .web
        }

        let savedRegion = d.string(forKey: "workbuddyRegion")
        self.workbuddyRegion = savedRegion.flatMap(WorkBuddyRegion.init(rawValue:)) ?? .cn

        self.gemini = ProviderQuota(
            id: "gemini",
            name: "Gemini",
            shortTag: "G",
            planName: hasCLI ? "Gemini CLI" : "Gemini 网页版",
            authStatus: "读取中...",
            isConnected: false,
            windows: [],
            errorMessage: nil
        )
        self.antigravity = ProviderQuota(
            id: "antigravity",
            name: "Antigravity",
            shortTag: "A",
            planName: "Antigravity / agy",
            authStatus: "读取中...",
            isConnected: false,
            windows: [],
            errorMessage: nil
        )
        self.codex = ProviderQuota(
            id: "codex",
            name: "ChatGPT Codex",
            shortTag: "C",
            planName: "Codex CLI",
            authStatus: "读取中...",
            isConnected: false,
            windows: [],
            errorMessage: nil
        )
        self.workbuddy = ProviderQuota(
            id: "workbuddy",
            name: "WorkBuddy",
            shortTag: "W",
            planName: "WorkBuddy",
            authStatus: "读取中...",
            isConnected: false,
            windows: [],
            errorMessage: nil
        )

        GeminiWebSession.shared.setLiveUpdateHandler { [weak self] result in
            guard let self, !self.isDemoMode, self.geminiSource == .web else { return }
            self.applyGeminiResult(result)
            self.lastUpdated = Date()
            self.recordHistory()
        }

        AntigravityWebSession.shared.setLiveUpdateHandler { [weak self] result in
            guard let self, !self.isDemoMode else { return }
            self.applyAntigravityResult(result)
            self.lastUpdated = Date()
            self.recordHistory()
        }

        WorkBuddyWebSession.shared.setLiveUpdateHandler { [weak self] result in
            guard let self, !self.isDemoMode else { return }
            self.applyWorkBuddyResult(result)
            self.lastUpdated = Date()
            self.recordHistory()
        }

        startPolling()
        Task { await refreshLive() }
    }

    func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isDemoMode else { return }
                await self.refreshLive()
            }
        }
        if let pollTimer {
            RunLoop.main.add(pollTimer, forMode: .common)
        }
    }

    func refreshLive() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let currentSource = geminiSource
        let currentRegion = workbuddyRegion
        async let codexRes = QuotaFetchers.fetchCodex()
        async let agyRes = AntigravityWebSession.shared.fetchSilently()
        async let wbRes = WorkBuddyWebSession.shared.fetchSilently(region: currentRegion)
        let geminiRes: LiveQuotaResult
        if currentSource == .web {
            geminiRes = await GeminiWebSession.shared.fetchSilently()
        } else {
            geminiRes = await QuotaFetchers.fetchGemini()
        }
        let a = await agyRes
        let c = await codexRes
        let w = await wbRes

        if !isDemoMode {
            applyGeminiResult(geminiRes)
            applyAntigravityResult(a)
            applyWorkBuddyResult(w)
            codex = ProviderQuota(
                id: "codex",
                name: "ChatGPT Codex",
                shortTag: "C",
                planName: c.planName,
                authStatus: c.statusText,
                isConnected: c.isLive,
                windows: c.windows,
                errorMessage: c.errorMessage
            )
            lastUpdated = Date()
            recordHistory()
        }
    }

    func refreshGeminiOnly() async {
        gemini = ProviderQuota(
            id: "gemini",
            name: "Gemini",
            shortTag: "G",
            planName: geminiSource == .web ? "Gemini 网页版" : "Gemini CLI",
            authStatus: "读取中...",
            isConnected: false,
            windows: [],
            errorMessage: nil
        )
        let res = geminiSource == .web
            ? await GeminiWebSession.shared.fetchSilently()
            : await QuotaFetchers.fetchGemini()
        if !isDemoMode {
            applyGeminiResult(res)
            lastUpdated = Date()
            recordHistory()
        }
    }

    func refreshWorkBuddyOnly() async {
        let region = workbuddyRegion
        workbuddy = ProviderQuota(
            id: "workbuddy",
            name: "WorkBuddy",
            shortTag: "W",
            planName: "WorkBuddy \(region.rawValue)",
            authStatus: "读取中...",
            isConnected: false,
            windows: [],
            errorMessage: nil
        )
        let res = await WorkBuddyWebSession.shared.fetchSilently(region: region)
        if !isDemoMode {
            applyWorkBuddyResult(res)
            lastUpdated = Date()
            recordHistory()
        }
    }

    private func recordHistory() {
        UsageHistoryStore.shared.recordSnapshot(
            geminiPct: gemini.primaryRemaining,
            codexPct: codex.primaryRemaining,
            workbuddyPct: workbuddy.primaryRemaining
        )
    }

    func refreshAntigravityOnly() async {
        antigravity = ProviderQuota(
            id: "antigravity",
            name: "Antigravity",
            shortTag: "A",
            planName: "Antigravity / agy",
            authStatus: "读取中...",
            isConnected: false,
            windows: [],
            errorMessage: nil
        )
        let res = await AntigravityWebSession.shared.fetchSilently()
        if !isDemoMode {
            applyAntigravityResult(res)
            lastUpdated = Date()
            recordHistory()
        }
    }

    private func applyGeminiResult(_ g: LiveQuotaResult) {
        gemini = ProviderQuota(
            id: "gemini",
            name: "Gemini",
            shortTag: "G",
            planName: g.planName,
            authStatus: g.statusText,
            isConnected: g.isLive,
            windows: g.windows,
            errorMessage: g.errorMessage
        )
    }

    private func applyAntigravityResult(_ a: LiveQuotaResult) {
        antigravity = ProviderQuota(
            id: "antigravity",
            name: "Antigravity",
            shortTag: "A",
            planName: a.planName,
            authStatus: a.statusText,
            isConnected: a.isLive,
            windows: a.windows,
            errorMessage: a.errorMessage
        )
    }

    private func applyWorkBuddyResult(_ w: LiveQuotaResult) {
        workbuddy = ProviderQuota(
            id: "workbuddy",
            name: "WorkBuddy",
            shortTag: "W",
            planName: w.planName,
            authStatus: w.statusText,
            isConnected: w.isLive,
            windows: w.windows,
            errorMessage: w.errorMessage
        )
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }
}
