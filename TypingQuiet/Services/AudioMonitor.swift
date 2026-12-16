import AppKit
import AVFoundation
import Foundation
import CoreAudio
import AudioToolbox

struct Microphone: Identifiable, Equatable {
    let id: String // Persistent device UID, unlike the transient AudioDeviceID.
    let device: AudioDeviceID
    let name: String

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var property = address(selector)
        var result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: result))
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &result) == noErr else { return nil }
        return result?.takeRetainedValue() as String?
    }

    static var defaultDevice: AudioDeviceID {
        var property = address(kAudioHardwarePropertyDefaultInputDevice)
        var result = AudioDeviceID(0)
        var size = UInt32(MemoryLayout.size(ofValue: result))
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, &result)
        return result
    }

    static func inputs() -> [Microphone] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var property = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.compactMap { device in
            var streams = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &bytes) == noErr, bytes > 0,
                  let uid = string(device, kAudioDevicePropertyDeviceUID),
                  let name = string(device, kAudioObjectPropertyName) else { return nil }
            return Microphone(id: uid, device: device, name: name)
        }
    }

    // Registered once for the lifetime of AppModel.shared.
    static func observeChanges(_ refresh: @escaping () -> Void) {
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var property = address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, .main) { _, _ in refresh() }
        }
    }
}


final class AudioMonitor {
    private struct Chunk {
        let startTime: TimeInterval
        let sampleRate: Double
        let samples: [Float]

        var endTime: TimeInterval {
            startTime + Double(samples.count) / sampleRate
        }
    }

    private var engine: AVAudioEngine?
    private(set) var session = UUID()
    private(set) var activeInput: Microphone?
    private var configurationObserver: NSObjectProtocol?
    var onConfigurationChange: (() -> Void)?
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

    func start(input microphone: Microphone) throws {
        guard !isRunning else { return }
        guard permissionState == .granted else {
            throw NSError(domain: "TypingQuiet.Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Microphone permission is not granted."])
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        // Bind only this engine's input AudioUnit. Never change the system default.
        var device = microphone.device
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard let unit = input.audioUnit,
              AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                   kAudioUnitScope_Global, 0, &device, size) == noErr else {
            throw NSError(domain: "TypingQuiet.Audio", code: 3, userInfo: [NSLocalizedDescriptionKey: "選択した入力に切り替えられません。"])
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "TypingQuiet.Audio", code: 2, userInfo: [NSLocalizedDescriptionKey: "No usable microphone input format."])
        }
        sampleRate = format.sampleRate

        let token = UUID()
        lock.lock()
        session = token
        lock.unlock()
        input.installTap(onBus: 0, bufferSize: 512, format: format) { [weak self] buffer, _ in
            self?.process(buffer, token: token)
        }
        engine.prepare()
        self.engine = engine
        do {
            try engine.start()
            guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                       kAudioUnitScope_Global, 0, &device, &size) == noErr,
                  device == microphone.device else {
                throw NSError(domain: "TypingQuiet.Audio", code: 4, userInfo: [NSLocalizedDescriptionKey: "使用中の入力を確認できません。"])
            }
            activeInput = microphone
            isRunning = true
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { [weak self] _ in
                guard let self, self.session == token else { return }
                self.onConfigurationChange?()
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        guard let engine else { return }
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        activeInput = nil
        self.engine = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        lock.lock()
        session = UUID()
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

    private func process(_ buffer: AVAudioPCMBuffer, token: UUID) {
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
        guard session == token else { lock.unlock(); return }
        chunks.append(chunk)
        let cutoff = end - historySeconds
        chunks.removeAll { $0.endTime < cutoff }
        lock.unlock()

        if let features = AudioFeatureExtractor.extract(samples: mono, sampleRate: sampleRate, includeSpectrum: false) {
            DispatchQueue.main.async { [weak self] in
                guard self?.session == token else { return }
                self?.onLevel?(features.rmsDB, end)
            }
        }
    }
}
