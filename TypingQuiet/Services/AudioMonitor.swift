import AppKit
import AVFoundation
import Foundation

final class AudioMonitor {
    private struct Chunk {
        let startTime: TimeInterval
        let sampleRate: Double
        let samples: [Float]

        var endTime: TimeInterval {
            startTime + Double(samples.count) / sampleRate
        }
    }

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var chunks: [Chunk] = []
    private let historySeconds: TimeInterval = 1.2
    private(set) var isRunning = false
    private(set) var sampleRate: Double = 44_100

    var onLevel: ((Double, TimeInterval) -> Void)?
    var onError: ((String) -> Void)?

    var permissionState: MicrophonePermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .unknown
        @unknown default: return .unknown
        }
    }

    func requestPermission(_ completion: @escaping (Bool) -> Void) {
        // A MenuBarExtra normally remains an inactive agent app. Make it active
        // before requesting TCC permission so macOS can present its alert.
        DispatchQueue.main.async {
            NSApplication.shared.activate(ignoringOtherApps: true)

            AVCaptureDevice.requestAccess(for: .audio) { granted in
                print("TypingQuiet microphone permission result: \(granted)")
                DispatchQueue.main.async { completion(granted) }
            }
        }
    }

    func start() throws {
        guard !isRunning else { return }
        guard permissionState == .granted else {
            throw NSError(domain: "TypingQuiet.Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Microphone permission is not granted."])
        }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "TypingQuiet.Audio", code: 2, userInfo: [NSLocalizedDescriptionKey: "No usable microphone input format."])
        }
        sampleRate = format.sampleRate

        input.installTap(onBus: 0, bufferSize: 512, format: format) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        lock.lock()
        chunks.removeAll()
        lock.unlock()
    }

    func samples(around timestamp: TimeInterval, before: TimeInterval = 0.03, after: TimeInterval = 0.17) -> [Float] {
        let rangeStart = timestamp - before
        let rangeEnd = timestamp + after

        lock.lock()
        let snapshot = chunks
        lock.unlock()

        var result: [Float] = []
        for chunk in snapshot where chunk.endTime >= rangeStart && chunk.startTime <= rangeEnd {
            let overlapStart = max(rangeStart, chunk.startTime)
            let overlapEnd = min(rangeEnd, chunk.endTime)
            guard overlapEnd > overlapStart else { continue }

            let startIndex = max(0, Int((overlapStart - chunk.startTime) * chunk.sampleRate))
            let endIndex = min(chunk.samples.count, Int(ceil((overlapEnd - chunk.startTime) * chunk.sampleRate)))
            if startIndex < endIndex {
                result.append(contentsOf: chunk.samples[startIndex..<endIndex])
            }
        }
        return result
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData else { return }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return }
        let channelCount = Int(buffer.format.channelCount)
        let sampleRate = buffer.format.sampleRate

        var mono = [Float](repeating: 0, count: frameCount)
        for channel in 0..<channelCount {
            let source = channelData[channel]
            for frame in 0..<frameCount {
                mono[frame] += source[frame] / Float(channelCount)
            }
        }

        let end = ProcessInfo.processInfo.systemUptime
        let start = end - Double(frameCount) / sampleRate
        let chunk = Chunk(startTime: start, sampleRate: sampleRate, samples: mono)

        lock.lock()
        chunks.append(chunk)
        let cutoff = end - historySeconds
        chunks.removeAll { $0.endTime < cutoff }
        lock.unlock()

        if let features = AudioFeatureExtractor.extract(samples: mono, sampleRate: sampleRate, includeSpectrum: false) {
            DispatchQueue.main.async { [weak self] in
                self?.onLevel?(features.rmsDB, end)
            }
        }
    }
}
