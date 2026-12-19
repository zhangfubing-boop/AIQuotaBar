import Foundation
import AppKit
import Darwin
import IOKit
import Combine

struct LMStudioStatus: Equatable, Sendable {
    var isOnline: Bool = false
    var needsAuth: Bool = false
    var loadedModels: [String] = []
    var latencyMs: Int? = nil
    var contextLength: Int? = nil

    var primaryModel: String? {
        loadedModels.first
    }

    var primaryModelShort: String? {
        guard let raw = loadedModels.first else { return nil }
        let lastSeg = raw.split(separator: "/").last.map(String.init) ?? raw
        let cleaned = lastSeg
            .replacingOccurrences(of: "-mlx", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "-gguf", with: "", options: .caseInsensitive)
        if cleaned.count <= 14 {
            return cleaned
        }
        return String(cleaned.prefix(13)) + "…"
    }

    var menuBarLabel: String {
        if !isOnline {
            return "LM 离线"
        }
        if needsAuth {
            return "LM 在线"
        }
        if let short = primaryModelShort {
            return loadedModels.count > 1 ? "LM \(short)+\(loadedModels.count - 1)" : "LM \(short)"
        }
        return "LM 待机"
    }

    var contextLabel: String? {
        guard let ctx = contextLength, ctx > 0 else { return nil }
        if ctx >= 1024 {
            return "\(ctx / 1024)K ctx"
        }
        return "\(ctx) ctx"
    }
}

@MainActor
final class SystemMonitor: ObservableObject {
    @Published var cpuPercent: Int = 0
    @Published var gpuPercent: Int = 0
    @Published var memoryUsedGB: Double = 0
    @Published var memoryTotalGB: Double = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
    @Published var memoryPercent: Int = 0

    // Real-time AI endpoint round-trip latency in ms (nil = unreachable/pending)
    @Published var geminiLatencyMs: Int? = nil
    @Published var codexLatencyMs: Int? = nil

    // Local LM Studio server & loaded model status (default port 1234)
    @Published var lmStudio: LMStudioStatus = LMStudioStatus()

    private var prevCPUInfo: host_cpu_load_info?
    private var sysTimer: Timer?
    private var latencyTimer: Timer?
    private var lmStudioTimer: Timer?

