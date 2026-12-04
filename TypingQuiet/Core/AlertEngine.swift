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
        recent.removeAll { now - $0.timestamp > configuration.windowSeconds }

        recent.append(RecentSample(timestamp: now, score: score))
        recent.removeAll { now - $0.timestamp > configuration.windowSeconds }

        let scores = recent.map(\.score)
        let average = scores.isEmpty ? 0 : scores.reduce(0, +) / Double(scores.count)
        let median = Self.median(scores) ?? 0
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

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }
}
