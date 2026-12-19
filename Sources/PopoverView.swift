import SwiftUI
import AppKit

private struct ScrollContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 520
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct PopoverView: View {
    @ObservedObject var quotaStore: QuotaStore
    @ObservedObject var networkMonitor: NetworkMonitor
    @ObservedObject var systemMonitor: SystemMonitor
    @ObservedObject var historyStore: UsageHistoryStore
    let onQuit: () -> Void

    private var maxScrollHeight: CGFloat {
        let visibleH = NSScreen.main?.visibleFrame.height ?? 860
        return max(360, min(680, visibleH - 180))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            headerBar

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 9) {
                        GeminiCardView(quotaStore: quotaStore)
                        AntigravityCardView(quotaStore: quotaStore)
                        ProviderCardView(provider: quotaStore.codex, tint: quotaStore.colorTheme.codexColor)
                        WorkBuddyCardView(quotaStore: quotaStore)

                        if quotaStore.showHeatmap {
                            UsageHeatmapCardView(historyStore: historyStore, theme: quotaStore.colorTheme)
                        }

                        NetworkCardView(networkMonitor: networkMonitor, theme: quotaStore.colorTheme)
                        SystemCardView(systemMonitor: systemMonitor, theme: quotaStore.colorTheme)

                        if quotaStore.showSettings {
                            settingsPanel
                                .id("settingsPanel")
                        }
                    }
                    .padding(.trailing, 2)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: ScrollContentHeightKey.self, value: geo.size.height)
                        }
                    )
                }
                .frame(height: min(quotaStore.popoverContentHeight, maxScrollHeight))
                .onPreferenceChange(ScrollContentHeightKey.self) { h in
                    if h > 0 && abs(quotaStore.popoverContentHeight - h) > 1 {
                        quotaStore.popoverContentHeight = h
                    }
                }
                .onChange(of: quotaStore.showSettings) { _, isOpen in
                    if isOpen {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo("settingsPanel", anchor: .bottom)
                            }
                        }
                    }
                }
            }

            footerBar
        }
        .padding(12)
        .frame(width: 364)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(quotaStore.colorTheme.geminiColor)
            Text("AIQuotaBar")
                .font(.system(size: 14, weight: .semibold))
            Text("v1.3.6")
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(quotaStore.colorTheme.geminiColor.opacity(0.14), in: Capsule())
                .foregroundStyle(quotaStore.colorTheme.geminiColor)

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    quotaStore.showHeatmap.toggle()
                }
            } label: {
                Image(systemName: "square.grid.3x3.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(quotaStore.showHeatmap ? quotaStore.colorTheme.codexColor : .secondary)
            }
            .buttonStyle(.plain)
            .help("展开/收起 30 天用量热力图")

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    quotaStore.showSettings.toggle()
                }
            } label: {
                Image(systemName: quotaStore.showSettings ? "slider.horizontal.3" : "gearshape")
                    .font(.system(size: 12))
                    .foregroundStyle(quotaStore.showSettings ? quotaStore.colorTheme.geminiColor : .secondary)
            }
            .buttonStyle(.plain)
            .help("自定义顶栏显示项与配色")

            Button {
                Task {
                    await quotaStore.refreshLive()
                    await systemMonitor.probeLatencies()
                    await systemMonitor.probeLMStudio()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .rotationEffect(.degrees(quotaStore.isRefreshing ? 360 : 0))
                    .animation(quotaStore.isRefreshing ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default, value: quotaStore.isRefreshing)
            }
            .buttonStyle(.plain)
            .disabled(quotaStore.isRefreshing)
            .help("立即刷新全部额度与延迟")
        }
    }

    private var settingsPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("顶栏显示项（可自由组合）")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                MenuChipToggle(title: "Gemini", color: quotaStore.colorTheme.geminiColor, isOn: $quotaStore.visibility.showGemini)
                MenuChipToggle(title: "Antigravity", color: quotaStore.colorTheme.antigravityColor, isOn: $quotaStore.visibility.showAntigravity)
                MenuChipToggle(title: "Codex", color: quotaStore.colorTheme.codexColor, isOn: $quotaStore.visibility.showCodex)
                MenuChipToggle(title: "WorkBuddy", color: quotaStore.colorTheme.workbuddyColor, isOn: $quotaStore.visibility.showWorkBuddy)
                MenuChipToggle(title: "LM Studio", color: .mint, isOn: $quotaStore.visibility.showLMStudio)
                MenuChipToggle(title: "↓ 下载", color: quotaStore.colorTheme.downloadColor, isOn: $quotaStore.visibility.showDownload)
                MenuChipToggle(title: "↑ 上传", color: quotaStore.colorTheme.uploadColor, isOn: $quotaStore.visibility.showUpload)
                MenuChipToggle(title: "CPU", color: .orange, isOn: $quotaStore.visibility.showCPU)
                MenuChipToggle(title: "GPU", color: .purple, isOn: $quotaStore.visibility.showGPU)
                MenuChipToggle(title: "内存", color: .teal, isOn: $quotaStore.visibility.showMemory)
                MenuChipToggle(title: "延迟", color: .green, isOn: $quotaStore.visibility.showLatency)
            }

            Divider()

            HStack {
                Text("配色主题")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $quotaStore.colorTheme) {
                    ForEach(AppColorTheme.allCases) { theme in
                        Text(theme.rawValue).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
            }

            HStack {
                Text("顶栏彩色色点区分")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("", isOn: $quotaStore.coloredMenuBar)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
            }

            HStack {
                Text("开机自动启动")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { quotaStore.launchAtLogin },
                    set: { quotaStore.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var footerBar: some View {
        VStack(spacing: 6) {
            Divider()
            HStack {
                if let updated = quotaStore.lastUpdated {
                    Text("每 3 分钟自动刷新 · 上次 \(formattedTime(updated))")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                } else {
                    Text("竖线 = 均匀消耗参考线 (Pace)")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button(action: onQuit) {
                    HStack(spacing: 3) {
                        Image(systemName: "power")
                            .font(.system(size: 10, weight: .semibold))
                        Text("退出")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func formattedTime(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return fmt.string(from: date)
    }
}

private struct UsageHeatmapCardView: View {
    @ObservedObject var historyStore: UsageHistoryStore
    let theme: AppColorTheme

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 10)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("近 30 天用量热力图")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("活跃 \(historyStore.activeDaysCount) 天 · 今日 -\(historyStore.todayScore)%")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(historyStore.days30) { day in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(cellColor(level: day.level))
                        .frame(height: 14)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .stroke(day.isToday ? Color.primary.opacity(0.7) : Color.clear, lineWidth: 1)
                        )
                        .help("\(day.dateString)：累计消耗 \(day.score)%")
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func cellColor(level: Int) -> Color {
        let base = theme.codexColor
        switch level {
        case 0: return Color.primary.opacity(0.08)
        case 1: return base.opacity(0.28)
        case 2: return base.opacity(0.52)
        case 3: return base.opacity(0.76)
        default: return base
        }
    }
}

private struct MenuChipToggle: View {
    let title: String
    let color: Color
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(isOn ? color : Color.secondary.opacity(0.3))
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 11, weight: isOn ? .semibold : .regular))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isOn ? color.opacity(0.16) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isOn ? color.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .foregroundStyle(isOn ? .primary : .secondary)
        }
        .buttonStyle(.plain)
    }
}

private struct GeminiCardView: View {
    @ObservedObject var quotaStore: QuotaStore

    var body: some View {
        let provider = quotaStore.gemini

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(provider.name)
                    .font(.system(size: 13, weight: .semibold))
                Text(provider.planName.isEmpty ? "网页版" : provider.planName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(provider.authStatus)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(provider.isConnected ? Color.green : Color.orange)
            }

            if provider.windows.isEmpty {
                if let err = provider.errorMessage {
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }

                HStack(spacing: 8) {
                    Button {
                        GeminiWebSession.shared.openLoginWindow()
                    } label: {
                        Label("登录网页版", systemImage: "safari")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        GeminiWebSession.shared.promptPasteCookie()
                    } label: {
                        Text("粘贴 Cookie")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                ForEach(provider.windows) { window in
                    QuotaBarRow(window: window, defaultTint: quotaStore.colorTheme.geminiColor)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct AntigravityCardView: View {
    @ObservedObject var quotaStore: QuotaStore

    var body: some View {
        let provider = quotaStore.antigravity

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(provider.name)
                    .font(.system(size: 13, weight: .semibold))
                Text(provider.planName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(provider.authStatus)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(provider.isConnected ? Color.green : Color.orange)
                if provider.isConnected {
                    Button {
                        AntigravityWebSession.shared.openLoginWindow()
                    } label: {
                        Image(systemName: "macwindow")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("打开 Antigravity 用量窗口")
                }
            }

            if provider.windows.isEmpty {
                if let err = provider.errorMessage {
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }

                HStack(spacing: 8) {
                    Button {
                        AntigravityWebSession.shared.openLoginWindow()
                    } label: {
                        Label("登录 Antigravity", systemImage: "safari")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(quotaStore.colorTheme.antigravityColor)
                    .controlSize(.small)

                    Button {
                        AntigravityWebSession.shared.promptPasteCookie()
                    } label: {
                        Text("粘贴 Cookie")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                ForEach(provider.windows) { window in
                    QuotaBarRow(window: window, defaultTint: quotaStore.colorTheme.antigravityColor)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct WorkBuddyCardView: View {
    @ObservedObject var quotaStore: QuotaStore

    var body: some View {
        let provider = quotaStore.workbuddy

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(provider.name)
                    .font(.system(size: 13, weight: .semibold))

                Picker("", selection: $quotaStore.workbuddyRegion) {
                    ForEach(WorkBuddyRegion.allCases) { region in
                        Text(region.rawValue).tag(region)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 108)
                .controlSize(.mini)

                Spacer()

                Text(provider.authStatus)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(provider.isConnected ? Color.green : Color.orange)
            }

            if provider.windows.isEmpty {
                if let err = provider.errorMessage {
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }

                HStack(spacing: 8) {
                    Button {
                        WorkBuddyWebSession.shared.openLoginWindow(region: quotaStore.workbuddyRegion)
                    } label: {
                        Label("登录 WorkBuddy", systemImage: "safari")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        WorkBuddyWebSession.shared.promptPasteCookie(region: quotaStore.workbuddyRegion)
                    } label: {
                        Text("粘贴 Cookie")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                ForEach(provider.windows) { window in
                    QuotaBarRow(window: window, defaultTint: quotaStore.colorTheme.workbuddyColor)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct ProviderCardView: View {
    let provider: ProviderQuota
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(provider.name)
                    .font(.system(size: 13, weight: .semibold))
                Text(provider.planName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(provider.authStatus)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(provider.isConnected ? Color.green : Color.orange)
            }

            if provider.windows.isEmpty {
                if let err = provider.errorMessage {
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            } else {
                ForEach(provider.windows) { window in
                    QuotaBarRow(window: window, defaultTint: tint)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct QuotaBarRow: View {
    let window: QuotaWindow
    let defaultTint: Color

    private var barColor: Color {
        if window.remainingPercent <= 20 {
            return .red
        } else if window.remainingPercent < window.paceMarkerPercent - 10 {
            return .orange
        }
        return defaultTint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(window.title)
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Text("剩 \(window.remainingPercent)%")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(window.remainingPercent <= 20 ? .red : .primary)
                Text("· \(window.resetText)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                let width = geo.size.width
                let fillWidth = max(4, width * CGFloat(window.remainingPercent) / 100.0)
                let paceX = width * CGFloat(window.paceMarkerPercent) / 100.0

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.1))
                        .frame(height: 6)

                    Capsule()
                        .fill(barColor)
                        .frame(width: fillWidth, height: 6)

                    Rectangle()
                        .fill(Color.primary.opacity(0.65))
                        .frame(width: 1.5, height: 10)
                        .offset(x: max(0, min(width - 2, paceX)))
                }
            }
            .frame(height: 10)
        }
    }
}

private struct NetworkCardView: View {
    @ObservedObject var networkMonitor: NetworkMonitor
    let theme: AppColorTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("实时网络")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("接口 \(networkMonitor.activeInterface) · 1s 采样")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                SpeedStatBox(
                    symbol: "arrow.down",
                    label: "下载",
                    value: NetworkMonitor.formatDetailedSpeed(networkMonitor.downloadBytesPerSec),
                    color: theme.downloadColor
                )
                SpeedStatBox(
                    symbol: "arrow.up",
                    label: "上传",
                    value: NetworkMonitor.formatDetailedSpeed(networkMonitor.uploadBytesPerSec),
                    color: theme.uploadColor
                )
            }

            NetworkSparklineView(samples: networkMonitor.history, dlColor: theme.downloadColor, ulColor: theme.uploadColor)
                .frame(height: 36)
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct SystemCardView: View {
    @ObservedObject var systemMonitor: SystemMonitor
    let theme: AppColorTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                MetricMiniCard(
                    icon: "cpu",
                    label: "CPU",
                    value: "\(systemMonitor.cpuPercent)%",
                    percent: systemMonitor.cpuPercent,
                    color: systemMonitor.cpuPercent >= 80 ? .orange : theme.geminiColor
                )
                MetricMiniCard(
                    icon: "gpu",
                    label: "GPU",
                    value: "\(systemMonitor.gpuPercent)%",
                    percent: systemMonitor.gpuPercent,
                    color: systemMonitor.gpuPercent >= 80 ? .orange : .purple
                )
                MetricMiniCard(
                    icon: "memorychip",
                    label: "内存",
                    value: String(format: "%.0f/%.0fG", systemMonitor.memoryUsedGB, systemMonitor.memoryTotalGB),
                    percent: systemMonitor.memoryPercent,
                    color: systemMonitor.memoryPercent >= 85 ? .orange : theme.codexColor
                )
            }

            LMStudioStatusRow(status: systemMonitor.lmStudio, onConfigureToken: { systemMonitor.promptLMStudioToken() })

            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text("接口延迟")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                LatencyBadge(label: "Gemini", ms: systemMonitor.geminiLatencyMs)
                LatencyBadge(label: "Codex", ms: systemMonitor.codexLatencyMs)
            }
            .padding(.horizontal, 4)
        }
        .padding(8)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct MetricMiniCard: View {
    let icon: String
    let label: String
    let value: String
    let percent: Int
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(color)
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                Spacer()
                Text(value)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
            }
            MiniBar(percent: percent, color: color)
        }
        .padding(7)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct LMStudioStatusRow: View {
    let status: LMStudioStatus
    let onConfigureToken: () -> Void

    private var dotColor: Color {
        if !status.isOnline { return .secondary.opacity(0.45) }
        if status.needsAuth { return .orange }
        return status.primaryModel != nil ? .mint : .orange
    }

    private var rightText: String {
        if !status.isOnline { return "未启动" }
        if status.needsAuth { return "需鉴权" }
        if let ms = status.latencyMs {
            return status.primaryModel != nil ? "在线 · \(ms)ms" : "待机 · \(ms)ms"
        }
        return status.primaryModel != nil ? "在线" : "待机"
    }

    private var tooltipText: String {
        if !status.isOnline {
            return "本机 LM Studio 本地服务（localhost:1234）未运行"
        }
        if status.needsAuth {
            return "LM Studio 服务在线，但开启了 API Token 鉴权；点右侧「填 Token」即可读取已加载模型"
        }
        if status.loadedModels.isEmpty {
            return "LM Studio 服务在线，当前未加载模型"
        }
        let list = status.loadedModels.joined(separator: ", ")
        if let ctx = status.contextLabel {
            return "已加载：\(list) (\(ctx))"
        }
        return "已加载：\(list)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text("LM Studio")
                .font(.system(size: 10, weight: .semibold))
            if status.needsAuth {
                Text("服务在线 · 需 Token")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            } else if let model = status.primaryModel {
                Text(model)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(status.isOnline ? "未加载模型" : "本地模型离线")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if status.needsAuth {
                Button(action: onConfigureToken) {
                    Text("填 Token")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            } else {
                Text(rightText)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(status.isOnline ? (status.primaryModel != nil ? Color.mint : Color.orange) : Color.secondary)
                if status.isOnline {
                    Button(action: onConfigureToken) {
                        Image(systemName: "key")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("修改或清除 LM Studio API Token")
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .help(tooltipText)
    }
}

private struct LatencyBadge: View {
    let label: String
    let ms: Int?

    private var dotColor: Color {
        guard let ms else { return .red }
        if ms < 300 { return .green }
        if ms < 800 { return .orange }
        return .red
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text(ms.map { "\(label) \($0)ms" } ?? "\(label) 超时")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

private struct MiniBar: View {
    let percent: Int
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.1))
                    .frame(height: 5)
                Capsule()
                    .fill(color)
                    .frame(width: max(4, geo.size.width * CGFloat(max(0, min(100, percent))) / 100.0), height: 5)
            }
        }
        .frame(height: 5)
    }
}

private struct SpeedStatBox: View {
    let symbol: String
    let label: String
    let value: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(color)
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct NetworkSparklineView: View {
    let samples: [NetworkSample]
    let dlColor: Color
    let ulColor: Color

    var body: some View {
        GeometryReader { geo in
            let maxVal = max(10_240.0, samples.map { max($0.downloadBps, $0.uploadBps) }.max() ?? 10_240.0)
            let w = geo.size.width
            let h = geo.size.height
            let count = max(2, samples.count)

            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.04))

                Path { path in
                    for (idx, sample) in samples.enumerated() {
                        let x = w * CGFloat(idx) / CGFloat(count - 1)
                        let y = h - (h * 0.85 * CGFloat(sample.downloadBps / maxVal)) - 3
                        if idx == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(dlColor, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))

                Path { path in
                    for (idx, sample) in samples.enumerated() {
                        let x = w * CGFloat(idx) / CGFloat(count - 1)
                        let y = h - (h * 0.85 * CGFloat(sample.uploadBps / maxVal)) - 3
                        if idx == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(ulColor.opacity(0.75), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
