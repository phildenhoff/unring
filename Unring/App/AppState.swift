import AppKit
import Combine
import Foundation
import ServiceManagement

@MainActor
final class AppState: ObservableObject {
    // MARK: - Persisted Settings
    @Published var notchEnabled: Bool {
        didSet {
            defaults.set(notchEnabled, forKey: Keys.notchEnabled)
            dsp.setEnabled(notchEnabled)
            syncEngineActivity()
            analytics.logEvent(type: "notch_toggle", payload: ["enabled": notchEnabled])
        }
    }

    @Published var linkEars: Bool {
        didSet {
            defaults.set(linkEars, forKey: Keys.linkEars)
            if linkEars {
                rightFreqHz = leftFreqHz
                rightEnabled = leftEnabled
            }
            pushNotchToDSP()
            analytics.logEvent(type: "link_ears_changed", payload: ["linked": linkEars])
        }
    }

    @Published var leftFreqHz: Double {
        didSet {
            defaults.set(leftFreqHz, forKey: Keys.leftFreqHz)
            if linkEars && rightFreqHz != leftFreqHz {
                rightFreqHz = leftFreqHz
            }
            pushNotchToDSP()
        }
    }

    @Published var rightFreqHz: Double {
        didSet {
            defaults.set(rightFreqHz, forKey: Keys.rightFreqHz)
            pushNotchToDSP()
        }
    }

    @Published var leftEnabled: Bool {
        didSet {
            defaults.set(leftEnabled, forKey: Keys.leftEnabled)
            if linkEars && rightEnabled != leftEnabled {
                rightEnabled = leftEnabled
            }
            pushNotchToDSP()
            analytics.logEvent(type: "ear_enabled_changed", payload: ["ear": "left", "enabled": leftEnabled])
        }
    }

    @Published var rightEnabled: Bool {
        didSet {
            defaults.set(rightEnabled, forKey: Keys.rightEnabled)
            pushNotchToDSP()
            analytics.logEvent(type: "ear_enabled_changed", payload: ["ear": "right", "enabled": rightEnabled])
        }
    }

    @Published var notchWidth: NotchWidthPreset {
        didSet {
            defaults.set(notchWidth.rawValue, forKey: Keys.notchWidth)
            pushNotchToDSP()
            analytics.logEvent(type: "width_changed", payload: ["width": notchWidth.label])
        }
    }

    @Published var rainGain: Double {
        didSet {
            defaults.set(rainGain, forKey: Keys.rainGain)
            if rainGain > 0.001 {
                rainUnloadTimer?.invalidate()
                rainUnloadTimer = nil
                if !isRainLoaded {
                    reloadRainBufferIfPresent()
                }
            } else if isRainLoaded {
                scheduleRainBufferUnload()
            }
            pushAmbientToDSP()
        }
    }

    @Published var noiseMode: NoiseMode {
        didSet {
            defaults.set(noiseMode.rawValue, forKey: Keys.noiseMode)
            pushAmbientToDSP()
            analytics.logEvent(type: "noise_mode_changed", payload: ["mode": noiseMode.label])
        }
    }

    @Published var noiseGain: Double {
        didSet {
            defaults.set(noiseGain, forKey: Keys.noiseGain)
            pushAmbientToDSP()
        }
    }

    var ambientSummaryLabel: String {
        let rainOn = rainGain > 0.01
        let noiseOn = noiseMode != .off && noiseGain > 0.01
        switch (rainOn, noiseOn) {
        case (true, true): return "Rain+\(noiseMode.label)"
        case (true, false): return "Rain"
        case (false, true): return noiseMode.label
        case (false, false): return "Off"
        }
    }

    @Published var notchAmbient: Bool {
        didSet {
            defaults.set(notchAmbient, forKey: Keys.notchAmbient)
            pushAmbientToDSP()
            analytics.logEvent(type: "notch_ambient_changed", payload: ["notch_ambient": notchAmbient])
        }
    }

    @Published var focusNoiseAtPitch: Bool {
        didSet {
            defaults.set(focusNoiseAtPitch, forKey: Keys.focusNoiseAtPitch)
            pushAmbientToDSP()
            analytics.logEvent(type: "focus_noise_changed", payload: ["focused": focusNoiseAtPitch])
        }
    }

