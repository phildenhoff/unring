import CoreAudio
import Foundation

enum AudioEngineMode: Equatable {
    case stopped
    case tapAndOutput
    case outputOnly
    case error(String)

    var description: String {
        switch self {
        case .stopped: return "Stopped"
        case .tapAndOutput: return "System Audio Active"
        case .outputOnly: return "Output Only"
        case .error(let msg): return msg
        }
    }
}

struct AudioDeviceInfo: Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let sampleRate: Double
}

/// Plain-C client context passed to Core Audio's pure-C `AudioDeviceIOProc` callbacks.
/// Zero Objective-C block captures, zero Swift ARC traffic on the real-time audio thread.
private struct UnringIOContext {
    var engineHandle: OpaquePointer
    var useTap: Bool
}

private func unringTapIOProc(
    _ inDevice: AudioObjectID,
    _ inNow: UnsafePointer<AudioTimeStamp>,
    _ inInputData: UnsafePointer<AudioBufferList>,
    _ inInputTime: UnsafePointer<AudioTimeStamp>,
    _ outOutputData: UnsafeMutablePointer<AudioBufferList>,
    _ inOutputTime: UnsafePointer<AudioTimeStamp>,
    _ inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let rawCtx = inClientData else { return noErr }
    let ctx = rawCtx.assumingMemoryBound(to: UnringIOContext.self)
    let engine = ctx.pointee.engineHandle

    let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
    guard !inBuffers.isEmpty else { return noErr }

    if inBuffers.count == 1 {
        let buf = inBuffers[0]
        guard let raw = buf.mData else { return noErr }
        let channels = max(buf.mNumberChannels, 1)
        let frames = buf.mDataByteSize / (UInt32(MemoryLayout<Float>.size) * channels)
        if frames > 0 {
            let ptr = UnsafePointer(raw.assumingMemoryBound(to: Float.self))
            unring_engine_push_tap_interleaved(engine, ptr, channels, frames)
        }
    } else {
        guard let lRaw = inBuffers[0].mData else { return noErr }
        let frames = inBuffers[0].mDataByteSize / UInt32(MemoryLayout<Float>.size)
        if frames > 0 {
            let lPtr = UnsafePointer(lRaw.assumingMemoryBound(to: Float.self))
            let rPtr = inBuffers.count > 1
                ? inBuffers[1].mData.map { UnsafePointer($0.assumingMemoryBound(to: Float.self)) }
                : nil
            unring_engine_push_tap_planar(engine, lPtr, rPtr, frames)
        }
    }
    return noErr
}

private func unringOutputIOProc(
    _ inDevice: AudioObjectID,
    _ inNow: UnsafePointer<AudioTimeStamp>,
    _ inInputData: UnsafePointer<AudioBufferList>,
    _ inInputTime: UnsafePointer<AudioTimeStamp>,
    _ outOutputData: UnsafeMutablePointer<AudioBufferList>,
    _ inOutputTime: UnsafePointer<AudioTimeStamp>,
    _ inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let rawCtx = inClientData else { return noErr }
    let ctx = rawCtx.assumingMemoryBound(to: UnringIOContext.self)
    let engine = ctx.pointee.engineHandle
    let useTap = ctx.pointee.useTap

    let outBuffers = UnsafeMutableAudioBufferListPointer(outOutputData)
    guard !outBuffers.isEmpty else { return noErr }

    if outBuffers.count == 1 {
        let outBuf = outBuffers[0]
        guard let outRaw = outBuf.mData else { return noErr }
        let outChannels = max(outBuf.mNumberChannels, 1)
        let frameCount = outBuf.mDataByteSize / (UInt32(MemoryLayout<Float>.size) * outChannels)
        if frameCount > 0 {
            let outPtr = outRaw.assumingMemoryBound(to: Float.self)
            unring_engine_render_interleaved(engine, useTap, outPtr, outChannels, frameCount)
        }
    } else {
        guard let outLeftRaw = outBuffers[0].mData else { return noErr }
        let frameCount = outBuffers[0].mDataByteSize / UInt32(MemoryLayout<Float>.size)
        if frameCount > 0 {
            let outLeft = outLeftRaw.assumingMemoryBound(to: Float.self)
            let outRight = outBuffers.count > 1
                ? outBuffers[1].mData?.assumingMemoryBound(to: Float.self)
                : nil
            unring_engine_render_planar(engine, useTap, outLeft, outRight, frameCount)
            if outBuffers.count > 2 {
                for idx in 2..<outBuffers.count {
                    if let extra = outBuffers[idx].mData {
                        memset(extra, 0, Int(outBuffers[idx].mDataByteSize))
                    }
                }
            }
        }
    }
    return noErr
}

