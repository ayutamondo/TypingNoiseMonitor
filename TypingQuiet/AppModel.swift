import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MenuBarAudioLevel: ObservableObject {
    @Published private(set) var decibels: Double = -80

    func update(decibels: Double) {
        guard Int(self.decibels) != Int(decibels) else { return }
        self.decibels = decibels
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var monitoringEnabled = false
    private(set) var currentScore: Double = 0
    private(set) var recentAverage: Double = 0
    private(set) var recentLoudCount: Int = 0
    private(set) var recentPeak: Double = 0
    private(set) var recentMedian: Double = 0
    private(set) var todayStats: [MinuteTypingStats] = []
    private(set) var microphoneDB: Double = -80
    private(set) var latestTypingRMSDB: Double?
    @Published var keyboards: [KeyboardDeviceDescriptor] = []
    @Published var includedKeyboardIDs: Set<String> = []
    @Published var profiles: [String: KeyboardProfile] = [:]
    @Published var inputPermission: InputPermissionState = .unknown
    @Published var microphonePermission: MicrophonePermissionState = .unknown
    @Published var lastError: String?
    private(set) var recentSamples: [TypingSample] = []
    /// Recent derived measurements used by the horizontally scrollable chart.
    /// Publishing is throttled so fast typing does not redraw it per keystroke.
    @Published private(set) var chartSamples: [TypingSample] = []
    @Published var alertConfiguration: AlertConfiguration {
        didSet {
            Self.saveAlertConfiguration(alertConfiguration)
        }
    }
    @Published var characterImageURL: URL?
    @Published var characterMessage: String {
        didSet {
            UserDefaults.standard.set(characterMessage, forKey: Self.characterMessageKey)
        }
    }
    @Published private(set) var launchAtLoginEnabled = false
    @Published private(set) var loudWarningActive = false
    @Published private(set) var loudEventsInLastTenMinutes = 0
    @Published private(set) var isMeasurementPaused = false
    @Published private(set) var ambientBaselineAvailable = false
    @Published private(set) var isMeasuringAmbientBaseline = false
    @Published private(set) var ambientBaselineSecondsRemaining = 0
    @Published private(set) var historyRevision = 0

    @Published var calibrationDeviceID: String?
    @Published var calibrationStage: TypingLevel?
    @Published var calibrationSecondsRemaining: Int = 0
    @Published var calibrationAmbientSecondsRemaining: Int = 0
    @Published var calibrationProgressText: String = ""

    private let audioMonitor = AudioMonitor()
    @Published private(set) var microphones = Microphone.inputs()
    @Published private(set) var selectedUID = UserDefaults.standard.string(forKey: "inputUID") ?? ""
    @Published private(set) var defaultInput = Microphone.defaultDevice
    @Published private(set) var inputWarning: String?
    @Published private(set) var signalMissing = false
    let inputMeter = MenuBarAudioLevel()
    private var signal = InputSignal()
    private var needsFreshBaseline = false
    private var signalTimer: Timer?
    private var lastMeterUpdate: TimeInterval = 0
    private var restartInput: DispatchWorkItem?
    private var retriesRemaining = 3
    private var lastBufferTime: TimeInterval = 0

    // Setting the input device itself can emit AVAudioEngineConfigurationChange.
    // Recover only from a failed start or a stalled engine, never that notification alone.
    private func scheduleInputRetry() {
        guard retriesRemaining > 0, restartInput == nil, wantsMonitoring, !shouldResumeMonitoringAfterWake else { return }
        retriesRemaining -= 1
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.wantsMonitoring, !self.shouldResumeMonitoringAfterWake else { return }
            self.restartInput = nil
            self.refreshInputs(restart: true)
        }
        restartInput = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(3 - retriesRemaining), execute: item)
    }
    private var wantsMonitoring = false

    var selectedInput: Microphone? {
        microphones.first { selectedUID.isEmpty ? $0.device == defaultInput : $0.id == selectedUID }
    }

    func selectInput(_ uid: String) {
        guard uid != selectedUID else { return }
        retriesRemaining = 3
        selectedUID = uid
        UserDefaults.standard.set(uid, forKey: "inputUID")
        refreshInputs(restart: true)
    }

    private func refreshInputs(restart: Bool) {
        microphones = Microphone.inputs()
        defaultInput = Microphone.defaultDevice
        guard !shouldResumeMonitoringAfterWake else { return }
        guard restart || audioMonitor.activeInput != selectedInput else { return }
        let wasRunning = audioMonitor.isRunning
        let resume = wantsMonitoring
        if monitoringEnabled {
            cancelCalibration()
            stopMonitoring()
        }
        wantsMonitoring = resume
        inputWarning = nil
        guard selectedInput != nil else {
            inputWarning = "選択したマイクが接続されていません。入力を選び直してください。"
            if wasRunning { notifications.inputDisconnected() }
            return
        }
        if resume { startMonitoring(resetRetries: false) }
    }

    private func beginAudio() throws {
        guard let mic = selectedInput else {
            throw NSError(domain: "TypingQuiet.Audio", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "選択したマイクが見つかりません。入力を選び直してください。"])
        }
        restartInput?.cancel()
        restartInput = nil
        try audioMonitor.start(input: mic)
        inputWarning = nil
        if UserDefaults.standard.string(forKey: "baselineInputUID") != mic.id {
            ambientBaselineReferenceDB = nil
            UserDefaults.standard.removeObject(forKey: Self.ambientBaselineKey)
        }
        needsFreshBaseline = false
        lastBufferTime = ProcessInfo.processInfo.systemUptime
        signal.start(at: lastBufferTime)
        signalMissing = false
        signalTimer?.invalidate()
        signalTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.audioMonitor.isRunning else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let missing = self.signal.missing(at: now)
                if now - self.lastBufferTime >= 3 || !self.audioMonitor.engineRunning {
                    if self.retriesRemaining > 0 {
                        self.scheduleInputRetry()
                    } else if self.restartInput == nil {
                        self.stopMonitoring()
                        self.inputWarning = "入力が停止しました。マイクを確認して再接続してください。"
                    }
                    return
                }
                if missing && !self.signalMissing {
                    self.needsFreshBaseline = true
                    self.cancelAmbientBaselineMeasurement()
                    self.inputMeter.update(decibels: -120)
                }
                if self.signalMissing != missing { self.signalMissing = missing }
            }
        }
    }
    private let keyboardMonitor = KeyboardMonitor()
    private let alertEngine = AlertEngine()
    private let calibrationStore = CalibrationStore()
    private let notifications = NotificationManager()
    private let statisticsStore = DailyStatisticsStore()
    private let historyStore = TypingHistoryStore()
    private let ambientNoiseGate = AmbientNoiseGate()
    let menuBarAudioLevel = MenuBarAudioLevel()

    private var calibrationRawScores: [Double] = []
    private var calibrationAmbientLevels: [Double] = []
    private var calibrationAnchors: [TypingLevel: Double] = [:]
    private var calibrationTimer: Timer?
    private var loudWarningTimer: Timer?
    private var loudEventTimes: [TimeInterval] = []
    private var reportSamples: [TypingSample] = []
    private var shouldStartMonitoringAfterPermission = false
    private var shouldResumeMonitoringAfterWake = false
    private var wakeRestartWorkItem: DispatchWorkItem?
    private var chartUpdateTimer: Timer?
    private var lastChartUpdateTime: TimeInterval = 0
    private var allChartSamples: [TypingSample] = []
    private var chartDayStart = Calendar.current.startOfDay(for: Date())
    private var ambientBaselineReferenceDB: Double?
    private var ambientBaselineSamples: [Double] = []
    private var ambientBaselineMeasurementStartedAt: TimeInterval?
    private var lastMenuBarAudioLevelUpdateTime: TimeInterval = -.infinity

    private let chartUpdateInterval: TimeInterval = 2
    private let menuBarAudioLevelUpdateInterval: TimeInterval = 2
    private let chartSettlementDelay: TimeInterval = 0.15
    private let ambientBaselineMeasurementDuration: TimeInterval = 3

    private static let characterMessageKey = "characterMessage"
    private static let ambientBaselineKey = "ambientBaselineDB.v2"
    private static let alertConfigurationKey = "alertConfiguration.v1"
    private static let characterImageDirectoryName = "Character"

    private init() {
        alertConfiguration = Self.loadAlertConfiguration()
        characterMessage = UserDefaults.standard.string(forKey: Self.characterMessageKey) ?? "キーボードが少し元気です"
        // The discontinued experimental speech-profile feature stored only
        // aggregate values, but those values are no longer needed.
        UserDefaults.standard.removeObject(forKey: "soundClassificationProfiles.v1")
        characterImageURL = Self.savedCharacterImageURL
        profiles = calibrationStore.loadProfiles()
        if let storedBaseline = UserDefaults.standard.object(forKey: Self.ambientBaselineKey) as? Double,
           storedBaseline.isFinite {
            ambientBaselineReferenceDB = storedBaseline
        } else if let legacyBaseline = profiles["global-keyboard"]?.ambientBaselineDB,
                  legacyBaseline.isFinite {
            // Preserve the previously measured baseline while removing the
            // discontinued Quiet / Normal / Loud profile dependency.
            ambientBaselineReferenceDB = legacyBaseline
            UserDefaults.standard.set(legacyBaseline, forKey: Self.ambientBaselineKey)
        }
        todayStats = statisticsStore.stats(for: Date())
        allChartSamples = historyStore.samples(for: Date())
        // Keep a separate buffer so appending live samples does not trigger a
        // copy of the entire published snapshot through Array copy-on-write.
        chartSamples = allChartSamples.map { $0 }
        recentSamples = Array(allChartSamples.suffix(120))
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
        inputPermission = keyboardMonitor.permissionState
        microphonePermission = audioMonitor.permissionState

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.historyStore.flush()
                self?.statisticsStore.flush()
            }
        }

        // AVAudioEngine input taps and listen-only event taps can be invalidated
        // by macOS sleep. Keep the person's explicit monitoring choice, then
        // recreate both capture paths after audio devices have resumed.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.prepareForSleep()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resumeMonitoringAfterWake()
            }
        }

        NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resetChartForNewDay()
            }
        }

        keyboardMonitor.onDevicesChanged = { [weak self] devices in
            guard let self else { return }
            self.keyboards = devices

            var included = Set<String>()
            for device in devices {
                let seenKey = "keyboardPreferenceSeen.\(device.id)"
                let includedKey = "keyboardIncluded.\(device.id)"
                if UserDefaults.standard.object(forKey: seenKey) == nil || UserDefaults.standard.bool(forKey: includedKey) {
                    included.insert(device.id)
                }
            }
            self.includedKeyboardIDs = included
        }
        keyboardMonitor.onPermissionChanged = { [weak self] state in
            self?.inputPermission = state
        }
        keyboardMonitor.onKeyDown = { [weak self] event in
            self?.handleKeyDown(event)
        }

        audioMonitor.onLevel = { [weak self] db, timestamp in
            self?.handleMicrophoneLevel(db, at: timestamp)
        }
        audioMonitor.onError = { [weak self] message in
            self?.lastError = message
        }

        Microphone.observeChanges { [weak self] in self?.refreshInputs(restart: false) }
        keyboardMonitor.start()
        if inputPermission == .granted && microphonePermission == .granted {
            startMonitoring()
        }
    }

    var statusLevel: TypingLevel { TypingLevel.from(score: currentScore) }

    var effectiveCharacterMessage: String {
        let trimmedMessage = characterMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedMessage.isEmpty ? "キーボードが少し元気です" : trimmedMessage
    }

    var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
