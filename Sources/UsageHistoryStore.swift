import Foundation
import Combine

struct DailyUsageRecord: Codable, Identifiable {
    var id: String { date }
    let date: String                // "yyyy-MM-dd"
    var geminiDelta: Int            // Accumulated % drops today
    var codexDelta: Int
    var workbuddyDelta: Int
    var lastGeminiPct: Int?
    var lastCodexPct: Int?
    var lastWorkBuddyPct: Int?
    var samplesCount: Int

    var totalActivityScore: Int {
        geminiDelta + codexDelta + workbuddyDelta
    }
}

struct HeatmapDay: Identifiable {
    let id: String
    let dateString: String
    let shortLabel: String
    let score: Int
    let level: Int          // 0...4
    let isToday: Bool
}

@MainActor
final class UsageHistoryStore: ObservableObject {
    static let shared = UsageHistoryStore()

    @Published var days30: [HeatmapDay] = []
    @Published var activeDaysCount: Int = 0
    @Published var todayScore: Int = 0

    private var records: [String: DailyUsageRecord] = [:]

    private var historyFilePath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.config/aiquotabar/usage_history.json"
    }

    private static let dayFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        return fmt
    }()

    private static let shortFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "M/d"
        return fmt
    }()

    init() {
        load()
        rebuildGrid()
    }

    func recordSnapshot(geminiPct: Int?, codexPct: Int?, workbuddyPct: Int?) {
        guard geminiPct != nil || codexPct != nil || workbuddyPct != nil else { return }

        let todayKey = Self.dayFormatter.string(from: Date())
        var rec = records[todayKey] ?? DailyUsageRecord(
            date: todayKey,
            geminiDelta: 0,
            codexDelta: 0,
            workbuddyDelta: 0,
            lastGeminiPct: nil,
            lastCodexPct: nil,
            lastWorkBuddyPct: nil,
            samplesCount: 0
        )

        if let g = geminiPct {
            if let prev = rec.lastGeminiPct, g < prev {
                rec.geminiDelta += (prev - g)
            }
            rec.lastGeminiPct = g
        }
        if let c = codexPct {
            if let prev = rec.lastCodexPct, c < prev {
                rec.codexDelta += (prev - c)
            }
            rec.lastCodexPct = c
        }
        if let w = workbuddyPct {
            if let prev = rec.lastWorkBuddyPct, w < prev {
                rec.workbuddyDelta += (prev - w)
            }
            rec.lastWorkBuddyPct = w
        }

        rec.samplesCount += 1
        records[todayKey] = rec

        pruneOldRecords()
        save()
        rebuildGrid()
    }

    private func pruneOldRecords() {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -90, to: Date()) else { return }
        let cutoffKey = Self.dayFormatter.string(from: cutoff)
        records = records.filter { $0.key >= cutoffKey }
    }

    private func load() {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: historyFilePath)),
              let list = try? JSONDecoder().decode([DailyUsageRecord].self, from: data) else {
            return
        }
        var dict: [String: DailyUsageRecord] = [:]
        for item in list {
            dict[item.date] = item
        }
        records = dict
    }

    private func save() {
        let dir = (historyFilePath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let sorted = records.values.sorted { $0.date < $1.date }
        if let data = try? JSONEncoder().encode(sorted) {
            FileManager.default.createFile(atPath: historyFilePath, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }

    private func rebuildGrid() {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let todayKey = Self.dayFormatter.string(from: today)

        var list: [HeatmapDay] = []
        var active = 0

        for offset in stride(from: -29, through: 0, by: 1) {
            guard let date = cal.date(byAdding: .day, value: offset, to: today) else { continue }
            let key = Self.dayFormatter.string(from: date)
            let rec = records[key]
            let score = rec?.totalActivityScore ?? 0
            let hasSamples = (rec?.samplesCount ?? 0) > 0
            if score > 0 || hasSamples {
                active += 1
            }

            let level: Int
            if score >= 80 {
                level = 4
            } else if score >= 40 {
                level = 3
            } else if score >= 15 {
                level = 2
            } else if score > 0 || hasSamples {
                level = 1
            } else {
                level = 0
            }

            list.append(HeatmapDay(
                id: key,
                dateString: key,
                shortLabel: Self.shortFormatter.string(from: date),
                score: score,
                level: level,
                isToday: key == todayKey
            ))
        }

        days30 = list
        activeDaysCount = active
        todayScore = records[todayKey]?.totalActivityScore ?? 0
    }
}
