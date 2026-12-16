import Foundation

enum Scoring {
    static func clamp(_ value: Double, min lower: Double = 0, max upper: Double = 100) -> Double {
        Swift.max(lower, Swift.min(upper, value))
    }

    static func normalized(_ value: Double, from lower: Double, to upper: Double) -> Double {
        guard upper > lower else { return 0 }
        return clamp((value - lower) / (upper - lower), min: 0, max: 1)
    }

    /// A device-independent raw acoustic score. This is not dBA.
    /// It combines short-window energy, peak level, and transient sharpness.
    static func rawScore(features: AudioFeatures) -> Double {
        let rms = normalized(features.rmsDB, from: -62, to: -12)
        let peak = normalized(features.peakDB, from: -52, to: -3)
        let transient = normalized(features.transientDB, from: -62, to: -5)
        return clamp((rms * 0.45 + peak * 0.35 + transient * 0.20) * 100)
    }

    /// Compare the impact with the preceding room tone. Subtract powers,
    /// not dB values. Never use a negative residual as a measured key.
    static func keyScore(features: AudioFeatures, backgroundDB: Double,
                         impact: AudioFeatures, priorTransientDB: Double) -> Double? {
        guard backgroundDB.isFinite, priorTransientDB.isFinite,
              InputSignal.usable(peakDB: impact.peakDB),
              impact.peakDB < -0.1, impact.peakDB - backgroundDB >= 8,
              impact.transientDB - priorTransientDB >= 4 else { return nil }

        func residual(_ measured: Double, _ noise: Double) -> Double {
            let power = pow(10, measured / 10) - pow(10, noise / 10)
            return 10 * log10(max(1e-12, power))
        }
        let corrected = AudioFeatures(
            rmsDB: residual(features.rmsDB, backgroundDB),
            peakDB: residual(impact.peakDB, backgroundDB + 6),
            transientDB: residual(impact.transientDB, priorTransientDB),
            lowBandShare: features.lowBandShare, midBandShare: features.midBandShare,
            highBandShare: features.highBandShare, spectralCentroidHz: features.spectralCentroidHz
        )
        return rawScore(features: corrected)
    }

    /// Maps an acoustic raw score to a personal 0...100 typing-strength score.
    /// Calibration anchors: quiet≈25, normal≈50, loud≈80.
    static func personalScore(raw: Double, profile: KeyboardProfile?) -> Double {
        guard let profile else { return clamp(raw) }

        let q = profile.quietMedian
        let n = Swift.max(profile.normalMedian, q + 0.5)
        let l = Swift.max(profile.loudMedian, n + 0.5)

        if raw <= q {
            let floor = q - Swift.max(8, n - q)
            return interpolate(raw, floor, q, 0, 25)
        }
        if raw <= n {
            return interpolate(raw, q, n, 25, 50)
        }
        if raw <= l {
            return interpolate(raw, n, l, 50, 80)
        }
        let ceiling = l + Swift.max(8, l - n)
        return interpolate(raw, l, ceiling, 80, 100)
    }

    static func interpolate(_ x: Double, _ x0: Double, _ x1: Double, _ y0: Double, _ y1: Double) -> Double {
        guard x1 > x0 else { return clamp(y1) }
        let t = clamp((x - x0) / (x1 - x0), min: 0, max: 1)
        return y0 + (y1 - y0) * t
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }

}

/// Independent of the score: a genuine, quiet keystroke can still score zero.
struct InputSignal {
    private var started: TimeInterval?
    private var lastSignal: TimeInterval?
    private var lastBuffer: TimeInterval?

    mutating func start(at time: TimeInterval) {
        self = InputSignal()
        started = time
    }

    mutating func ingest(rmsDB: Double, at time: TimeInterval) {
        lastBuffer = time
        if rmsDB.isFinite && rmsDB > -85 { lastSignal = time }
    }

    func missing(at time: TimeInterval) -> Bool {
        guard let started else { return false }
        return time - (lastSignal ?? started) >= 3 || time - (lastBuffer ?? started) >= 3
    }

    static func usable(peakDB: Double) -> Bool {
        peakDB.isFinite && peakDB > -80
    }
}
