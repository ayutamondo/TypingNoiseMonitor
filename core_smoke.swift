import Foundation

@main
struct CoreSmoke {
    @MainActor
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

        let engine = AlertEngine()
        let config = AlertConfiguration()
        let first = engine.ingest(score: 70, at: 0, configuration: config)
        precondition(first.loudCount == 1)
        engine.reset()
        let afterReset = engine.ingest(score: 40, at: 1, configuration: config)
        precondition(afterReset.sampleCount == 1 && afterReset.loudCount == 0)

        var counts: [Int] = []
        let events = LoudEventCounter(window: 0.1) { counts.append($0) }
        precondition(events.record() == 1)
        precondition(events.record() == 2)
        events.reset()
        precondition(counts == [1, 2, 0])
        precondition(events.record() == 1)
        // No further keystroke should be required to clear the displayed count.
        let deadline = Date().addingTimeInterval(2)
        while counts.last != 0 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        precondition(counts == [1, 2, 0, 1, 0])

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
        precondition(AmbientNoisePolicy.displayLevel(ambientDB: -98) == 0)
        precondition(abs(AmbientNoisePolicy.displayLevel(ambientDB: -48.89) - 26.22) < 0.001)
        precondition(AmbientNoisePolicy.displayLevel(ambientDB: -37) == 50)
        precondition(AmbientNoisePolicy.displayLevel(ambientDB: -5) == 100)
        precondition(AmbientNoisePolicy.displayLevel(ambientDB: .nan) == 0)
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

        // Room changes while monitoring: quiet -> steady ambient sound -> quiet.
        let room = AmbientNoiseGate()
        room.configure(baselineDB: -68, stopOffsetDB: 20)
        for i in 0..<240 {
            let noise = i < 60 || i >= 160 ? -68.0 : -39.0 + 2 * sin(Double(i))
            room.ingest(levelDB: noise, at: Double(i) / 10)
            if i == 90 { precondition(room.isPaused) }
            if i == 159 { precondition(!room.isPaused && room.permitsMeasurement(ambientDB: -39)) }
        }
        precondition(abs((room.baselineDB ?? 0) + 68) < 1)
        for i in 240..<340 { room.ingest(levelDB: -8, at: Double(i) / 10) }
        precondition(room.isPaused)

        // Identical synthetic key impact in a quiet room and under a chord.
        func scenario(_ amplitude: Double, withKey: Bool) -> Double? {
            let rate = 48000.0
            var sound = [Float]()
            for i in 0..<19200 {
                let t = Double(i) / rate
                let ambientSound = sin(2 * .pi * 220 * t) + 0.6 * sin(2 * .pi * 660 * t)
                let dt = t - 0.2
                let key = withKey && dt >= 0 ? 0.16 * exp(-dt * 120) * sin(2 * .pi * 3600 * dt) : 0
                sound.append(Float(amplitude * ambientSound + key))
            }
            let bg = Array(sound[0..<5760])
            let impact = Array(sound[8160..<12720])
            let full = Array(sound[8160..<17760])
            let base = AudioFeatureExtractor.sustainedBackgroundDB(samples: bg, sampleRate: rate)!
            let prior = AudioFeatureExtractor.backgroundTransientDB(samples: bg, sampleRate: rate)!
            return Scoring.keyScore(features: AudioFeatureExtractor.extract(samples: full, sampleRate: rate)!,
                                    backgroundDB: base,
                                    impact: AudioFeatureExtractor.extract(samples: impact, sampleRate: rate)!,
                                    priorTransientDB: prior)
        }
        let quietKey = scenario(0.0005, withKey: true)!
        let ambientKey = scenario(0.02, withKey: true)!
        precondition(abs(quietKey - ambientKey) < 5)
        precondition(scenario(0.02, withKey: false) == nil)
        print("Quiet / ambient sound:", quietKey, ambientKey)
        print("Core smoke tests passed. raw=\(String(format: "%.1f", raw))")
    }
}
