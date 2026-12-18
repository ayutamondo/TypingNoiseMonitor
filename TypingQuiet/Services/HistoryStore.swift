import Foundation

final class DailyStatisticsStore {
    private var statsByMinute: [Date: MinuteTypingStats] = [:]
    private var minuteKeysByDay: [Date: Set<Date>] = [:]
    private var lastSavedAt = Date.distantPast
    private let calendar = Calendar.current
    private let fileURL: URL

    init(base: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!) {
        let directory = base.appendingPathComponent("TypingQuiet", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("minute-stats.json")
        load()
        prune()
    }

    func ingest(score: Double, isLoud: Bool, at date: Date) {
        let minute = minuteStart(for: date)
        var stat = statsByMinute[minute] ?? MinuteTypingStats(
            minuteStart: minute,
            keystrokeCount: 0,
            scoreTotal: 0,
            minimumScore: nil,
            peakScore: 0,
            loudCount: 0
        )
        stat.keystrokeCount += 1
        stat.scoreTotal += score
        stat.minimumScore = min(stat.minimumScore ?? score, score)
        stat.peakScore = max(stat.peakScore, score)
        if isLoud { stat.loudCount += 1 }
        if statsByMinute[minute] == nil {
            minuteKeysByDay[calendar.startOfDay(for: minute), default: []].insert(minute)
        }
        statsByMinute[minute] = stat

        if Date().timeIntervalSince(lastSavedAt) >= 10 {
            flush()
        }
    }

    func stats(for date: Date) -> [MinuteTypingStats] {
        (minuteKeysByDay[calendar.startOfDay(for: date)] ?? [])
            .compactMap { statsByMinute[$0] }
            .sorted { $0.minuteStart < $1.minuteStart }
    }

    func stats(since startDate: Date) -> [MinuteTypingStats] {
        statsByMinute.values
            .filter { $0.minuteStart >= startDate }
            .sorted { $0.minuteStart < $1.minuteStart }
    }

    func flush() {
        prune()
        let values = statsByMinute.values.sorted { $0.minuteStart < $1.minuteStart }
        guard let data = try? JSONEncoder().encode(values) else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
            lastSavedAt = Date()
        } catch {
            // Statistics are best-effort; monitoring must continue even if persistence fails.
        }
    }

    func clear() {
        statsByMinute.removeAll()
        minuteKeysByDay.removeAll()
        lastSavedAt = Date.distantPast
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let values = try? JSONDecoder().decode([MinuteTypingStats].self, from: data) else { return }
        statsByMinute = Dictionary(uniqueKeysWithValues: values.map { ($0.minuteStart, $0) })
        for minute in statsByMinute.keys {
            minuteKeysByDay[calendar.startOfDay(for: minute), default: []].insert(minute)
        }
    }

    private func prune() {
        guard let cutoff = calendar.date(byAdding: .day, value: -90, to: Date()) else { return }
        let cutoffDay = calendar.startOfDay(for: cutoff)
        for day in Array(minuteKeysByDay.keys) where day <= cutoffDay {
            for minute in minuteKeysByDay[day] ?? [] where minute < cutoff {
                statsByMinute.removeValue(forKey: minute)
                minuteKeysByDay[day]?.remove(minute)
            }
            if minuteKeysByDay[day]?.isEmpty == true { minuteKeysByDay.removeValue(forKey: day) }
        }
    }

    private func minuteStart(for date: Date) -> Date {
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return calendar.date(from: components) ?? date
    }
}

/// Persists derived per-keystroke measurements only. It never writes audio,
/// input text, key codes, or keyboard identifiers to disk.
final class TypingHistoryStore {
    private let calendar = Calendar.current
    private let directory: URL
    private let dateFormatter: DateFormatter
    private var pending: [URL: [PersistedTypingSample]] = [:]
    private var flushTimer: Timer?

    init(base: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!) {
        directory = base.appendingPathComponent("TypingQuiet/history", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        dateFormatter = DateFormatter()
        dateFormatter.calendar = calendar
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        prune()
    }

    func ingest(_ sample: TypingSample) {
        let url = fileURL(for: sample.timestamp)
        pending[url, default: []].append(PersistedTypingSample(sample))

        if pending.values.reduce(0, { $0 + $1.count }) >= 25 {
            flush()
        } else if flushTimer == nil {
            flushTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
                self?.flush()
            }
        }
    }

    func samples(for date: Date) -> [TypingSample] {
        samples(from: fileURL(for: date))
    }

    func availableDates() -> [Date] {
        historyFileURLs()
            .compactMap { dateFormatter.date(from: $0.deletingPathExtension().lastPathComponent) }
            .sorted(by: >)
    }

    func clear() {
        flushTimer?.invalidate()
        flushTimer = nil
        pending.removeAll()
        for url in historyFileURLs() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func flush() {
        flushTimer?.invalidate()
        flushTimer = nil
        let batches = pending
        pending.removeAll()

        let encoder = JSONEncoder()
        for (url, records) in batches {
            let lines = records.compactMap { record -> Data? in
                guard let data = try? encoder.encode(record) else { return nil }
                return data + Data([0x0A])
            }
            guard !lines.isEmpty else { continue }
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { continue }
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                for line in lines { try handle.write(contentsOf: line) }
            } catch {
                // The in-memory dashboard must continue even if history cannot be saved.
            }
        }
        prune()
    }

    private func fileURL(for date: Date) -> URL {
        directory.appendingPathComponent("\(dateFormatter.string(from: date)).jsonl")
    }

    private func historyFileURLs() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ))?.filter { $0.pathExtension == "jsonl" } ?? []
    }

    private func samples(from url: URL) -> [TypingSample] {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            try? JSONDecoder()
                .decode(PersistedTypingSample.self, from: Data(line.utf8))
                .typingSample
        }
    }

    private func prune() {
        guard let cutoff = calendar.date(byAdding: .day, value: -90, to: Date()) else { return }
        for url in historyFileURLs() {
            let name = url.deletingPathExtension().lastPathComponent
            guard let date = dateFormatter.date(from: name), date < cutoff else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }
}

private struct PersistedTypingSample: Codable {
    let timestamp: Date
    let score: Double
    let rawScore: Double
    let rmsDB: Double
    let peakDB: Double
    let transientDB: Double
    let lowBandShare: Double
    let midBandShare: Double
    let highBandShare: Double
    let spectralCentroidHz: Double
    let ambientDB: Double?
    let intervalMilliseconds: Double?

    init(_ sample: TypingSample) {
        timestamp = sample.timestamp
        score = sample.score
        rawScore = sample.rawScore
        rmsDB = sample.rmsDB
        peakDB = sample.peakDB
        transientDB = sample.transientDB
        lowBandShare = sample.lowBandShare
        midBandShare = sample.midBandShare
        highBandShare = sample.highBandShare
        spectralCentroidHz = sample.spectralCentroidHz
        ambientDB = sample.ambientDB
        intervalMilliseconds = sample.intervalMilliseconds
    }

    var typingSample: TypingSample {
        TypingSample(
            timestamp: timestamp,
            deviceID: "",
            score: score,
            rawScore: rawScore,
            rmsDB: rmsDB,
            peakDB: peakDB,
            transientDB: transientDB,
            lowBandShare: lowBandShare,
            midBandShare: midBandShare,
            highBandShare: highBandShare,
            spectralCentroidHz: spectralCentroidHz,
            ambientDB: ambientDB,
            intervalMilliseconds: intervalMilliseconds
        )
    }
}
