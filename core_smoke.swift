import Foundation

@main
struct CoreSmoke {
    static func main() {
        var signal = InputSignal()
        signal.start(at: 0)
        precondition(!signal.missing(at: 2.9))
        precondition(signal.missing(at: 3))
        signal.ingest(rmsDB: -98, at: 4)
        precondition(signal.missing(at: 4))
        signal.ingest(rmsDB: -61, at: 5)
        precondition(!signal.missing(at: 5))
        precondition(signal.missing(at: 8))
        precondition(!InputSignal.usable(peakDB: -82))
        precondition(!InputSignal.usable(peakDB: .nan))
        precondition(InputSignal.usable(peakDB: -70))

        let features = AudioFeatures(
            rmsDB: -30, peakDB: -15, transientDB: -20,
            lowBandShare: 0.15, midBandShare: 0.35, highBandShare: 0.50,
            spectralCentroidHz: 3_800
        )
        let raw = Scoring.rawScore(features: features)
        precondition(raw > 0 && raw < 100)

        let profile = KeyboardProfile(
            deviceID: "test",
            displayName: "Test Keyboard",
            quietMedian: 25,
            normalMedian: 45,
            loudMedian: 70,
            ambientBaselineDB: -55,
            updatedAt: Date()
        )
        let quiet = Scoring.personalScore(raw: 25, profile: profile)
        let normal = Scoring.personalScore(raw: 45, profile: profile)
        let loud = Scoring.personalScore(raw: 70, profile: profile)
        precondition(abs(quiet - 25) < 0.001)
        precondition(abs(normal - 50) < 0.001)
        precondition(abs(loud - 80) < 0.001)

        let sampleRate = 1_000.0
        let keyOffset = 0.08
        let sampleCount = 300
        func quietSignal() -> [Float] {
            (0..<sampleCount).map { index in
                Float(index.isMultiple(of: 2) ? 0.001 : -0.001)
            }
        }
        func addKey(to signal: inout [Float], at index: Int) {
            for offset in 0..<24 where index + offset < signal.count {
                let decay = exp(-Double(offset) / 4)
                signal[index + offset] += Float((offset.isMultiple(of: 2) ? 1 : -1) * 0.7 * decay)
            }
        }

        var singleKey = quietSignal()
        addKey(to: &singleKey, at: 80)
        precondition(!AudioFeatureExtractor.containsSustainedInterference(
            samples: singleKey, sampleRate: sampleRate, keyOffset: keyOffset, ambientBaselineDB: -60
        ))

        // A startup baseline may be much quieter than the current room. The
        // local pre-key level must prevent steady ambient sound from rejecting
        // an otherwise normal key press.
        var raisedAmbient = (0..<sampleCount).map { index in
            Float(index.isMultiple(of: 2) ? 0.01 : -0.01)
        }
        addKey(to: &raisedAmbient, at: 80)
        precondition(!AudioFeatureExtractor.containsSustainedInterference(
            samples: raisedAmbient, sampleRate: sampleRate, keyOffset: keyOffset, ambientBaselineDB: -80
        ))

        var repeatedKeys = quietSignal()
        for index in stride(from: 80, through: 260, by: 60) {
            addKey(to: &repeatedKeys, at: index)
        }
        precondition(!AudioFeatureExtractor.containsSustainedInterference(
            samples: repeatedKeys, sampleRate: sampleRate, keyOffset: keyOffset, ambientBaselineDB: -60
        ))
        precondition(!AudioFeatureExtractor.containsSustainedInterference(
            samples: repeatedKeys, sampleRate: sampleRate, keyOffset: keyOffset, ambientBaselineDB: nil
        ))

        var sustainedNoise = quietSignal()
        addKey(to: &sustainedNoise, at: 80)
        for index in 90..<250 {
            sustainedNoise[index] += Float(0.18 * sin(Double(index) * 1.71))
        }
        precondition(AudioFeatureExtractor.containsSustainedInterference(
            samples: sustainedNoise, sampleRate: sampleRate, keyOffset: keyOffset, ambientBaselineDB: -60
        ))
        precondition(AudioFeatureExtractor.containsSustainedInterference(
            samples: sustainedNoise, sampleRate: sampleRate, keyOffset: keyOffset, ambientBaselineDB: nil
        ))

        let gate = AmbientNoiseGate()
        gate.configure(baselineDB: -55)
        _ = gate.ingest(levelDB: -40, at: 0)
        precondition(!gate.isPaused)
        _ = gate.ingest(levelDB: -40, at: 1.6)
        precondition(gate.isPaused)
        _ = gate.ingest(levelDB: -50, at: 2)
        _ = gate.ingest(levelDB: -50, at: 5.1)
        precondition(!gate.isPaused)

        let baseline = -57.42409299146947
        let loudScore = 70.0
        let stopLevel = AmbientNoisePolicy.stopLevel(forLoudScore: loudScore)
        let stopOffset = AmbientNoisePolicy.stopOffsetDB(forLoudScore: loudScore)
        let stopThreshold = baseline + stopOffset
        precondition(abs(stopLevel - 69) < 0.001)
        precondition(abs(AmbientNoisePolicy.displayLevel(
            ambientDB: stopThreshold,
            baselineDB: baseline
        ) - stopLevel) < 0.001)
        precondition(AmbientNoisePolicy.permitsMeasurement(
            ambientDB: stopThreshold - 0.001,
            stopThresholdDB: stopThreshold
        ))
        precondition(!AmbientNoisePolicy.permitsMeasurement(
            ambientDB: stopThreshold,
            stopThresholdDB: stopThreshold
        ))

        let steadyNoise = [Float](repeating: 0.03, count: 120)
        let steadyBackground = AudioFeatureExtractor.sustainedBackgroundDB(
            samples: steadyNoise,
            sampleRate: sampleRate
        )
        precondition(!AmbientNoisePolicy.permitsMeasurement(
            ambientDB: steadyBackground,
            stopThresholdDB: stopThreshold
        ))

        var previousKeyDecay = (0..<120).map { index in
            Float(index.isMultiple(of: 2) ? 0.001 : -0.001)
        }
        for index in 20..<40 {
            previousKeyDecay[index] += Float(index.isMultiple(of: 2) ? 0.08 : -0.08)
        }
        let backgroundAfterPreviousKey = AudioFeatureExtractor.sustainedBackgroundDB(
            samples: previousKeyDecay,
            sampleRate: sampleRate
        )
        precondition(AmbientNoisePolicy.permitsMeasurement(
            ambientDB: backgroundAfterPreviousKey,
            stopThresholdDB: stopThreshold
        ))

        // Loud samples captured from 09:30–10:00 on 2026-09-30. Build 63
        // accepted all 29; the per-keystroke ambient check must reject 14.
        let recordedLoudAmbientLevels = [
            -35.25373600756322, -44.11263988273086, -36.99968133801089,
            -34.3201507936793, -40.36006539174491, -32.67878757530663,
            -35.50854037972988, -37.417969606718586, -31.1795998203643,
            -35.019472184820266, -26.352798457049392, -26.22858033390998,
            -26.196114394588573, -41.709997239002746, -44.23120946762946,
            -33.29055015828424, -31.49929817816265, -36.01706251561668,
            -36.361401210785544, -50.350940903951724, -31.248451333076854,
            -34.04461672402433, -36.717760303913664, -35.81347150250622,
            -35.51553342958728, -28.067738127840236, -34.9223294976747,
            -36.30504025514267, -38.49095269742274
        ]
        let rejectedRegressionSamples = recordedLoudAmbientLevels.filter {
            !AmbientNoisePolicy.permitsMeasurement(
                ambientDB: $0,
                stopThresholdDB: stopThreshold
            )
        }
        precondition(recordedLoudAmbientLevels.count == 29)
        precondition(rejectedRegressionSamples.count == 14)

        print("Core smoke tests passed. raw=\(String(format: "%.1f", raw))")
    }
}
