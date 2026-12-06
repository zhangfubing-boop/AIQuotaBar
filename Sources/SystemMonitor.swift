import Foundation
import Darwin
import Combine

@MainActor
final class SystemMonitor: ObservableObject {
    @Published var cpuPercent: Int = 0
    @Published var memoryUsedGB: Double = 0
    @Published var memoryTotalGB: Double = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
    @Published var memoryPercent: Int = 0

    private var prevCPUInfo: host_cpu_load_info?
    private var timer: Timer?

    init() {
        sample()
        start()
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sample()
            }
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func sample() {
        sampleCPU()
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
}
