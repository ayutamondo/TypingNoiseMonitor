import Foundation

enum AudioFeatureExtractor {
    // Immutable, lazily initialized coefficients shared across keystrokes.
    // Short windows retain the original calculation and require no cache growth.
    private static let spectrumSize = 256
    private static let hannWindow = (0..<spectrumSize).map { index in
        0.5 - 0.5 * cos(2 * Double.pi * Double(index) / Double(spectrumSize - 1))
    }
    private static let coefficients: [(real: [Double], imaginary: [Double])] = (0..<(spectrumSize / 2)).map { bin in
        let angles = (0..<spectrumSize).map { 2 * Double.pi * Double(bin * $0) / Double(spectrumSize) }
        return (angles.map { cos($0) }, angles.map { sin($0) })
    }

    static func extract(samples: [Float], sampleRate: Double = 44_100, includeSpectrum: Bool = true) -> AudioFeatures? {
        guard samples.count >= 8 else { return nil }

        var sumSquares = 0.0
        var peak = 0.0
        var maxDelta = 0.0
        var previous = Double(samples[0])

        var peakIndex = 0
        for (index, sample) in samples.enumerated() {
            let x = Double(sample)
            sumSquares += x * x
            if abs(x) > peak {
                peak = abs(x)
                peakIndex = index
            }
            maxDelta = max(maxDelta, abs(x - previous))
            previous = x
        }

        let rms = sqrt(sumSquares / Double(samples.count))
        let spectrum = includeSpectrum
            ? spectralSummary(samples: samples, peakIndex: peakIndex, sampleRate: sampleRate)
            : (lowBandShare: 0.0, midBandShare: 0.0, highBandShare: 0.0, centroidHz: 0.0)
        return AudioFeatures(
            rmsDB: dbFS(rms),
            peakDB: dbFS(peak),
            transientDB: dbFS(maxDelta),
            lowBandShare: spectrum.lowBandShare,
            midBandShare: spectrum.midBandShare,
            highBandShare: spectrum.highBandShare,
            spectralCentroidHz: spectrum.centroidHz
        )
    }

    /// Estimates the sustained background immediately before a key event.
    /// The lower quartile of 10 ms RMS frames ignores short decays from a
    /// preceding key while still tracking a background that fills the window.
    static func sustainedBackgroundDB(samples: [Float], sampleRate: Double) -> Double? {
        guard sampleRate > 0 else { return nil }
        let frameSampleCount = max(1, Int((sampleRate * 0.010).rounded()))
        guard samples.count >= frameSampleCount else { return nil }

        var frameLevels: [Double] = []
        frameLevels.reserveCapacity(samples.count / frameSampleCount)
        var start = 0
        while start + frameSampleCount <= samples.count {
            var sumSquares = 0.0
            for sample in samples[start..<(start + frameSampleCount)] {
                let value = Double(sample)
                sumSquares += value * value
            }
            frameLevels.append(dbFS(sqrt(sumSquares / Double(frameSampleCount))))
            start += frameSampleCount
        }

        guard !frameLevels.isEmpty else { return nil }
        frameLevels.sort()
        let index = Int(floor(Double(frameLevels.count - 1) * 0.25))
        return frameLevels[index]
    }

    /// Robust level of fast changes in ambient sound immediately before a key.
    /// The median ignores isolated transients left by the preceding key.
    static func backgroundTransientDB(samples: [Float], sampleRate: Double) -> Double? {
        let count = max(8, Int(sampleRate * 0.010))
        guard samples.count >= count * 3 else { return nil }
        var values: [Double] = []
        for start in stride(from: 0, through: samples.count - count, by: count) {
            var peak = 0.0
            for i in (start + 1)..<(start + count) {
                peak = max(peak, abs(Double(samples[i] - samples[i - 1])))
            }
            values.append(dbFS(peak))
        }
        return Scoring.median(values)
    }