private func unringDefaultOutputPropertyListener(
    _ inObjectID: AudioObjectID,
    _ inNumberAddresses: UInt32,
    _ inAddresses: UnsafePointer<AudioObjectPropertyAddress>,
    _ inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inClientData else { return noErr }
    let engine = Unmanaged<CoreAudioTapEngine>.fromOpaque(inClientData).takeUnretainedValue()
    engine.scheduleRebuildFromListener()
    return noErr
}

private func unringSampleRatePropertyListener(
    _ inObjectID: AudioObjectID,
    _ inNumberAddresses: UInt32,
    _ inAddresses: UnsafePointer<AudioObjectPropertyAddress>,
    _ inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inClientData else { return noErr }
    let engine = Unmanaged<CoreAudioTapEngine>.fromOpaque(inClientData).takeUnretainedValue()
    engine.scheduleRebuildFromListener()
    return noErr
}

/// Decoupled macOS 14.2+ Core Audio engine using pure-C `AudioDeviceCreateIOProcID` callbacks:
/// 1) Direct Output IOProc on the physical default output device (AirPods, Speakers, DAC).
/// 2) Private Tap-Only Aggregate Device (`CATapDescription` with `mutedWhenTapped`, excluding
///    Unring's own PID) pushing tapped system audio into Rust's lock-free SPSC ring buffer.
final class CoreAudioTapEngine: @unchecked Sendable {
    let dsp: UnringDSPBridge

    private let queue = DispatchQueue(label: "com.unring.coreaudio.engine", qos: .userInitiated)
    private let ioContext: UnsafeMutablePointer<UnringIOContext>

    private var outputDeviceID: AudioObjectID = kAudioObjectUnknown
    private var outputIOProcID: AudioDeviceIOProcID?

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var tapAggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var tapIOProcID: AudioDeviceIOProcID?

    private var wantsSystemTap: Bool = true
    private var wantsOutputActive: Bool = true
    private var currentDevice: AudioDeviceInfo?

    private var defaultOutputListenerInstalled: Bool = false
    private var monitoredOutputDeviceID: AudioObjectID = kAudioObjectUnknown
    private var pendingRebuildWorkItem: DispatchWorkItem?

    var onStateChange: ((AudioEngineMode, AudioDeviceInfo?) -> Void)?

    init(dsp: UnringDSPBridge) {
        self.dsp = dsp
        self.ioContext = UnsafeMutablePointer<UnringIOContext>.allocate(capacity: 1)
        self.ioContext.initialize(to: UnringIOContext(engineHandle: dsp.rawHandle, useTap: false))
    }

    deinit {
        stop()
        ioContext.deinitialize(count: 1)
        ioContext.deallocate()
    }

