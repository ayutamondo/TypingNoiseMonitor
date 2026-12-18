import Foundation

struct AlertConfiguration: Codable, Equatable {
    var windowSeconds: TimeInterval = 10
    var loudScore: Double = 70
    var notificationCount: Int = 3
}

final class AlertEngine {
    struct Evaluation {
        let averageScore: Double
        let medianScore: Double
        let peakScore: Double
        let loudCount: Int
        let sampleCount: Int
    }

    private struct RecentSample {
        let timestamp: TimeInterval
        let score: Double
    }

    private var recent: [RecentSample] = []

    func reset() {
        recent.removeAll()
    }

    func ingest(score: Double, at now: TimeInterval, configuration: AlertConfiguration) -> Evaluation {
        recent.append(RecentSample(timestamp: now, score: score))
        let scores = recent.map(\.score)
        let average = scores.isEmpty ? 0 : scores.reduce(0, +) / Double(scores.count)
        let median = Scoring.median(scores) ?? 0
        let peak = scores.max() ?? 0
        let loudCount = scores.filter { $0 >= configuration.loudScore }.count

        return Evaluation(
            averageScore: average,
            medianScore: median,
            peakScore: peak,
            loudCount: loudCount,
            sampleCount: scores.count
        )
    }
}

/// Expire the oldest event even when the user stops typing.
@MainActor
final class LoudEventCounter {
    private let window: TimeInterval
    private let onChange: (Int) -> Void
    private var expirations: [Date] = []
    private var timer: Timer?

    init(window: TimeInterval = 600, onChange: @escaping (Int) -> Void) {
        self.window = window
        self.onChange = onChange
    }

    func record() -> Int {
        let now = Date()
        expirations.append(now.addingTimeInterval(window))
        refresh(at: now)
        return expirations.count
    }

    func reset() {
        expirations.removeAll()
        timer?.invalidate()
        timer = nil
        onChange(0)
    }

    private func refresh(at now: Date) {
        expirations.removeAll { $0 <= now }
        onChange(expirations.count)
        guard let next = expirations.first else { return }
        if let timer, timer.isValid, timer.fireDate == next { return }
        timer?.invalidate()
        let nextTimer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.refresh(at: Date()) }
        }
        timer = nextTimer
        RunLoop.main.add(nextTimer, forMode: .common)
    }
}