    private var lmStudioTokenPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.config/aiquotabar/lmstudio_token"
    }

    private static let latencySession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 5.0
        return URLSession(configuration: config)
    }()

    private static let localSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        config.timeoutIntervalForResource = 2.0
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config)
    }()

    init() {
        sampleSystem()
        start()
        Task { await probeLatencies() }
        Task { await probeLMStudio() }
    }

    func start() {
        sysTimer?.invalidate()
        sysTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sampleSystem()
            }
        }
        if let sysTimer {
            RunLoop.main.add(sysTimer, forMode: .common)
        }

        latencyTimer?.invalidate()
        latencyTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.probeLatencies()
            }
        }
        if let latencyTimer {
            RunLoop.main.add(latencyTimer, forMode: .common)
        }

        lmStudioTimer?.invalidate()
        lmStudioTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.probeLMStudio()
            }
        }
        if let lmStudioTimer {
            RunLoop.main.add(lmStudioTimer, forMode: .common)
        }
    }

    func promptLMStudioToken() {
        let alert = NSAlert()
        alert.messageText = "设置 LM Studio API Token"
        alert.informativeText = "你的 LM Studio 本地服务开启了 Token 鉴权。请粘贴 LM Studio 的 API Token（仅保存在本机 0600 权限文件，不读取系统钥匙串；留空点保存可清除）。"
        alert.addButton(withTitle: "保存并检测")
        alert.addButton(withTitle: "取消")

        let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        input.placeholderString = "例如：sk-lm-..."
        alert.accessoryView = input

        NSApp.activate(ignoringOtherApps: true)
        let resp = alert.runModal()
        guard resp == .alertFirstButtonReturn else { return }

        let token = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            try? FileManager.default.removeItem(atPath: lmStudioTokenPath)
        } else {
            let dir = (lmStudioTokenPath as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: lmStudioTokenPath, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
        }
        Task { await probeLMStudio() }
    }

    private func loadLMStudioToken() -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: lmStudioTokenPath)),
              let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty else {
            return nil
        }
        return str
    }

    var primaryLatencyMs: Int? {
        switch (geminiLatencyMs, codexLatencyMs) {
        case let (g?, c?): return min(g, c)
        case let (g?, nil): return g
        case let (nil, c?): return c
        case (nil, nil): return nil
        }
    }

    private func sampleSystem() {
        sampleCPU()
        sampleGPU()
        sampleMemory()
    }

    private func sampleCPU() {
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        var cpuLoad = host_cpu_load_info()
        let result = withUnsafeMutablePointer(to: &cpuLoad) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }

        if let prev = prevCPUInfo {
            let userDiff = Double(cpuLoad.cpu_ticks.0 &- prev.cpu_ticks.0)
            let sysDiff = Double(cpuLoad.cpu_ticks.1 &- prev.cpu_ticks.1)
            let idleDiff = Double(cpuLoad.cpu_ticks.2 &- prev.cpu_ticks.2)
            let niceDiff = Double(cpuLoad.cpu_ticks.3 &- prev.cpu_ticks.3)
            let total = userDiff + sysDiff + idleDiff + niceDiff
            if total > 0 {
                let busy = userDiff + sysDiff + niceDiff
                cpuPercent = max(0, min(100, Int((busy / total * 100.0).rounded())))
            }
        }
        prevCPUInfo = cpuLoad
    }

    private func sampleGPU() {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator") else { return }
        let status = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard status == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }

        var maxUtil: Int? = nil
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            var propsRef: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let props = propsRef?.takeRetainedValue() as? [String: Any],
               let perf = props["PerformanceStatistics"] as? [String: Any] {
                let deviceUtil = (perf["Device Utilization %"] as? NSNumber)?.intValue
                let rendererUtil = (perf["Renderer Utilization %"] as? NSNumber)?.intValue
                let candidate = deviceUtil ?? rendererUtil
                if let candidate {
                    maxUtil = max(maxUtil ?? 0, candidate)
                }
            }
        }

        if let maxUtil {
            gpuPercent = max(0, min(100, maxUtil))
        }
    }

    private func sampleMemory() {
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)

        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        var vmStats = vm_statistics64()
        let result = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }

        let active = UInt64(vmStats.active_count)
        let wired = UInt64(vmStats.wire_count)
        let compressed = UInt64(vmStats.compressor_page_count)
        let usedBytes = Double((active + wired + compressed) * UInt64(pageSize))
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)

        memoryUsedGB = usedBytes / 1_073_741_824.0
        memoryTotalGB = totalBytes / 1_073_741_824.0
        if totalBytes > 0 {
            memoryPercent = max(0, min(100, Int((usedBytes / totalBytes * 100.0).rounded())))
        }
    }

    func probeLatencies() async {
        async let gMs = measureLatency(urlString: "https://gemini.google.com/favicon.ico")
        async let cMs = measureLatency(urlString: "https://chatgpt.com/favicon.ico")
        let (g, c) = await (gMs, cMs)
        geminiLatencyMs = g
        codexLatencyMs = c
    }

    func probeLMStudio() async {
        let token = loadLMStudioToken()
        if let v1 = await fetchLMStudioAPIv1(token: token) {
            lmStudio = v1
            return
        }
        if let v0 = await fetchLMStudioV0(token: token) {
            lmStudio = v0
            return
        }
        lmStudio = LMStudioStatus(isOnline: false, needsAuth: false, loadedModels: [], latencyMs: nil, contextLength: nil)
    }

    private func makeLocalURL(path: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "localhost"
        comps.port = 1234
        comps.path = path
        return comps.url
    }

    // LM Studio REST API v1: GET /api/v1/models
    private func fetchLMStudioAPIv1(token: String?) async -> LMStudioStatus? {
        guard let url = makeLocalURL(path: "/api/v1/models") else { return nil }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let start = Date()
        do {
            let (data, resp) = try await Self.localSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return nil }
            let ms = max(1, Int((Date().timeIntervalSince(start) * 1000.0).rounded()))

            if http.statusCode == 401 || http.statusCode == 403 {
                return LMStudioStatus(isOnline: true, needsAuth: true, loadedModels: [], latencyMs: ms, contextLength: nil)
            }
            guard (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else {
                return nil
            }
            var loaded: [String] = []
            var ctxLen: Int? = nil

            for item in models {
                guard let instances = item["loaded_instances"] as? [[String: Any]], !instances.isEmpty else {
                    continue
                }
                let fallbackName = (item["key"] as? String)
                    ?? (item["display_name"] as? String)
                    ?? (item["id"] as? String)
                for inst in instances {
                    let id = (inst["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName
                    if let id, !loaded.contains(id) {
                        loaded.append(id)
                    }
                    if ctxLen == nil,
                       let cfg = inst["config"] as? [String: Any],
                       let c = cfg["context_length"] as? Int {
                        ctxLen = c
                    }
                }
            }
            return LMStudioStatus(isOnline: true, needsAuth: false, loadedModels: loaded, latencyMs: ms, contextLength: ctxLen)
        } catch {
            return nil
        }
    }

    private func fetchLMStudioV0(token: String?) async -> LMStudioStatus? {
        guard let url = makeLocalURL(path: "/api/v0/models") else { return nil }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let start = Date()
        do {
            let (data, resp) = try await Self.localSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return nil }
            let ms = max(1, Int((Date().timeIntervalSince(start) * 1000.0).rounded()))

            if http.statusCode == 401 || http.statusCode == 403 {
                return LMStudioStatus(isOnline: true, needsAuth: true, loadedModels: [], latencyMs: ms, contextLength: nil)
            }
            guard (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = json["data"] as? [[String: Any]] else {
                return nil
            }
            var loaded: [String] = []
            var ctxLen: Int? = nil
            for item in list {
                let state = (item["state"] as? String)?.lowercased() ?? ""
                guard state == "loaded" else { continue }
                if let id = item["id"] as? String, !id.isEmpty {
                    loaded.append(id)
                }
                if ctxLen == nil, let c = item["loaded_context_length"] as? Int {
                    ctxLen = c
                }
            }
            return LMStudioStatus(isOnline: true, needsAuth: false, loadedModels: loaded, latencyMs: ms, contextLength: ctxLen)
        } catch {
            return nil
        }
    }

    private func measureLatency(urlString: String) async -> Int? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.cachePolicy = .reloadIgnoringLocalCacheData

        let start = Date()
        do {
            let (_, resp) = try await Self.latencySession.data(for: req)
            guard resp is HTTPURLResponse else { return nil }
            let ms = Int((Date().timeIntervalSince(start) * 1000.0).rounded())
            return max(1, ms)
        } catch {
            return nil
        }
    }
}