    @Published var dailyGoalMinutes: Int {
        didSet {
            defaults.set(dailyGoalMinutes, forKey: Keys.dailyGoalMinutes)
        }
    }

    @Published var launchAtLogin: Bool = false

    // MARK: - Live Runtime State
    @Published var engineMode: AudioEngineMode = .stopped
    @Published var outputDeviceName: String = "Default Output"
    @Published var sampleRate: Double = 48_000
    @Published var rainFileName: String? = nil
    @Published var rainDurationSeconds: Double = 0
    @Published var rainLoadError: String? = nil
    @Published var isRainLoaded: Bool = false

    // Isolated spectrum model (observed ONLY by leaf visualizer view, never by AppState/MenuBarExtra)
    let spectrumModel: SpectrumModel

    // Analytics summary
    @Published var summary = DailyListeningSummary(
        todayActiveSeconds: 0,
        todaySystemSeconds: 0,
        todayAmbientSeconds: 0,
        sevenDayActiveSeconds: 0,
        totalEventsLogged: 0
    )
    @Published var recentCalibrations: [CalibrationRecord] = []

    // Core subsystems
    let dsp: UnringDSPBridge
    let audioEngine: CoreAudioTapEngine
    let analytics: AnalyticsStore

    private let defaults = UserDefaults.standard
    private var rainFileURL: URL?
    private var loadedRainSampleRate: Double?
    private var isLoadingRain: Bool = false
    private var rainUnloadTimer: Timer?
    private var heartbeatTimer: Timer?
    private var lastHeartbeatTime = Date()

    private enum Keys {
        static let notchEnabled = "unring.notchEnabled"
        static let linkEars = "unring.linkEars"
        static let leftFreqHz = "unring.leftFreqHz"
        static let rightFreqHz = "unring.rightFreqHz"
        static let leftEnabled = "unring.leftEnabled"
        static let rightEnabled = "unring.rightEnabled"
        static let notchWidth = "unring.notchWidth"
        static let rainGain = "unring.rainGain"
        static let noiseMode = "unring.noiseMode"
        static let noiseGain = "unring.noiseGain"
        static let notchAmbient = "unring.notchAmbient"
        static let focusNoiseAtPitch = "unring.focusNoiseAtPitch"
        static let dailyGoalMinutes = "unring.dailyGoalMinutes"
        static let customRainPath = "unring.customRainPath"
    }

    init() {
        let d = UserDefaults.standard
        let storedNotchEnabled = d.object(forKey: Keys.notchEnabled) as? Bool ?? true
        let storedLinkEars = d.object(forKey: Keys.linkEars) as? Bool ?? true
        let storedLeftFreq = d.object(forKey: Keys.leftFreqHz) as? Double ?? 6_000
        let storedRightFreq = d.object(forKey: Keys.rightFreqHz) as? Double ?? 6_000
        let storedLeftEnabled = d.object(forKey: Keys.leftEnabled) as? Bool ?? true
        let storedRightEnabled = d.object(forKey: Keys.rightEnabled) as? Bool ?? true
        let storedWidth = NotchWidthPreset(rawValue: d.integer(forKey: Keys.notchWidth)) ?? .halfOctave
        let storedRainGain = d.object(forKey: Keys.rainGain) as? Double ?? 0.0
        let storedNoiseMode = NoiseMode(rawValue: d.integer(forKey: Keys.noiseMode)) ?? .off
        let storedNoiseGain = d.object(forKey: Keys.noiseGain) as? Double ?? 0.25
        let storedNotchAmb = d.object(forKey: Keys.notchAmbient) as? Bool ?? true
        let storedFocusNoise = d.object(forKey: Keys.focusNoiseAtPitch) as? Bool ?? false
        let storedGoal = d.object(forKey: Keys.dailyGoalMinutes) as? Int ?? 90

        self.notchEnabled = storedNotchEnabled
        self.linkEars = storedLinkEars
        self.leftFreqHz = storedLeftFreq
        self.rightFreqHz = storedLinkEars ? storedLeftFreq : storedRightFreq
        self.leftEnabled = storedLeftEnabled
        self.rightEnabled = storedLinkEars ? storedLeftEnabled : storedRightEnabled
        self.notchWidth = storedWidth
        self.rainGain = storedRainGain
        self.noiseMode = storedNoiseMode
        self.noiseGain = storedNoiseGain
        self.notchAmbient = storedNotchAmb
        self.focusNoiseAtPitch = storedFocusNoise
        self.dailyGoalMinutes = storedGoal

        let dspBridge = UnringDSPBridge(sampleRate: 48_000)
        self.dsp = dspBridge
        self.spectrumModel = SpectrumModel(dsp: dspBridge)
        self.audioEngine = CoreAudioTapEngine(dsp: dspBridge)
        self.analytics = AnalyticsStore()

        self.launchAtLogin = SMAppService.mainApp.status == .enabled

        if let customPath = d.string(forKey: Keys.customRainPath),
           FileManager.default.fileExists(atPath: customPath) {
            self.rainFileURL = URL(fileURLWithPath: customPath)
        } else if let bundled = RainAudioLoader.bundledRainURL() {
            self.rainFileURL = bundled
        }

        pushNotchToDSP()
        pushAmbientToDSP()
        dsp.setEnabled(notchEnabled)

        audioEngine.onStateChange = { [weak self] mode, device in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let oldDevice = self.outputDeviceName
                let oldSR = self.sampleRate
                self.engineMode = mode
                if let device {
                    self.outputDeviceName = device.name
                    self.sampleRate = device.sampleRate
                    if oldDevice != device.name || abs(oldSR - device.sampleRate) > 1.0 {
                        self.analytics.logEvent(type: "device_changed", payload: [
                            "device": device.name,
                            "sample_rate": device.sampleRate,
                            "mode": mode.description,
                        ])
                        if self.rainGain > 0.001 && self.loadedRainSampleRate != device.sampleRate {
                            self.reloadRainBufferIfPresent()
                        }
                    }
                }
            }
        }