    func start(systemTapEnabled: Bool, outputNeeded: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.wantsSystemTap = systemTapEnabled
            self.wantsOutputActive = outputNeeded || systemTapEnabled
            self.installDefaultOutputListenerIfNeeded()
            self.rebuildPipelineLocked()
        }
    }

    func updateActivity(systemTapEnabled: Bool, outputNeeded: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            let nextOutput = outputNeeded || systemTapEnabled
            guard self.wantsSystemTap != systemTapEnabled || self.wantsOutputActive != nextOutput else { return }
            self.wantsSystemTap = systemTapEnabled
            self.wantsOutputActive = nextOutput

            if !nextOutput {
                // True idle sleep: stop both tap and physical output (0 CoreAudio wakeups/sec)
                self.teardownTapLocked()
                self.teardownOutputLocked()
                self.notifyState(.stopped, device: self.currentDevice)
                return
            }

            if self.outputDeviceID == kAudioObjectUnknown {
                self.rebuildPipelineLocked()
                return
            }

            if systemTapEnabled {
                if self.tapAggregateDeviceID == kAudioObjectUnknown {
                    if self.startTapOnlyLocked() {
                        self.notifyState(.tapAndOutput, device: self.currentDevice)
                    } else {
                        self.notifyState(.error("System Audio permission needed"), device: self.currentDevice)
                    }
                }
            } else {
                self.teardownTapLocked()
                self.notifyState(.outputOnly, device: self.currentDevice)
            }
        }
    }

    func stop() {
        queue.sync {
            self.pendingRebuildWorkItem?.cancel()
            self.pendingRebuildWorkItem = nil
            self.removeListenersLocked()
            self.teardownTapLocked()
            self.teardownOutputLocked()
            self.notifyState(.stopped, device: nil)
        }
    }

    /// Coalesces bursts of Core Audio device/sample-rate notifications (e.g. AirPods connect/HFP switch)
    /// into a single pipeline rebuild after 120ms.
    fileprivate func scheduleRebuildFromListener() {
        queue.async { [weak self] in
            guard let self else { return }
            self.pendingRebuildWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingRebuildWorkItem = nil
                self.rebuildPipelineLocked()
            }
            self.pendingRebuildWorkItem = item
            self.queue.asyncAfter(deadline: .now() + 0.12, execute: item)
        }
    }

    // MARK: - Pipeline Lifecycle (called on `queue`)

    private func rebuildPipelineLocked() {
        teardownTapLocked()
        teardownOutputLocked()

        guard let device = queryDefaultOutputDevice() else {
            notifyState(.error("No audio output device found"), device: nil)
            return
        }

        currentDevice = device
        dsp.setSampleRate(device.sampleRate)
        installSampleRateListenerLocked(for: device.id)

        guard wantsOutputActive else {
            notifyState(.stopped, device: device)
            return
        }

        configureBufferSizeLocked(for: device.id)

        guard startPhysicalOutputLocked(outputDevice: device) else {
            notifyState(.error("Failed to open output device"), device: device)
            return
        }

        if wantsSystemTap {
            if startTapOnlyLocked() {
                notifyState(.tapAndOutput, device: device)
            } else {
                notifyState(.error("System Audio permission needed"), device: device)
            }
        } else {
            notifyState(.outputOnly, device: device)
        }
    }

    /// Sets 512 frames on Bluetooth (AirPods) and 256 frames on wired/built-in devices,
    /// clamped to the device's supported hardware range, for minimal wakeups and zero BT dropouts.
    private func configureBufferSizeLocked(for deviceID: AudioObjectID) {
        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        var tAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let isBluetooth: Bool
        if AudioObjectGetPropertyData(deviceID, &tAddr, 0, nil, &tSize, &transport) == noErr {
            isBluetooth = (transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE)
        } else {
            isBluetooth = false
        }

        var desired: UInt32 = isBluetooth ? 512 : 256
        var range = AudioValueRange(mMinimum: 64, mMaximum: 2048)
        var rSize = UInt32(MemoryLayout<AudioValueRange>.size)
        var rAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSizeRange,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(deviceID, &rAddr, 0, nil, &rSize, &range) == noErr {
            let clamped = min(max(Double(desired), range.mMinimum), range.mMaximum)
            desired = UInt32(clamped)
        }

        var bAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let bSize = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectSetPropertyData(deviceID, &bAddr, 0, nil, bSize, &desired)
    }

    private func startPhysicalOutputLocked(outputDevice: AudioDeviceInfo) -> Bool {
        var procID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcID(
            outputDevice.id,
            unringOutputIOProc,
            UnsafeMutableRawPointer(ioContext),
            &procID
        )
        guard ioStatus == noErr, let procID else {
            return false
        }

        let startStatus = AudioDeviceStart(outputDevice.id, procID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(outputDevice.id, procID)
            return false
        }

        self.outputDeviceID = outputDevice.id
        self.outputIOProcID = procID
        return true
    }

    private func startTapOnlyLocked() -> Bool {
        teardownTapLocked()
        dsp.clearTapBuffer()

        var excludedProcesses: [AudioObjectID] = []
        if let myProcID = queryOwnProcessObjectID() {
            excludedProcesses.append(myProcID)
        }

        let tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: excludedProcesses)
        let tapUUID = UUID()
        tapDesc.uuid = tapUUID
        tapDesc.name = "Unring System Audio Tap"
        tapDesc.isPrivate = true
        tapDesc.isExclusive = true
        tapDesc.muteBehavior = .mutedWhenTapped

        var createdTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            return false
        }
        self.tapID = createdTapID

        let aggregateUID = "com.unring.taponly.\(UUID().uuidString)"
        let aggregateDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "Unring System Tap",
            kAudioAggregateDeviceUIDKey as String: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapUIDKey as String: tapUUID.uuidString,
                    kAudioSubTapDriftCompensationKey as String: true,
                ]
            ],
        ]

        var createdAggID: AudioObjectID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDesc as CFDictionary, &createdAggID)
        guard aggStatus == noErr, createdAggID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(createdTapID)
            self.tapID = kAudioObjectUnknown
            return false
        }
        self.tapAggregateDeviceID = createdAggID

        var procID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcID(
            createdAggID,
            unringTapIOProc,
            UnsafeMutableRawPointer(ioContext),
            &procID
        )
        guard ioStatus == noErr, let procID else {
            teardownTapLocked()
            return false
        }

        let startStatus = AudioDeviceStart(createdAggID, procID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(createdAggID, procID)
            teardownTapLocked()
            return false
        }

        self.tapIOProcID = procID
        self.ioContext.pointee.useTap = true
        return true
    }

    private func teardownTapLocked() {
        ioContext.pointee.useTap = false
        if let procID = tapIOProcID, tapAggregateDeviceID != kAudioObjectUnknown {
            AudioDeviceStop(tapAggregateDeviceID, procID)
            AudioDeviceDestroyIOProcID(tapAggregateDeviceID, procID)
        }
        tapIOProcID = nil

        if tapAggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(tapAggregateDeviceID)
            tapAggregateDeviceID = kAudioObjectUnknown
        }

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
        dsp.clearTapBuffer()
    }

    private func teardownOutputLocked() {
        if let procID = outputIOProcID, outputDeviceID != kAudioObjectUnknown {
            AudioDeviceStop(outputDeviceID, procID)
            AudioDeviceDestroyIOProcID(outputDeviceID, procID)
        }
        outputIOProcID = nil
        outputDeviceID = kAudioObjectUnknown
    }

    // MARK: - Core Audio Device Queries & Pure-C Property Listeners

    private func installDefaultOutputListenerIfNeeded() {
        guard !defaultOutputListenerInstalled else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        if AudioObjectAddPropertyListener(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            unringDefaultOutputPropertyListener,
            selfPtr
        ) == noErr {
            defaultOutputListenerInstalled = true
        }
    }

    private func installSampleRateListenerLocked(for deviceID: AudioObjectID) {
        // Already monitoring this exact device — do NOT remove & re-add!
        if monitoredOutputDeviceID == deviceID {
            return
        }
        removeSampleRateListenerLocked()
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        if AudioObjectAddPropertyListener(
            deviceID,
            &addr,
            unringSampleRatePropertyListener,
            selfPtr
        ) == noErr {
            monitoredOutputDeviceID = deviceID
        }
    }

    private func removeSampleRateListenerLocked() {
        guard monitoredOutputDeviceID != kAudioObjectUnknown else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        AudioObjectRemovePropertyListener(
            monitoredOutputDeviceID,
            &addr,
            unringSampleRatePropertyListener,
            selfPtr
        )
        monitoredOutputDeviceID = kAudioObjectUnknown
    }

    private func removeListenersLocked() {
        removeSampleRateListenerLocked()
        if defaultOutputListenerInstalled {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            AudioObjectRemovePropertyListener(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                unringDefaultOutputPropertyListener,
                selfPtr
            )
            defaultOutputListenerInstalled = false
        }
    }

    private func queryDefaultOutputDevice() -> AudioDeviceInfo? {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }

        let uid = queryStringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID) ?? ""
        let name = queryStringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName) ?? "Output Device"
        let sr = querySampleRate(deviceID: deviceID) ?? 48_000.0
        return AudioDeviceInfo(id: deviceID, uid: uid, name: name, sampleRate: sr)
    }

    private func queryStringProperty(deviceID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &cfStr)
        guard status == noErr, let cfStr else { return nil }
        return cfStr.takeRetainedValue() as String
    }

    private func querySampleRate(deviceID: AudioObjectID) -> Double? {
        var sr: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &sr)
        guard status == noErr, sr > 0 else { return nil }
        return sr
    }

    private func queryOwnProcessObjectID() -> AudioObjectID? {
        var pid = getpid()
        var procObj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &procObj
        )
        if status == noErr, procObj != kAudioObjectUnknown {
            return procObj
        }
        return nil
    }

    private func notifyState(_ mode: AudioEngineMode, device: AudioDeviceInfo?) {
        let cb = onStateChange
        DispatchQueue.main.async {
            cb?(mode, device)
        }
    }
}