#if DEBUG
        return "\(version) (\(build)) Debug"
#else
        return "\(version) (\(build))"
#endif
    }

    var hasLoudTyping: Bool {
        loudWarningActive
    }

    var isReadyToMonitor: Bool {
        inputPermission == .granted && microphonePermission == .granted
    }

    /// The typing score is not meaningful while the ambient baseline is being
    /// prepared or while the noise gate has paused measurement.
    var isTypingMeasurementUnavailable: Bool {
        isMeasuringAmbientBaseline || isMeasurementPaused || signalMissing || inputWarning != nil
    }

    var ambientStopThresholdDB: Double? { ambientNoiseGate.stopThresholdDB }
    var ambientBaselineDB: Double? { ambientBaselineReferenceDB }
    var ambientStopLevel: Double {
        AmbientNoisePolicy.stopLevel(forLoudScore: alertConfiguration.loudScore)
    }

    private var ambientStopOffsetDB: Double {
        AmbientNoisePolicy.stopOffsetDB(forLoudScore: alertConfiguration.loudScore)
    }

    var typingToAmbientDifferenceDB: Double? {
        guard let latestTypingRMSDB else { return nil }
        return latestTypingRMSDB - microphoneDB
    }

    func setLoudScore(_ value: Double) {
        alertConfiguration.loudScore = min(100, max(0, value))
        configureAmbientNoiseGate()
    }

    func remeasureAmbientBaseline() {
        UserDefaults.standard.removeObject(forKey: Self.ambientBaselineKey)
        ambientBaselineReferenceDB = nil
        configureAmbientNoiseGate()
        if monitoringEnabled {
            beginAmbientBaselineMeasurement()
        }
    }

    var todayAverage: Double {
        let totalCount = todayStats.reduce(0) { $0 + $1.keystrokeCount }
        guard totalCount > 0 else { return 0 }
        let totalScore = todayStats.reduce(0.0) { $0 + $1.scoreTotal }
        return totalScore / Double(totalCount)
    }

    var todayPeak: Double { todayStats.map(\.peakScore).max() ?? 0 }
    var todayMinimum: Double? { todayStats.compactMap(\.minimumScore).min() }
    var todayLoudCount: Int { todayStats.reduce(0) { $0 + $1.loudCount } }
    var todayKeystrokeCount: Int { todayStats.reduce(0) { $0 + $1.keystrokeCount } }

    /// Event-tap fallback events cannot be attributed to a physical HID device.
    /// Use one shared calibration target so device detection is never required.
    var calibrationDevices: [KeyboardDeviceDescriptor] {
        return [KeyboardDeviceDescriptor(
            id: "global-keyboard",
            productName: "このMacのキーボード",
            manufacturer: nil,
            transport: nil,
            vendorID: nil,
            productID: nil,
            locationID: nil,
            serialNumber: nil
        )]
    }

    func statistics(since startDate: Date) -> [MinuteTypingStats] {
        statisticsStore.stats(since: startDate)
    }

    func typingHistory(for date: Date) -> [TypingSample] {
        historyStore.samples(for: date)
    }

    var typingHistoryDates: [Date] {
        historyStore.availableDates()
    }

    func clearTypingHistory() {
        chartUpdateTimer?.invalidate()
        chartUpdateTimer = nil
        historyStore.clear()
        statisticsStore.clear()
        allChartSamples.removeAll()
        chartSamples.removeAll()
        recentSamples.removeAll()
        reportSamples.removeAll()
        todayStats.removeAll()
        recentAverage = 0
        recentMedian = 0
        recentPeak = 0
        recentLoudCount = 0
        historyRevision += 1
    }

    func refreshPermissions() {
        refreshPermissionStates()
        if isReadyToMonitor, !monitoringEnabled {
            startMonitoring()
        } else {
            startMonitoringAfterPermissionIfReady()
        }
    }

    private func refreshPermissionStates() {
        inputPermission = keyboardMonitor.permissionState
        microphonePermission = audioMonitor.permissionState
        keyboardMonitor.refreshDevices()
    }

    func requestInputMonitoring() {
        shouldStartMonitoringAfterPermission = true
        keyboardMonitor.requestInputMonitoringAccess()
        refreshPermissions()
    }

    func requestMicrophone() {
        shouldStartMonitoringAfterPermission = true
        audioMonitor.requestPermission { [weak self] granted in
            guard let self else { return }
            self.refreshPermissions()
            if granted {
                self.lastError = nil
            } else {
                self.lastError = "マイクへのアクセスが許可されませんでした。システム設定で TypingQuiet を有効にしてください。"
            }
        }
    }

    func requestNotifications() {
        notifications.requestAuthorization()
    }

    func chooseCharacterImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }
        do {
            let fileManager = FileManager.default
            let directoryURL = Self.characterImageDirectoryURL
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            for fileURL in try fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) {
                try fileManager.removeItem(at: fileURL)
            }
            let destinationURL = directoryURL.appendingPathComponent("character-image")
                .appendingPathExtension(sourceURL.pathExtension.lowercased())
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
            characterImageURL = destinationURL
            lastError = nil
        } catch {
            lastError = "画像を保存できませんでした: \(error.localizedDescription)"
        }
    }

    func clearCharacterImage() {
        try? FileManager.default.removeItem(at: Self.characterImageDirectoryURL)
        characterImageURL = nil
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
            lastError = nil
        } catch {
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
            lastError = "ログイン時起動を変更できませんでした。アプリを /Applications に移動してから、もう一度実行してください。"
        }
    }

    func exportAnalysisReport() {
        guard !reportSamples.isEmpty else {
            lastError = "レポートに書き出せる打鍵データがありません。監視を開始してから実行してください。"
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "TypingNoiseMonitor-analysis-\(Self.reportDateFormatter.string(from: Date())).csv"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let data = makeAnalysisReport().data(using: .utf8) else {
                throw CocoaError(.fileWriteInapplicableStringEncoding)
            }
            try data.write(to: url, options: .atomic)
            lastError = nil
        } catch {
            lastError = "レポートを書き出せませんでした: \(error.localizedDescription)"
        }
    }

    func openInputMonitoringSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") else { return }
        NSWorkspace.shared.open(url)
    }

    func openMicrophoneSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        NSWorkspace.shared.open(url)
    }

    func startMonitoring(resetRetries: Bool = true) {
        if resetRetries { retriesRemaining = 3 }
        refreshPermissionStates()
        guard inputPermission == .granted else {
            lastError = "入力監視の許可が必要です。"
            return
        }
        guard microphonePermission == .granted else {
            lastError = "マイクの許可が必要です。"
            return
        }
        wantsMonitoring = true
        guard !audioMonitor.isRunning else { return }
        do {
            try beginAudio()
            if !monitoringEnabled {
                reportSamples.removeAll()
            }
            monitoringEnabled = true
            configureAmbientNoiseGate()
            beginAmbientBaselineMeasurementIfNeeded()
            lastError = nil
            requestNotifications()
        } catch {
            inputWarning = error.localizedDescription
            monitoringEnabled = false
            if selectedInput != nil { scheduleInputRetry() }
        }
    }

    private func startMonitoringAfterPermissionIfReady() {
        guard shouldStartMonitoringAfterPermission, isReadyToMonitor else { return }
        shouldStartMonitoringAfterPermission = false
        startMonitoring()
    }

    func stopMonitoring() {
        wantsMonitoring = false
        restartInput?.cancel()
        restartInput = nil
        signalTimer?.invalidate()
        signalMissing = false
        currentScore = 0
        inputMeter.update(decibels: -100)
        shouldResumeMonitoringAfterWake = false
        wakeRestartWorkItem?.cancel()
        wakeRestartWorkItem = nil
        audioMonitor.stop()
        monitoringEnabled = false
        alertEngine.reset()
        loudWarningTimer?.invalidate()
        loudWarningTimer = nil
        loudWarningActive = false
        loudEventTimes.removeAll()
        loudEventsInLastTenMinutes = 0
        cancelAmbientBaselineMeasurement()
        ambientNoiseGate.reset()
        isMeasurementPaused = false
        ambientBaselineAvailable = ambientBaselineReferenceDB != nil
        statisticsStore.flush()
    }

    private func prepareForSleep() {
        shouldResumeMonitoringAfterWake = monitoringEnabled
        guard shouldResumeMonitoringAfterWake else { return }

        // Stop explicitly while the system is still awake so start() after wake
        // never sees a stale `isRunning` flag or an invalid input tap.
        cancelAmbientBaselineMeasurement()
        audioMonitor.stop()
        keyboardMonitor.stop()
    }

    private func resumeMonitoringAfterWake() {
        guard shouldResumeMonitoringAfterWake else { return }
        wakeRestartWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.shouldResumeMonitoringAfterWake, self.monitoringEnabled else { return }

            self.shouldResumeMonitoringAfterWake = false
            self.microphones = Microphone.inputs()
            self.defaultInput = Microphone.defaultDevice
            self.inputPermission = self.keyboardMonitor.permissionState
            self.microphonePermission = self.audioMonitor.permissionState
            guard self.isReadyToMonitor else {
                self.monitoringEnabled = false
                self.lastError = "スリープ復帰後に必要な権限を確認できませんでした。"
                return
            }

            self.keyboardMonitor.start()
            self.keyboardMonitor.refreshDevices()
            do {
                try self.beginAudio()
                self.configureAmbientNoiseGate()
                self.beginAmbientBaselineMeasurementIfNeeded()
                self.lastError = nil
            } catch {
                self.monitoringEnabled = false
                self.inputWarning = "スリープ復帰後にマイク監視を再開できませんでした: \(error.localizedDescription)"
            }
        }
        wakeRestartWorkItem = workItem
        // Give Core Audio and Bluetooth devices a moment to become available.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: workItem)
    }

    func setKeyboardIncluded(_ deviceID: String, included: Bool) {
        UserDefaults.standard.set(true, forKey: "keyboardPreferenceSeen.\(deviceID)")
        UserDefaults.standard.set(included, forKey: "keyboardIncluded.\(deviceID)")
        if included { includedKeyboardIDs.insert(deviceID) }
        else { includedKeyboardIDs.remove(deviceID) }
    }

    func startCalibration(deviceID: String, stage: TypingLevel, seconds: Int = 8) {
        calibrationTimer?.invalidate()
        if let existingDeviceID = calibrationDeviceID, existingDeviceID != deviceID {
            calibrationAnchors.removeAll()
        }
        calibrationDeviceID = deviceID
        calibrationStage = stage
        calibrationRawScores = []
        calibrationSecondsRemaining = seconds
        calibrationAmbientSecondsRemaining = stage == .quiet ? 3 : 0
        if stage == .quiet {
            calibrationAmbientLevels = []
            calibrationProgressText = "周囲の音を計測中です。まだ打鍵しないでください"
        } else {
            calibrationProgressText = "\(stage.rawValue) の打鍵を計測中"
        }

        if !monitoringEnabled { startMonitoring() }
        guard monitoringEnabled else { return }

        calibrationTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                if self.calibrationAmbientSecondsRemaining > 0 {
                    self.calibrationAmbientSecondsRemaining -= 1
                    if self.calibrationAmbientSecondsRemaining == 0 {
                        self.calibrationProgressText = "Quiet の打鍵を計測中"
                    }
                    return
                }
                self.calibrationSecondsRemaining -= 1
                if self.calibrationSecondsRemaining <= 0 {
                    timer.invalidate()
                    self.finishCalibrationStage()
                }
            }
        }
    }

    func cancelCalibration() {
        calibrationTimer?.invalidate()
        calibrationTimer = nil
        calibrationDeviceID = nil
        calibrationStage = nil
        calibrationRawScores = []
        calibrationAmbientLevels = []
        calibrationAmbientSecondsRemaining = 0
        calibrationProgressText = ""
    }

    func resetCalibration(deviceID: String) {
        calibrationStore.remove(deviceID: deviceID)
        profiles.removeValue(forKey: deviceID)
        configureAmbientNoiseGate()
    }

    func quit() {
        historyStore.flush()
        statisticsStore.flush()
        NSApplication.shared.terminate(nil)
    }

    private func handleKeyDown(_ event: KeystrokeEvent) {
        guard monitoringEnabled, audioMonitor.isRunning, !isTypingMeasurementUnavailable else { return }
        // A CGEvent tap cannot identify the originating physical keyboard.
        // Accept its generic event when direct HID enumeration is unavailable.
        guard includedKeyboardIDs.isEmpty || includedKeyboardIDs.contains(event.deviceID) else { return }

        // Wait until both the scoring window and the longer interference-check
        // window have arrived in the audio ring buffer.
        let session = audioMonitor.session
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in
            guard let self else { return }
            guard self.audioMonitor.session == session, self.monitoringEnabled, !self.isTypingMeasurementUnavailable else { return }
            let samples = self.audioMonitor.samples(around: event.timestamp)
            // Use a short window ending before the key event as the local
            // background reference. This gives the chart a per-keystroke
            // signal-over-ambient value without recording any audio.
            let ambientSamples = self.audioMonitor.samples(
                around: event.timestamp - 0.13,
                before: 0.07,
                after: 0.05
            )
            let ambientDB = AudioFeatureExtractor.sustainedBackgroundDB(
                samples: ambientSamples,
                sampleRate: self.audioMonitor.sampleRate
            )
            guard self.ambientNoiseGate.permitsMeasurement(ambientDB: ambientDB) else {
                return
            }
            let interferenceSamples = self.audioMonitor.samples(
                around: event.timestamp,
                before: 0.08,
                after: 0.22
            )
            if AudioFeatureExtractor.containsSustainedInterference(
                samples: interferenceSamples,
                sampleRate: self.audioMonitor.sampleRate,
                keyOffset: 0.08,
                // Use the sound immediately before this key. The startup
                // baseline is only a fallback when that window is unavailable.
                ambientBaselineDB: ambientDB ?? self.ambientBaselineReferenceDB
            ) {
                return
            }
            guard let features = AudioFeatureExtractor.extract(
                samples: samples,
                sampleRate: self.audioMonitor.sampleRate
            ) else { return }
            // Exclude unrelated beats later in the 200 ms analysis window.
            let impactSamples = self.audioMonitor.samples(around: event.timestamp, before: 0.03, after: 0.065)
            let rate = self.audioMonitor.sampleRate
            guard let ambientDB,
                  let prior = AudioFeatureExtractor.backgroundTransientDB(samples: ambientSamples, sampleRate: rate),
                  let impact = AudioFeatureExtractor.extract(samples: impactSamples, sampleRate: rate, includeSpectrum: false),
                  let raw = Scoring.keyScore(features: features, backgroundDB: ambientDB, impact: impact,
                                             priorTransientDB: prior) else { return }
            let score = Scoring.clamp(raw)
            self.record(
                score: score,
                raw: raw,
                features: features,
                ambientDB: ambientDB,
                deviceID: event.deviceID
            )
        }
    }

    private func record(
        score: Double,
        raw: Double,
        features: AudioFeatures,
        ambientDB: Double?,
        deviceID: String
    ) {
        let timestamp = Date()
        let intervalMilliseconds = reportSamples.last.map {
            timestamp.timeIntervalSince($0.timestamp) * 1_000
        }
        let sample = TypingSample(
            timestamp: timestamp,
            deviceID: deviceID,
            score: score,
            rawScore: raw,
            rmsDB: features.rmsDB,
            peakDB: features.peakDB,
            transientDB: features.transientDB,
            lowBandShare: features.lowBandShare,
            midBandShare: features.midBandShare,
            highBandShare: features.highBandShare,
            spectralCentroidHz: features.spectralCentroidHz,
            ambientDB: ambientDB,
            intervalMilliseconds: intervalMilliseconds
        )
        resetChartIfDayChanged(at: sample.timestamp)
        recentSamples.append(sample)
        if recentSamples.count > 120 { recentSamples.removeFirst(recentSamples.count - 120) }
        allChartSamples.append(sample)
        scheduleChartUpdate()
        reportSamples.append(sample)
        if reportSamples.count > 10_000 { reportSamples.removeFirst(reportSamples.count - 10_000) }
        historyStore.ingest(sample)
        currentScore = score
        latestTypingRMSDB = features.rmsDB

        if calibrationDeviceID == deviceID, calibrationStage != nil {
            // The first Quiet-calibration phase is intentionally silent and
            // contributes only to the ambient baseline, never to key strength.
            if calibrationAmbientSecondsRemaining == 0 {
                calibrationRawScores.append(raw)
            }
            return
        }

        if score >= alertConfiguration.loudScore {
            showLoudWarningForOneMinute()
            recordLoudEvent(at: ProcessInfo.processInfo.systemUptime)
        }

        let evaluation = alertEngine.ingest(
            score: score,
            at: ProcessInfo.processInfo.systemUptime,
            configuration: alertConfiguration
        )
        recentAverage = evaluation.averageScore
        recentMedian = evaluation.medianScore
        recentPeak = evaluation.peakScore
        recentLoudCount = evaluation.loudCount

        statisticsStore.ingest(
            score: score,
            isLoud: score >= alertConfiguration.loudScore,
            at: sample.timestamp
        )
        todayStats = statisticsStore.stats(for: sample.timestamp)
    }

    private func handleMicrophoneLevel(_ db: Double, at timestamp: TimeInterval) {
        lastBufferTime = timestamp
        signal.ingest(rmsDB: db, at: timestamp)
        if needsFreshBaseline && !signal.missing(at: timestamp) {
            needsFreshBaseline = false
            signalMissing = false
            remeasureAmbientBaseline()
        }
        if timestamp - lastMeterUpdate >= 0.1 {
            inputMeter.update(decibels: db)
            lastMeterUpdate = timestamp
        }
        microphoneDB = db
        if timestamp - lastMenuBarAudioLevelUpdateTime >= menuBarAudioLevelUpdateInterval {
            lastMenuBarAudioLevelUpdateTime = timestamp
            menuBarAudioLevel.update(decibels: db)
        }

        if calibrationAmbientSecondsRemaining > 0 {
            calibrationAmbientLevels.append(db)
            return
        }
        // Calibration must not be interrupted by a previously saved baseline.
        // Its dedicated quiet phase is what establishes the next baseline.
        guard calibrationStage == nil else { return }
        guard monitoringEnabled else { return }

        if isMeasuringAmbientBaseline {
            ingestAmbientBaselineLevel(db, at: timestamp)
            return
        }

        if ambientNoiseGate.ingest(levelDB: db, at: timestamp) {
            isMeasurementPaused = ambientNoiseGate.isPaused
            if isMeasurementPaused {
                alertEngine.reset()
                loudWarningTimer?.invalidate()
                loudWarningTimer = nil
                loudWarningActive = false
            }
        }
    }

    private func configureAmbientNoiseGate() {
        let baseline = ambientBaselineReferenceDB
        ambientNoiseGate.configure(baselineDB: baseline, stopOffsetDB: ambientStopOffsetDB)
        ambientBaselineAvailable = baseline != nil
        isMeasurementPaused = false
    }

    private func beginAmbientBaselineMeasurementIfNeeded() {
        guard ambientBaselineReferenceDB == nil else { return }
        beginAmbientBaselineMeasurement()
    }

    private func beginAmbientBaselineMeasurement() {
        guard monitoringEnabled, !isMeasuringAmbientBaseline else { return }
        ambientBaselineSamples.removeAll(keepingCapacity: true)
        ambientBaselineMeasurementStartedAt = nil
        ambientBaselineSecondsRemaining = Int(ambientBaselineMeasurementDuration)
        isMeasuringAmbientBaseline = true
        isMeasurementPaused = false
        ambientNoiseGate.configure(baselineDB: nil, stopOffsetDB: ambientStopOffsetDB)
    }

    private func cancelAmbientBaselineMeasurement() {
        isMeasuringAmbientBaseline = false
        ambientBaselineSecondsRemaining = 0
        ambientBaselineSamples.removeAll(keepingCapacity: true)
        ambientBaselineMeasurementStartedAt = nil
    }

    private func ingestAmbientBaselineLevel(_ db: Double, at timestamp: TimeInterval) {
        guard db.isFinite else { return }
        let startedAt = ambientBaselineMeasurementStartedAt ?? timestamp
        ambientBaselineMeasurementStartedAt = startedAt
        ambientBaselineSamples.append(db)

        let elapsed = max(0, timestamp - startedAt)
        ambientBaselineSecondsRemaining = max(0, Int(ceil(ambientBaselineMeasurementDuration - elapsed)))
        guard elapsed >= ambientBaselineMeasurementDuration, !ambientBaselineSamples.isEmpty else { return }

        // A lower quartile is less likely than an average to learn a voice or
        // an accidental keystroke as the room's normal noise floor.
        let sortedLevels = ambientBaselineSamples.sorted()
        let index = Int(floor(Double(sortedLevels.count - 1) * 0.25))
        let baseline = sortedLevels[index]
        ambientBaselineReferenceDB = baseline
        retriesRemaining = 3
        UserDefaults.standard.set(audioMonitor.activeInput?.id, forKey: "baselineInputUID")
        UserDefaults.standard.set(baseline, forKey: Self.ambientBaselineKey)
        cancelAmbientBaselineMeasurement()
        configureAmbientNoiseGate()
    }

    /// Coalesce rapid input into at most one live-dashboard update every two
    /// seconds. Recording and analysis still process every keystroke.
    private func scheduleChartUpdate() {
        let now = ProcessInfo.processInfo.systemUptime
        let remaining = chartUpdateInterval - (now - lastChartUpdateTime)

        guard remaining > 0 else {
            publishChartSamples()
            return
        }

        guard chartUpdateTimer == nil else { return }
        chartUpdateTimer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.publishChartSamples()
            }
        }
    }

    private func publishChartSamples() {
        chartUpdateTimer?.invalidate()
        chartUpdateTimer = nil
        lastChartUpdateTime = ProcessInfo.processInfo.systemUptime
        guard chartSamples.count < allChartSamples.count else { return }

        let settledReference = Date().addingTimeInterval(-chartSettlementDelay)
        guard let settledSecondStart = Calendar.current.dateInterval(
            of: .second,
            for: settledReference
        )?.start else { return }

        var settledCount = chartSamples.count
        while settledCount < allChartSamples.count,
              allChartSamples[settledCount].timestamp < settledSecondStart {
            settledCount += 1
        }
        if settledCount > chartSamples.count {
            chartSamples.append(contentsOf: allChartSamples[chartSamples.count..<settledCount])
        }

        if settledCount < allChartSamples.count {
            scheduleChartSettlement(for: allChartSamples[settledCount].timestamp)
        }
    }

    private func scheduleChartSettlement(for timestamp: Date) {
        guard chartUpdateTimer == nil else { return }
        let secondEnd = Calendar.current.dateInterval(of: .second, for: timestamp)?.end
            ?? timestamp.addingTimeInterval(1)
        let delay = max(
            0.01,
            secondEnd.addingTimeInterval(chartSettlementDelay).timeIntervalSinceNow
        )
        chartUpdateTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.publishChartSamples()
            }
        }
    }

    private func resetChartIfDayChanged(at date: Date) {
        guard !Calendar.current.isDate(date, inSameDayAs: chartDayStart) else { return }
        resetChartForNewDay(at: date)
    }

    private func resetChartForNewDay(at date: Date = Date()) {
        historyStore.flush()
        statisticsStore.flush()
        chartUpdateTimer?.invalidate()
        chartUpdateTimer = nil
        chartDayStart = Calendar.current.startOfDay(for: date)
        allChartSamples.removeAll(keepingCapacity: true)
        chartSamples.removeAll(keepingCapacity: true)
        recentSamples.removeAll(keepingCapacity: true)
        todayStats = statisticsStore.stats(for: date)
        alertEngine.reset()
        recentAverage = 0
        recentMedian = 0
        recentPeak = 0
        recentLoudCount = 0
    }

    private func showLoudWarningForOneMinute() {
        loudWarningActive = true
        loudWarningTimer?.invalidate()
        loudWarningTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.loudWarningActive = false
                self?.loudWarningTimer = nil
            }
        }
    }

    private func recordLoudEvent(at timestamp: TimeInterval) {
        let windowStart = timestamp - 10 * 60
        loudEventTimes.removeAll { $0 < windowStart }
        loudEventTimes.append(timestamp)
        loudEventsInLastTenMinutes = loudEventTimes.count
        guard loudEventTimes.count >= alertConfiguration.notificationCount else { return }
        notifications.sendFrequentLoudTypingAlert(
            threshold: alertConfiguration.loudScore,
            count: alertConfiguration.notificationCount,
            message: effectiveCharacterMessage,
            imageURL: characterImageURL
        )
    }

    private static var characterImageDirectoryURL: URL {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return applicationSupport
            .appendingPathComponent("TypingQuiet", isDirectory: true)
            .appendingPathComponent(Self.characterImageDirectoryName, isDirectory: true)
    }

    private static var savedCharacterImageURL: URL? {
        let fileManager = FileManager.default
        return try? fileManager.contentsOfDirectory(
            at: characterImageDirectoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ).first { url in
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    private static func loadAlertConfiguration() -> AlertConfiguration {
        guard let data = UserDefaults.standard.data(forKey: alertConfigurationKey),
              let configuration = try? JSONDecoder().decode(AlertConfiguration.self, from: data) else {
            return AlertConfiguration()
        }
        return configuration
    }

    private static func saveAlertConfiguration(_ configuration: AlertConfiguration) {
        guard let data = try? JSONEncoder().encode(configuration) else { return }
        UserDefaults.standard.set(data, forKey: alertConfigurationKey)
    }

    private func makeAnalysisReport() -> String {
        let dateFormatter = ISO8601DateFormatter()
        let samples = reportSamples
        let averageScore = samples.reduce(0.0) { $0 + $1.score } / Double(samples.count)
        let loudCount = samples.filter { $0.score >= alertConfiguration.loudScore }.count
        let intervals = samples.compactMap(\.intervalMilliseconds)
        let averageInterval = intervals.average
        let keysPerMinute = averageInterval > 0 ? 60_000 / averageInterval : 0
        let averageLow = samples.map(\.lowBandShare).average * 100
        let averageMid = samples.map(\.midBandShare).average * 100
        let averageHigh = samples.map(\.highBandShare).average * 100
        let averageCentroid = samples.map(\.spectralCentroidHz).average
        let averageTransient = samples.map { $0.transientDB - $0.rmsDB }.average

        var lines = [
            "# TypingQuiet analysis report",
            "# Generated at,\(dateFormatter.string(from: Date()))",
            "# Audio recordings, keystroke text, and key codes are not included.",
            "summary,value",
            "sample_count,\(samples.count)",
            "average_score,\(csvNumber(averageScore))",
            "loud_threshold,\(csvNumber(alertConfiguration.loudScore))",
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

    private func csvNumber(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static let reportDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return formatter
    }()

    private func finishCalibrationStage() {
        guard let deviceID = calibrationDeviceID,
              let stage = calibrationStage,
              let median = Scoring.median(calibrationRawScores) else {
            calibrationProgressText = "打鍵数が足りません。もう一度試してください。"
            calibrationStage = nil
            return
        }

        calibrationAnchors[stage] = median
        calibrationStage = nil
        calibrationRawScores = []
        alertEngine.reset()

        if let quiet = calibrationAnchors[.quiet],
           let normal = calibrationAnchors[.normal],
           let loud = calibrationAnchors[.loud],
           let device = keyboards.first(where: { $0.id == deviceID }) ?? calibrationDevices.first(where: { $0.id == deviceID }) {
            let orderedQuiet = min(quiet, normal, loud)
            let orderedLoud = max(quiet, normal, loud)
            let orderedNormal = [quiet, normal, loud].sorted()[1]
            let profile = KeyboardProfile(
                deviceID: deviceID,
                displayName: device.displayName,
                quietMedian: orderedQuiet,
                normalMedian: orderedNormal,
                loudMedian: orderedLoud,
                ambientBaselineDB: Scoring.median(calibrationAmbientLevels),
                updatedAt: Date()
            )
            calibrationStore.save(profile)
            profiles[deviceID] = profile
            configureAmbientNoiseGate()
            calibrationProgressText = "キャリブレーション完了"
            calibrationAnchors.removeAll()
            calibrationDeviceID = nil
        } else {
            calibrationProgressText = "\(stage.rawValue) を保存しました。次の強さを計測してください。"
        }
    }

}

private extension Array where Element == Double {
    var average: Double {
        guard !isEmpty else { return 0 }
        return reduce(0, +) / Double(count)
    }
}


private final class DailyStatisticsStore {
    private var statsByMinute: [Date: MinuteTypingStats] = [:]
    private var minuteKeysByDay: [Date: Set<Date>] = [:]
    private var lastSavedAt = Date.distantPast
    private let calendar = Calendar.current
    private let fileURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let directory = base.appendingPathComponent("TypingQuiet", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("minute-stats.json")
        load()
        prune()
    }

    func ingest(score: Double, isLoud: Bool, at date: Date) {
        let minute = minuteStart(for: date)
        var stat = statsByMinute[minute] ?? MinuteTypingStats(
            minuteStart: minute,
            keystrokeCount: 0,
            scoreTotal: 0,
            minimumScore: nil,
            peakScore: 0,
            loudCount: 0
        )
        stat.keystrokeCount += 1
        stat.scoreTotal += score
        stat.minimumScore = min(stat.minimumScore ?? score, score)
        stat.peakScore = max(stat.peakScore, score)
        if isLoud { stat.loudCount += 1 }
        if statsByMinute[minute] == nil {
            minuteKeysByDay[calendar.startOfDay(for: minute), default: []].insert(minute)
        }
        statsByMinute[minute] = stat

        if Date().timeIntervalSince(lastSavedAt) >= 10 {
            flush()
        }
    }

    func stats(for date: Date) -> [MinuteTypingStats] {
        (minuteKeysByDay[calendar.startOfDay(for: date)] ?? [])
            .compactMap { statsByMinute[$0] }
            .sorted { $0.minuteStart < $1.minuteStart }
    }

    func stats(since startDate: Date) -> [MinuteTypingStats] {
        statsByMinute.values
            .filter { $0.minuteStart >= startDate }
            .sorted { $0.minuteStart < $1.minuteStart }
    }

    func flush() {
        prune()
        let values = statsByMinute.values.sorted { $0.minuteStart < $1.minuteStart }
        guard let data = try? JSONEncoder().encode(values) else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
            lastSavedAt = Date()
        } catch {
            // Statistics are best-effort; monitoring must continue even if persistence fails.
        }
    }

    func clear() {
        statsByMinute.removeAll()
        minuteKeysByDay.removeAll()
        lastSavedAt = Date.distantPast
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let values = try? JSONDecoder().decode([MinuteTypingStats].self, from: data) else { return }
        statsByMinute = Dictionary(uniqueKeysWithValues: values.map { ($0.minuteStart, $0) })
        for minute in statsByMinute.keys {
            minuteKeysByDay[calendar.startOfDay(for: minute), default: []].insert(minute)
        }
    }

    private func prune() {
        guard let cutoff = calendar.date(byAdding: .day, value: -90, to: Date()) else { return }
        let cutoffDay = calendar.startOfDay(for: cutoff)
        for day in Array(minuteKeysByDay.keys) where day <= cutoffDay {
            for minute in minuteKeysByDay[day] ?? [] where minute < cutoff {
                statsByMinute.removeValue(forKey: minute)
                minuteKeysByDay[day]?.remove(minute)
            }
            if minuteKeysByDay[day]?.isEmpty == true { minuteKeysByDay.removeValue(forKey: day) }
        }
    }

    private func minuteStart(for date: Date) -> Date {
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return calendar.date(from: components) ?? date
    }
}

/// Persists derived per-keystroke measurements only. It never writes audio,
/// input text, key codes, or keyboard identifiers to disk.
private final class TypingHistoryStore {
    private let calendar = Calendar.current
    private let directory: URL
    private let dateFormatter: DateFormatter
    private var pending: [URL: [PersistedTypingSample]] = [:]
    private var flushTimer: Timer?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        directory = base.appendingPathComponent("TypingQuiet/history", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        dateFormatter = DateFormatter()
        dateFormatter.calendar = calendar
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        prune()
    }

    func ingest(_ sample: TypingSample) {
        let url = fileURL(for: sample.timestamp)
        pending[url, default: []].append(PersistedTypingSample(sample))

        if pending.values.reduce(0, { $0 + $1.count }) >= 25 {
            flush()
        } else if flushTimer == nil {
            flushTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
                self?.flush()
            }
        }
    }

    func recentSamples(limit: Int) -> [TypingSample] {
        guard limit > 0 else { return [] }
        let urls = historyFileURLs().sorted { $0.lastPathComponent > $1.lastPathComponent }
        var result: [TypingSample] = []

        for url in urls {
            let records = samples(from: url)
            result.append(contentsOf: records.reversed().prefix(limit - result.count))
            if result.count == limit { break }
        }
        return result.reversed()
    }

    func samples(for date: Date) -> [TypingSample] {
        samples(from: fileURL(for: date))
    }

    func availableDates() -> [Date] {
        historyFileURLs()
            .compactMap { dateFormatter.date(from: $0.deletingPathExtension().lastPathComponent) }
            .sorted(by: >)
    }

    func clear() {
        flushTimer?.invalidate()
        flushTimer = nil
        pending.removeAll()
        for url in historyFileURLs() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func flush() {
        flushTimer?.invalidate()
        flushTimer = nil
        let batches = pending
        pending.removeAll()

        let encoder = JSONEncoder()
        for (url, records) in batches {
            let lines = records.compactMap { record -> Data? in
                guard let data = try? encoder.encode(record) else { return nil }
                return data + Data([0x0A])
            }
            guard !lines.isEmpty else { continue }
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { continue }
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                for line in lines { try handle.write(contentsOf: line) }
            } catch {
                // The in-memory dashboard must continue even if history cannot be saved.
            }
        }
        prune()
    }

    private func fileURL(for date: Date) -> URL {
        directory.appendingPathComponent("\(dateFormatter.string(from: date)).jsonl")
    }

    private func historyFileURLs() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ))?.filter { $0.pathExtension == "jsonl" } ?? []
    }

    private func samples(from url: URL) -> [TypingSample] {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            try? JSONDecoder()
                .decode(PersistedTypingSample.self, from: Data(line.utf8))
                .typingSample
        }
    }

    private func prune() {
        guard let cutoff = calendar.date(byAdding: .day, value: -90, to: Date()) else { return }
        for url in historyFileURLs() {
            let name = url.deletingPathExtension().lastPathComponent
            guard let date = dateFormatter.date(from: name), date < cutoff else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }
}

