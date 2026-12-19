import AppKit
import SwiftUI
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var hostingController: NSHostingController<PopoverView>!
    private var cancellables = Set<AnyCancellable>()

    private let quotaStore = QuotaStore()
    private let networkMonitor = NetworkMonitor()
    private let systemMonitor = SystemMonitor()
    private let historyStore = UsageHistoryStore.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.action = #selector(handleStatusItemClick(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        let contentView = PopoverView(
            quotaStore: quotaStore,
            networkMonitor: networkMonitor,
            systemMonitor: systemMonitor,
            historyStore: historyStore,
            onQuit: { NSApp.terminate(nil) }
        )

        hostingController = NSHostingController(rootView: contentView)
        hostingController.sizingOptions = [.preferredContentSize]

        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = hostingController

        let prefsPub = Publishers.CombineLatest3(
            quotaStore.$visibility,
            quotaStore.$colorTheme,
            quotaStore.$coloredMenuBar
        )
        let quotaPub = Publishers.CombineLatest4(
            quotaStore.$gemini,
            quotaStore.$antigravity,
            quotaStore.$codex,
            quotaStore.$workbuddy
        )
        let netPub = networkMonitor.$smoothedDownloadBps.combineLatest(networkMonitor.$smoothedUploadBps)
        let latAndLM = Publishers.CombineLatest3(
            systemMonitor.$geminiLatencyMs,
            systemMonitor.$codexLatencyMs,
            systemMonitor.$lmStudio
        )
        let sysPub = Publishers.CombineLatest4(
            systemMonitor.$cpuPercent,
            systemMonitor.$gpuPercent,
            systemMonitor.$memoryPercent,
            latAndLM
        )

        Publishers.CombineLatest4(prefsPub, quotaPub, netPub, sysPub)
            .receive(on: RunLoop.main)
            .sink { [weak self] prefs, quotas, net, sys in
                let minLatency: Int? = {
                    switch (sys.3.0, sys.3.1) {
                    case let (g?, c?): return min(g, c)
                    case let (g?, nil): return g
                    case let (nil, c?): return c
                    case (nil, nil): return nil
                    }
                }()
                self?.updateStatusBarTitle(
                    vis: prefs.0,
                    theme: prefs.1,
                    colored: prefs.2,
                    gemini: quotas.0,
                    antigravity: quotas.1,
                    codex: quotas.2,
                    workbuddy: quotas.3,
                    lmStudio: sys.3.2,
                    dl: net.0,
                    ul: net.1,
                    cpu: sys.0,
                    gpu: sys.1,
                    mem: sys.2,
                    latencyMs: minLatency
                )
            }
            .store(in: &cancellables)

        updateStatusBarTitle(
            vis: quotaStore.visibility,
            theme: quotaStore.colorTheme,
            colored: quotaStore.coloredMenuBar,
            gemini: quotaStore.gemini,
            antigravity: quotaStore.antigravity,
            codex: quotaStore.codex,
            workbuddy: quotaStore.workbuddy,
            lmStudio: systemMonitor.lmStudio,
            dl: 0,
            ul: 0,
            cpu: 0,
            gpu: 0,
            mem: 0,
            latencyMs: nil
        )
    }

    private func updateStatusBarTitle(
        vis: MenuBarVisibility,
        theme: AppColorTheme,
        colored: Bool,
        gemini: ProviderQuota,
        antigravity: ProviderQuota,
        codex: ProviderQuota,
        workbuddy: ProviderQuota,
        lmStudio: LMStudioStatus,
        dl: Double,
        ul: Double,
        cpu: Int,
        gpu: Int,
        mem: Int,
        latencyMs: Int?
    ) {
        guard let button = statusItem.button else { return }

        let textFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let dotFont = NSFont.systemFont(ofSize: 8.5, weight: .bold)
        let baseTextColor = NSColor.labelColor
        let result = NSMutableAttributedString()

        func appendSpacerIfNeeded() {
            if result.length > 0 {
                result.append(NSAttributedString(string: "  ", attributes: [.font: textFont]))
            }
        }

        func appendDotItem(dotColor: NSColor, text: String, warning: Bool = false) {
            appendSpacerIfNeeded()
            if colored {
                let c = warning ? NSColor.systemRed : dotColor
                result.append(NSAttributedString(string: "●", attributes: [
                    .font: dotFont,
                    .foregroundColor: c,
                    .baselineOffset: 1.0
                ]))
                result.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 4)]))
            }
            result.append(NSAttributedString(string: text, attributes: [
                .font: textFont,
                .foregroundColor: warning ? NSColor.systemRed : baseTextColor
            ]))
        }

        if vis.showGemini {
            let pct = gemini.primaryRemaining
            let str = pct.map { "G\($0)%" } ?? "G--"
            appendDotItem(dotColor: theme.nsGeminiDot, text: str, warning: (pct ?? 100) <= 20)
        }

        if vis.showAntigravity {
            let pct = antigravity.primaryRemaining
            let str = pct.map { "A\($0)%" } ?? "A--"
            appendDotItem(dotColor: theme.nsAntigravityDot, text: str, warning: (pct ?? 100) <= 20)
        }

        if vis.showCodex {
            let pct = codex.primaryRemaining
            let str = pct.map { "C\($0)%" } ?? "C--"
            appendDotItem(dotColor: theme.nsCodexDot, text: str, warning: (pct ?? 100) <= 20)
        }

        if vis.showWorkBuddy {
            let pct = workbuddy.primaryRemaining
            let shortVal = workbuddy.primaryCompactValue
            let str: String
            if let shortVal {
                str = "W\(shortVal)"
            } else if let pct {
                str = "W\(pct)%"
            } else {
                str = "W--"
            }
            appendDotItem(dotColor: theme.nsWorkBuddyDot, text: str, warning: (pct ?? 100) <= 20)
        }

        if vis.showLMStudio {
            let dotColor: NSColor = {
                if !lmStudio.isOnline { return NSColor.tertiaryLabelColor }
                if lmStudio.needsAuth { return NSColor.systemOrange }
                return lmStudio.primaryModel != nil
                    ? NSColor(calibratedRed: 0.20, green: 0.85, blue: 0.72, alpha: 1.0)
                    : NSColor.systemOrange
            }()
            appendDotItem(dotColor: dotColor, text: lmStudio.menuBarLabel, warning: false)
        }

        if vis.showDownload || vis.showUpload {
            appendSpacerIfNeeded()
            if vis.showDownload {
                let arrowColor = colored ? theme.nsDownloadArrow : baseTextColor
                result.append(NSAttributedString(string: "↓", attributes: [.font: textFont, .foregroundColor: arrowColor]))
                result.append(NSAttributedString(string: NetworkMonitor.formatCompactSteadySpeed(dl), attributes: [.font: textFont, .foregroundColor: baseTextColor]))
            }
            if vis.showUpload {
                if vis.showDownload {
                    result.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 5)]))
                }
                let arrowColor = colored ? theme.nsUploadArrow : baseTextColor
                result.append(NSAttributedString(string: "↑", attributes: [.font: textFont, .foregroundColor: arrowColor]))
                result.append(NSAttributedString(string: NetworkMonitor.formatCompactSteadySpeed(ul), attributes: [.font: textFont, .foregroundColor: baseTextColor]))
            }
        }

        if vis.showCPU {
            appendSpacerIfNeeded()
            let c: NSColor = cpu >= 80 ? .systemOrange : baseTextColor
            result.append(NSAttributedString(string: "CPU\(cpu)%", attributes: [.font: textFont, .foregroundColor: c]))
        }

        if vis.showGPU {
            appendSpacerIfNeeded()
            let c: NSColor = gpu >= 80 ? .systemOrange : baseTextColor
            result.append(NSAttributedString(string: "GPU\(gpu)%", attributes: [.font: textFont, .foregroundColor: c]))
        }

        if vis.showMemory {
            appendSpacerIfNeeded()
            let c: NSColor = mem >= 85 ? .systemOrange : baseTextColor
            result.append(NSAttributedString(string: "RAM\(mem)%", attributes: [.font: textFont, .foregroundColor: c]))
        }

        if vis.showLatency {
            appendSpacerIfNeeded()
            let str = latencyMs.map { "\($0)ms" } ?? "--ms"
            let dotC: NSColor = {
                guard let ms = latencyMs else { return .systemRed }
                if ms < 300 { return .systemGreen }
                if ms < 800 { return .systemOrange }
                return .systemRed
            }()
            appendDotItem(dotColor: dotC, text: str, warning: latencyMs == nil)
        }

        if result.length == 0 {
            result.append(NSAttributedString(string: "AI", attributes: [.font: textFont, .foregroundColor: baseTextColor]))
        }

        button.attributedTitle = result
    }

    @objc private func handleStatusItemClick(_ sender: AnyObject?) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }
        if event.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            let fittingSize = hostingController.view.fittingSize
            if fittingSize.width > 0 && fittingSize.height > 0 {
                popover.contentSize = fittingSize
            }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showContextMenu() {
        if popover.isShown {
            popover.performClose(nil)
        }
        let menu = NSMenu()
        let refreshItem = NSMenuItem(title: "立即刷新额度", action: #selector(refreshFromMenu), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 AIQuotaBar", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func refreshFromMenu() {
        Task {
            await quotaStore.refreshLive()
            await systemMonitor.probeLatencies()
            await systemMonitor.probeLMStudio()
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
