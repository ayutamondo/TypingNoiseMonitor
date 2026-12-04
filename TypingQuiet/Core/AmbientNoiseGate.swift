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

    static func displayLevel(ambientDB: Double, baselineDB: Double) -> Double {
        let range = maximumStopOffsetDB - minimumStopOffsetDB
        let level = (ambientDB - baselineDB - minimumStopOffsetDB) / range * 100
        return min(100, max(0, level))
    }

    static func permitsMeasurement(ambientDB: Double?, stopThresholdDB: Double?) -> Bool {
        guard let ambientDB, ambientDB.isFinite,
              let stopThresholdDB, stopThresholdDB.isFinite else { return true }
        return ambientDB < stopThresholdDB
    }
}

/// Stops measurement only when the microphone has been continuously noisier
/// than the quiet-room baseline. This is deliberately independent from the
/// typing-strength score: a noisy room makes a measurement unknown, not Quiet.
final class AmbientNoiseGate {
    private(set) var baselineDB: Double?
    private(set) var isPaused = false
    private var noisySince: TimeInterval?
    private var quietSince: TimeInterval?

    private var enterOffsetDB = 12.0
    private let exitOffsetDB = 7.0
    private let enterDuration: TimeInterval = 1.5
    private let exitDuration: TimeInterval = 3.0

    var stopThresholdDB: Double? {
        baselineDB.map { $0 + enterOffsetDB }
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
        guard let baselineDB else { return false }

        if !isPaused {
            if levelDB >= baselineDB + enterOffsetDB {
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
        } else if levelDB <= baselineDB + exitOffsetDB {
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

    private func resetState() {
        isPaused = false
        noisySince = nil
        quietSince = nil
    }
}
