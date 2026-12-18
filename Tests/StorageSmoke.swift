import Foundation

@main
struct StorageSmoke {
    static func main() throws {
        let suite = "TypingNoiseMonitorTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }

        let legacy = #"{"global-keyboard":{"quietMedian":25,"normalMedian":45,"loudMedian":70,"ambientBaselineDB":-55}}"#
        defaults.set(Data(legacy.utf8), forKey: "keyboardProfiles.v1")
        precondition(AmbientBaselineStore.load(defaults: defaults) == -55)
        precondition(defaults.double(forKey: AmbientBaselineStore.key) == -55)
        defaults.set(-60.0, forKey: AmbientBaselineStore.key)
        precondition(AmbientBaselineStore.load(defaults: defaults) == -60)

        let now = Date()
        let history = TypingHistoryStore(base: root)
        let stats = DailyStatisticsStore(base: root)
        let app = root.appendingPathComponent("TypingQuiet")
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd"
        let file = app.appendingPathComponent("history/\(date.string(from: now)).jsonl")
        let timestamp = now.timeIntervalSinceReferenceDate
        let old = """
        {"timestamp":\(timestamp),"score":70,"rawScore":70,"rmsDB":-30,"peakDB":-15,"transientDB":-20,"lowBandShare":0.15,"midBandShare":0.35,"highBandShare":0.5,"spectralCentroidHz":3800,"typingConfidence":0.95}
        """
        try Data((old + "\n").utf8).write(to: file)
        let records = history.samples(for: now)
        precondition(records.count == 1 && records.first?.score == 70)
        let sample = records[0]
        let csv = AnalysisReport.csv(samples: records, loudScore: 70)
        precondition(csv.hasPrefix("# TypingNoiseMonitor analysis report"))
        precondition(csv.contains("loud_count,1\n") && !csv.contains("deviceID"))

        history.ingest(sample)
        history.flush()
        stats.ingest(score: 70, isLoud: true, at: now)
        stats.flush()
        precondition(TypingHistoryStore(base: root).samples(for: now).count == 2)
        precondition(DailyStatisticsStore(base: root).stats(for: now).first?.loudCount == 1)

        // A pending write must not recreate history after deletion.
        history.ingest(sample)
        history.clear()
        history.flush()
        stats.clear()
        precondition(TypingHistoryStore(base: root).availableDates().isEmpty)
        precondition(DailyStatisticsStore(base: root).stats(for: now).isEmpty)
        precondition(AmbientBaselineStore.load(defaults: defaults) == -60)
        print("Storage, migration, CSV and deletion tests passed")
    }
}