    /// Detects sound that remains continuously loud after the short impact of
    /// a key press. Repeated keys normally leave quiet frames between impacts;
    /// coughs, sneezes, and similar interference tend to keep many adjacent
    /// frames above the room baseline.
    static func containsSustainedInterference(
        samples: [Float],
        sampleRate: Double,
        keyOffset: TimeInterval,
        ambientBaselineDB: Double?
    ) -> Bool {
        guard sampleRate > 0, keyOffset >= 0 else { return false }

        let frameSampleCount = max(1, Int((sampleRate * 0.010).rounded()))
        guard samples.count >= frameSampleCount else { return false }

        var frameLevels: [Double] = []
        frameLevels.reserveCapacity(samples.count / frameSampleCount)
        var start = 0
        while start + frameSampleCount <= samples.count {
            var sumSquares = 0.0
            for sample in samples[start..<(start + frameSampleCount)] {
                let value = Double(sample)
                sumSquares += value * value
            }
            frameLevels.append(dbFS(sqrt(sumSquares / Double(frameSampleCount))))
            start += frameSampleCount
        }

        let keyFrame = min(frameLevels.count, max(0, Int(keyOffset / 0.010)))
        let fallbackBaseline: Double? = {
            guard keyFrame > 0 else { return nil }
            let sorted = frameLevels[..<keyFrame].sorted()
            guard !sorted.isEmpty else { return nil }
            return sorted[Int(floor(Double(sorted.count - 1) * 0.25))]
        }()
        // Prefer the louder of the configured and immediately observed
        // baselines. A quiet startup calibration can otherwise become stale
        // when a fan or other steady room noise starts later, causing every
        // key press to look like sustained interference.
        let configuredBaseline = ambientBaselineDB.flatMap { $0.isFinite ? $0 : nil }
        guard let baseline = [configuredBaseline, fallbackBaseline].compactMap({ $0 }).max() else {
            return false
        }

        // Ignore the key's initial impact and inspect the following 170 ms.
        let inspectionStart = min(frameLevels.count, keyFrame + 5)
        let inspectionEnd = min(frameLevels.count, keyFrame + 22)
        guard inspectionStart < inspectionEnd else { return false }

        let activeThreshold = baseline + 12
        let requiredConsecutiveFrames = 8
        var consecutiveFrames = 0
        for level in frameLevels[inspectionStart..<inspectionEnd] {
            if level >= activeThreshold {
                consecutiveFrames += 1
                if consecutiveFrames >= requiredConsecutiveFrames {
                    return true
                }
            } else {
                consecutiveFrames = 0
            }
        }
        return false
    }

    private static func spectralSummary(samples: [Float], peakIndex: Int, sampleRate: Double) -> (lowBandShare: Double, midBandShare: Double, highBandShare: Double, centroidHz: Double) {
        // A 256-sample window around the strike is sufficient to characterize
        // broad bands while keeping the analysis light enough for every key.
        let count = min(256, samples.count)
        guard count >= 32, sampleRate > 0 else { return (0, 0, 0, 0) }

        let start = min(max(0, peakIndex - count / 2), samples.count - count)
        let window = (0..<count).map { offset -> Double in
            let phase = 2 * Double.pi * Double(offset) / Double(count - 1)
            let hann = count == spectrumSize ? hannWindow[offset] : 0.5 - 0.5 * cos(phase)
            return Double(samples[start + offset]) * hann
        }

        var lowEnergy = 0.0      // 80–400 Hz: body / desk resonance
        var midEnergy = 0.0      // 400–2,000 Hz: switch / case character
        var highEnergy = 0.0     // 2,000–8,000 Hz: sharp click / clack
        var totalEnergy = 0.0
        var weightedFrequency = 0.0

        for bin in 1..<(count / 2) {
            let frequency = Double(bin) * sampleRate / Double(count)
            guard frequency >= 80, frequency <= 8_000 else { continue }

            var real = 0.0
            var imaginary = 0.0
            if count == spectrumSize {
                let coefficient = coefficients[bin]
                for index in 0..<count {
                    real += window[index] * coefficient.real[index]
                    imaginary -= window[index] * coefficient.imaginary[index]
                }
            } else {
                for index in 0..<count {
                    let angle = 2 * Double.pi * Double(bin * index) / Double(count)
                    real += window[index] * cos(angle)
                    imaginary -= window[index] * sin(angle)
                }
            }
            let energy = real * real + imaginary * imaginary
            totalEnergy += energy
            weightedFrequency += frequency * energy

            switch frequency {
            case 80..<400: lowEnergy += energy
            case 400..<2_000: midEnergy += energy
            case 2_000...8_000: highEnergy += energy
            default: break
            }
        }

        guard totalEnergy > 0 else { return (0, 0, 0, 0) }
        return (
            lowEnergy / totalEnergy,
            midEnergy / totalEnergy,
            highEnergy / totalEnergy,
            weightedFrequency / totalEnergy
        )
    }

    private static func dbFS(_ value: Double) -> Double {
        let safe = max(value, 0.000_001)
        return 20 * log10(safe)
    }
}