private struct PersistedTypingSample: Codable {
    let timestamp: Date
    let score: Double
    let rawScore: Double
    let rmsDB: Double
    let peakDB: Double
    let transientDB: Double
    let lowBandShare: Double
    let midBandShare: Double
    let highBandShare: Double
    let spectralCentroidHz: Double
    let ambientDB: Double?
    // Kept optional to continue reading history created by the experimental
    // voice-profile build; new records do not write this value.
    let typingConfidence: Double?
    let intervalMilliseconds: Double?

    init(_ sample: TypingSample) {
        timestamp = sample.timestamp
        score = sample.score
        rawScore = sample.rawScore
        rmsDB = sample.rmsDB
        peakDB = sample.peakDB
        transientDB = sample.transientDB
        lowBandShare = sample.lowBandShare
        midBandShare = sample.midBandShare
        highBandShare = sample.highBandShare
        spectralCentroidHz = sample.spectralCentroidHz
        ambientDB = sample.ambientDB
        typingConfidence = nil
        intervalMilliseconds = sample.intervalMilliseconds
    }

    var typingSample: TypingSample {
        TypingSample(
            timestamp: timestamp,
            deviceID: "",
            score: score,
            rawScore: rawScore,
            rmsDB: rmsDB,
            peakDB: peakDB,
            transientDB: transientDB,
            lowBandShare: lowBandShare,
            midBandShare: midBandShare,
            highBandShare: highBandShare,
            spectralCentroidHz: spectralCentroidHz,
            ambientDB: ambientDB,
            intervalMilliseconds: intervalMilliseconds
        )
    }
}