        analytics.logEvent(type: "app_launched", payload: [
            "notch_enabled": notchEnabled,
            "left_freq_hz": leftFreqHz,
            "right_freq_hz": rightFreqHz,
            "width": notchWidth.label,
        ])

        audioEngine.start(systemTapEnabled: notchEnabled, outputNeeded: needsAudioOutput)
        if rainGain > 0.001 {
            reloadRainBufferIfPresent()
        } else if let url = rainFileURL {
            rainFileName = url.lastPathComponent
        }
        startHeartbeatTimer()
        refreshAnalytics()
    }

    func logFrequencyCommit(ear: String, freqHz: Double) {
        analytics.logEvent(type: "frequency_changed", payload: [
            "ear": ear,
            "freq_hz": freqHz,
            "linked": linkEars,
        ])
    }

    func applyCalibrationResult(ear: EarTarget, freqHz: Double, octaveChecked: Bool, steps: [[String: Any]]) {
        switch ear {
        case .both:
            linkEars = true
            leftFreqHz = freqHz
            rightFreqHz = freqHz
            leftEnabled = true
            rightEnabled = true
        case .left:
            linkEars = false
            leftFreqHz = freqHz
            leftEnabled = true
        case .right:
            linkEars = false
            rightFreqHz = freqHz
            rightEnabled = true
        }
        analytics.logCalibration(
            ear: ear.label,
            matchedFreqHz: freqHz,
            octaveChecked: octaveChecked,
            steps: steps
        )
        analytics.logEvent(type: "calibration_applied", payload: [
            "ear": ear.label,
            "freq_hz": freqHz,
            "octave_checked": octaveChecked,
        ])
        refreshAnalytics()
    }

    private var calibrationToneActive: Bool = false

    private var needsAudioOutput: Bool {
        notchEnabled || rainGain > 0.001 || (noiseMode != .off && noiseGain > 0.001) || calibrationToneActive
    }

    private func syncEngineActivity() {
        audioEngine.updateActivity(systemTapEnabled: notchEnabled, outputNeeded: needsAudioOutput)
    }

    func setCalibrationTone(active: Bool, freqHz: Double, gain: Double, ear: EarTarget) {
        calibrationToneActive = active
        syncEngineActivity()
        dsp.setCalibrationTone(
            active: active,
            freqHz: Float(freqHz),
            gain: Float(gain),
            ear: ear
        )
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
            analytics.logEvent(type: "launch_at_login_changed", payload: ["enabled": launchAtLogin])
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    // MARK: - Rain Audio Loading

    func pickAndLoadRainFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose High-Resolution Rain Audio File"
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        if panel.runModal() == .OK, let pickedURL = panel.url {
            importAndLoadRainFile(from: pickedURL)
        }
    }

    func importAndLoadRainFile(from url: URL) {
        rainLoadError = nil
        do {
            let copiedURL = try RainAudioLoader.importRainFile(from: url)
            defaults.set(copiedURL.path, forKey: Keys.customRainPath)
            rainFileURL = copiedURL
            rainFileName = url.lastPathComponent
            reloadRainBufferIfPresent()
            analytics.logEvent(type: "rain_file_loaded", payload: ["filename": url.lastPathComponent])
        } catch {
            rainLoadError = error.localizedDescription
        }
    }

    private func scheduleRainBufferUnload() {
        rainUnloadTimer?.invalidate()
        rainUnloadTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.rainGain <= 0.001 else { return }
                self.dsp.setRainBuffer(interleavedStereoI16: [])
                self.isRainLoaded = false
                self.loadedRainSampleRate = nil
            }
        }
    }

    func reloadRainBufferIfPresent() {
        guard let url = rainFileURL else {
            isRainLoaded = false
            return
        }
        guard !isLoadingRain else { return }
        isLoadingRain = true
        let targetSR = sampleRate
        let dspBridge = dsp
        let displayName = rainFileName ?? url.lastPathComponent

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let (samples, duration) = try RainAudioLoader.loadInterleavedStereoI16(
                    from: url,
                    targetSampleRate: targetSR
                )
                dspBridge.setRainBuffer(interleavedStereoI16: samples)
                Task { @MainActor [weak self] in
                    self?.rainFileName = displayName
                    self?.rainDurationSeconds = duration
                    self?.isRainLoaded = true
                    self?.loadedRainSampleRate = targetSR
                    self?.isLoadingRain = false
                    self?.rainLoadError = nil
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.isRainLoaded = false
                    self?.loadedRainSampleRate = nil
                    self?.isLoadingRain = false
                    self?.rainLoadError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - DSP & Timers

    private func pushNotchToDSP() {
        dsp.setNotch(
            leftFreqHz: Float(leftFreqHz),
            leftEnabled: leftEnabled,
            rightFreqHz: Float(rightFreqHz),
            rightEnabled: rightEnabled,
            width: notchWidth
        )
    }

    private func pushAmbientToDSP() {
        dsp.setAmbient(
            rainGain: Float(rainGain),
            noiseMode: noiseMode,
            noiseGain: Float(noiseGain),
            notchAmbient: notchAmbient,
            focusAtPitch: focusNoiseAtPitch
        )
        syncEngineActivity()
    }

    private func startHeartbeatTimer() {
        lastHeartbeatTime = Date()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushHeartbeat()
            }
        }
    }

    private func flushHeartbeat() {
        let now = Date()
        let wallDuration = now.timeIntervalSince(lastHeartbeatTime)
        lastHeartbeatTime = now

        let snap = dsp.pollActivity()
        let sr = max(sampleRate, 8_000)
        let activeSysSec = Double(snap.active_system_frames) / sr
        let activeAmbSec = Double(snap.active_ambient_frames) / sr

        if snap.total_frames > 0 {
            analytics.logHeartbeat(
                durationSec: wallDuration,
                activeSystemSec: activeSysSec,
                activeAmbientSec: activeAmbSec,
                filterEnabled: notchEnabled,
                ambientMode: ambientSummaryLabel,
                leftFreqHz: leftFreqHz,
                rightFreqHz: rightFreqHz,
                widthPreset: notchWidth.label,
                outputDevice: outputDeviceName,
                sampleRate: sampleRate,
                peakPre: Double(snap.peak_pre),
                peakPost: Double(snap.peak_post)
            )
            refreshAnalytics()
        }
    }

    func refreshAnalytics() {
        analytics.fetchSummary { [weak self] sum in
            Task { @MainActor [weak self] in
                self?.summary = sum
            }
        }
        analytics.fetchRecentCalibrations { [weak self] recs in
            Task { @MainActor [weak self] in
                self?.recentCalibrations = recs
            }
        }
    }

    func revealDatabaseInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([analytics.databaseURL])
    }
}
