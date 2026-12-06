import Foundation
import Darwin
import Combine

struct NetworkSample: Identifiable {
    let id = UUID()
    let downloadBps: Double
    let uploadBps: Double
}

@MainActor
final class NetworkMonitor: ObservableObject {
    @Published var downloadBytesPerSec: Double = 0
    @Published var uploadBytesPerSec: Double = 0
    // Smoothed values for steady, jitter-free menu bar display
    @Published var smoothedDownloadBps: Double = 0
    @Published var smoothedUploadBps: Double = 0
    @Published var activeInterface: String = "en0"
    @Published var history: [NetworkSample] = Array(repeating: NetworkSample(downloadBps: 0, uploadBps: 0), count: 48)

    private var lastCounters: [String: (rx: UInt32, tx: UInt32)] = [:]
    private var lastSampleTime: Date?
    private var timer: Timer?
    private var tickCount: Int = 0
    private var emaDl: Double = 0
    private var emaUl: Double = 0

    init() {
        _ = readInterfaceCounters()
        lastSampleTime = Date()
        start()
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sample()
            }
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func sample() {
        let now = Date()
        let elapsed = max(0.2, now.timeIntervalSince(lastSampleTime ?? now))
        lastSampleTime = now

        let current = readInterfaceCounters()
        var totalRxDelta: UInt64 = 0
        var totalTxDelta: UInt64 = 0
        var busiestName = activeInterface
        var busiestDelta: UInt64 = 0

        for (name, counts) in current {
            if let prev = lastCounters[name] {
                let rxDelta = UInt64(counts.rx &- prev.rx)
                let txDelta = UInt64(counts.tx &- prev.tx)
                totalRxDelta += rxDelta
                totalTxDelta += txDelta
                let combined = rxDelta + txDelta
                if combined > busiestDelta {
                    busiestDelta = combined
                    busiestName = name
                }
            }
        }

        lastCounters = current

        let dl = Double(totalRxDelta) / elapsed
        let ul = Double(totalTxDelta) / elapsed
        downloadBytesPerSec = dl
        uploadBytesPerSec = ul
        if busiestDelta > 0 {
            activeInterface = busiestName
        }

        // Exponential moving average smoothing (alpha = 0.35) to prevent wild spikes
        let alpha = 0.35
        emaDl = emaDl == 0 ? dl : (alpha * dl + (1.0 - alpha) * emaDl)
        emaUl = emaUl == 0 ? ul : (alpha * ul + (1.0 - alpha) * emaUl)

        // Update menu bar display every 2 seconds for rock-steady readability
        tickCount += 1
        if tickCount % 2 == 0 {
            smoothedDownloadBps = emaDl < 512 ? 0 : emaDl
            smoothedUploadBps = emaUl < 512 ? 0 : emaUl
        }

        history.append(NetworkSample(downloadBps: dl, uploadBps: ul))
        if history.count > 48 {
            history.removeFirst(history.count - 48)
        }
    }

    private func readInterfaceCounters() -> [String: (rx: UInt32, tx: UInt32)] {
        var result: [String: (rx: UInt32, tx: UInt32)] = [:]
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return result
        }
        defer { freeifaddrs(ifaddrPtr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               let namePtr = interface.ifa_name,
               let dataPtr = interface.ifa_data {
                let name = String(cString: namePtr)
                if name.hasPrefix("en") {
                    let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                    result[name] = (rx: data.ifi_ibytes, tx: data.ifi_obytes)
                }
            }
            ptr = interface.ifa_next
        }
        return result
    }

    /// Compact steady speed string (e.g. "0K", "3.5K", "12K", "4.8M")
    static func formatCompactSteadySpeed(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 512 {
            return "0K"
        } else if bytesPerSec < 1024 * 1024 {
            let kb = bytesPerSec / 1024.0
            if kb < 10.0 {
                return String(format: "%.1fK", kb)
            } else {
                return String(format: "%.0fK", min(999, kb))
            }
        } else if bytesPerSec < 1024 * 1024 * 1024 {
            let mb = bytesPerSec / (1024.0 * 1024.0)
            if mb < 10.0 {
                return String(format: "%.1fM", mb)
            } else {
                return String(format: "%.0fM", min(999, mb))
            }
        } else {
            let gb = bytesPerSec / (1024.0 * 1024.0 * 1024.0)
            return String(format: "%.1fG", min(99.9, gb))
        }
    }

    static func formatDetailedSpeed(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 {
            return String(format: "%.0f B/s", bytesPerSec)
        } else if bytesPerSec < 1024 * 1024 {
            return String(format: "%.1f KB/s", bytesPerSec / 1024.0)
        } else if bytesPerSec < 1024 * 1024 * 1024 {
            return String(format: "%.2f MB/s", bytesPerSec / (1024.0 * 1024.0))
        } else {
            return String(format: "%.2f GB/s", bytesPerSec / (1024.0 * 1024.0 * 1024.0))
        }
    }
}
