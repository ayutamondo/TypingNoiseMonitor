import Foundation

enum AnalysisReport {
    static func csv(samples: [TypingSample], loudScore: Double) -> String {
        let dateFormatter = ISO8601DateFormatter()
        let averageScore = samples.map(\.score).average
        let loudCount = samples.filter { $0.score >= loudScore }.count
        let intervals = samples.compactMap(\.intervalMilliseconds)
        let averageInterval = intervals.average
        let keysPerMinute = averageInterval > 0 ? 60_000 / averageInterval : 0
        let averageLow = samples.map(\.lowBandShare).average * 100
        let averageMid = samples.map(\.midBandShare).average * 100
        let averageHigh = samples.map(\.highBandShare).average * 100
        let averageCentroid = samples.map(\.spectralCentroidHz).average
        let averageTransient = samples.map { $0.transientDB - $0.rmsDB }.average

        var lines = [
            "# TypingNoiseMonitor analysis report",
            "# Generated at,\(dateFormatter.string(from: Date()))",
            "# Audio recordings, keystroke text, and key codes are not included.",
            "summary,value",
            "sample_count,\(samples.count)",
            "average_score,\(csvNumber(averageScore))",
            "loud_threshold,\(csvNumber(loudScore))",
            "loud_count,\(loudCount)",
            "average_interval_ms,\(csvNumber(averageInterval))",
            "estimated_keys_per_minute,\(csvNumber(keysPerMinute))",
            "low_band_share_percent,\(csvNumber(averageLow))",
            "mid_band_share_percent,\(csvNumber(averageMid))",
            "high_band_share_percent,\(csvNumber(averageHigh))",
            "spectral_centroid_hz,\(csvNumber(averageCentroid))",
            "transient_over_rms_db,\(csvNumber(averageTransient))",
            "",
            "timestamp,score,raw_score,rms_db,ambient_db,signal_over_ambient_db,peak_db,transient_db,low_band_percent,mid_band_percent,high_band_percent,spectral_centroid_hz,interval_ms"
        ]

        lines += samples.map { sample in
            [
                dateFormatter.string(from: sample.timestamp),
                csvNumber(sample.score),
                csvNumber(sample.rawScore),
                csvNumber(sample.rmsDB),
                csvNumber(sample.ambientDB ?? 0),
                csvNumber(sample.signalAboveAmbientDB ?? 0),
                csvNumber(sample.peakDB),
                csvNumber(sample.transientDB),
                csvNumber(sample.lowBandShare * 100),
                csvNumber(sample.midBandShare * 100),
                csvNumber(sample.highBandShare * 100),
                csvNumber(sample.spectralCentroidHz),
                csvNumber(sample.intervalMilliseconds ?? 0)
            ].joined(separator: ",")
        }
        return lines.joined(separator: "\n")
    }

    private static func csvNumber(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

private extension Array where Element == Double {
    var average: Double {
        guard !isEmpty else { return 0 }
        return reduce(0, +) / Double(count)
    }
}
