import Foundation

enum AmbientNoisePolicy {
    static let minimumStopOffsetDB = 4.0
    static let maximumStopOffsetDB = 30.0

    static func stopLevel(forLoudScore loudScore: Double) -> Double {
        max(0, min(100, loudScore) - 1)
    }

    static func stopOffsetDB(forLoudScore loudScore: Double) -> Double {
        let range = maximumStopOffsetDB - minimumStopOffsetDB
        return minimumStopOffsetDB + stopLevel(forLoudScore: loudScore) / 100 * range
    }

    // Use the same fixed dBFS scale as the RMS term of the typing score.
    // A recording must look the same after recalibration or a microphone change.
    static func displayLevel(ambientDB: Double) -> Double {
        guard ambientDB.isFinite else { return 0 }
        return 100 * Scoring.normalized(ambientDB, from: -62, to: -12)
    }

    static func permitsMeasurement(ambientDB: Double?, stopThresholdDB: Double?) -> Bool {
        guard let ambientDB, ambientDB.isFinite,
              let stopThresholdDB, stopThresholdDB.isFinite else { return true }
        return ambientDB < stopThresholdDB
    }
}

/// Adapt to sustained room noise, but pause for overwhelming input or
/// sudden changes until the local background is usable again.
final class AmbientNoiseGate {
    private(set) var baselineDB: Double?
    private(set) var isPaused = false
    private var noisySince: TimeInterval?
    private var quietSince: TimeInterval?

    private var enterOffsetDB = 12.0
    private var observations: [(time: TimeInterval, db: Double)] = []
    private var lastAdaptation: TimeInterval?
    private var exitOffsetDB: Double { min(7, enterOffsetDB - 1) }
    private let enterDuration: TimeInterval = 1.5
    private let exitDuration: TimeInterval = 3.0

    var stopThresholdDB: Double? {
        baselineDB.map { min(-12, $0 + enterOffsetDB) }
    }

    func permitsMeasurement(ambientDB: Double?) -> Bool {
        AmbientNoisePolicy.permitsMeasurement(
            ambientDB: ambientDB,
            stopThresholdDB: stopThresholdDB
        )
    }

    func configure(baselineDB: Double?, stopOffsetDB: Double = 12) {
        self.baselineDB = baselineDB
        self.enterOffsetDB = stopOffsetDB
        resetState()
    }

    func reset() {
        baselineDB = nil
        resetState()
    }

    /// Returns true only when the paused/running state changed.
    @discardableResult
    func ingest(levelDB: Double, at timestamp: TimeInterval) -> Bool {
        guard baselineDB != nil, levelDB.isFinite, timestamp.isFinite else { return false }
        updateBackground(levelDB: levelDB, at: timestamp)
        guard let baselineDB, let stopThresholdDB else { return false }

        if !isPaused {
            if levelDB >= stopThresholdDB {
                noisySince = noisySince ?? timestamp
                if timestamp - (noisySince ?? timestamp) >= enterDuration {
                    isPaused = true
                    noisySince = nil
                    quietSince = nil
                    return true
                }
            } else {
                noisySince = nil
            }
        } else if levelDB <= min(-15, baselineDB + exitOffsetDB) {
            quietSince = quietSince ?? timestamp
            if timestamp - (quietSince ?? timestamp) >= exitDuration {
                isPaused = false
                quietSince = nil
                noisySince = nil
                return true
            }
        } else {
            quietSince = nil
        }
        return false
    }

    // Keep only level measurements, never audio. Take a lower quartile over
    // six seconds so a passing voice or a burst of keys cannot set the floor.
    private func updateBackground(levelDB: Double, at time: TimeInterval) {
        if let last = observations.last, time - last.time < 0.075 { return }
        observations.removeAll { time - $0.time > 6 }
        guard levelDB > -85 else { return }
        observations.append((time, levelDB))
        guard observations.count >= 20, let first = observations.first, time - first.time >= 4,
              time - (lastAdaptation ?? -10) >= 0.5 else { return }
        lastAdaptation = time
        let sorted = observations.map { $0.db }.sorted()
        let floor = sorted[(sorted.count - 1) / 4]
        // Do not adapt to an overloaded or near-silent input.
        baselineDB = min(-24, max(-78, floor))
    }

    private func resetState() {
        observations.removeAll(keepingCapacity: true)
        lastAdaptation = nil
        isPaused = false
        noisySince = nil
        quietSince = nil
    }
}
