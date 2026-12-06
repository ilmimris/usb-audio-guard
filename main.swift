import AppKit
import AudioToolbox
import CoreAudio
import Foundation

// MARK: - Logging

private let logDateFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

private func logMsg(_ message: String) {
    let ts = logDateFormatter.string(from: Date())
    let line = "[\(ts)] \(message)\n"
    if let data = line.data(using: .utf8) {
        FileHandle.standardOutput.write(data)
    }
}

// MARK: - Real-Time-Safe Audio IOProc

/// Real-time-safe callback that writes digital silence (zeros) to output buffers.
/// Must NOT allocate, lock, log, or touch Swift ARC objects.
private let silentIOProc: AudioDeviceIOProc = { (
    _,
    _,
    _,
    _,
    outOutputData,
    _,
    _
) -> OSStatus in
    let bufferList = UnsafeMutableAudioBufferListPointer(outOutputData)
    for i in 0..<bufferList.count {
        if let mData = bufData(bufferList[i]), bufferList[i].mDataByteSize > 0 {
            memset(mData, 0, Int(bufferList[i].mDataByteSize))
        }
    }
    return noErr
}

@inline(__always)
private func bufData(_ buf: AudioBuffer) -> UnsafeMutableRawPointer? {
    return buf.mData
}

// MARK: - CoreAudio Helpers

private struct AudioDeviceInfo {
    let id: AudioDeviceID
    let name: String
    let uid: String
    let transportType: UInt32
    let outputStreamCount: Int
    let isRunningSomewhere: Bool
    let muteState: UInt32?
    let isMuteSettable: Bool

    var isUSB: Bool {
        return transportType == kAudioDeviceTransportTypeUSB
            || uid.localizedCaseInsensitiveContains("AppleUSBAudioEngine")
    }

    var isBuiltIn: Bool {
        return transportType == kAudioDeviceTransportTypeBuiltIn
            || uid == "BuiltInSpeakerDevice"
    }
}

private enum CoreAudioHelper {
    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    static func getAllDeviceIDs() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &devices) == noErr else {
            return []
        }
        return devices
    }

    static func getStringProperty(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &addr) else { return nil }
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let unm = cfStr else { return nil }
        return unm.takeRetainedValue() as String
    }

    static func getUInt32Property(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &addr) else { return nil }
        var val: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &val) == noErr else {
            return nil
        }
        return val
    }

    static func isPropertySettable(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(objectID, &addr, &settable) == noErr else {
            return false
        }
        return settable.boolValue
    }

    @discardableResult
    static func setUInt32Property(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        value: UInt32
    ) -> OSStatus {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var val = value
        let size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(objectID, &addr, 0, nil, size, &val)
    }

    static func getOutputStreamCount(_ deviceID: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr else {
            return 0
        }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    static func getDeviceInfo(_ deviceID: AudioDeviceID) -> AudioDeviceInfo? {
        guard deviceID != kAudioObjectUnknown else { return nil }
        let name = getStringProperty(deviceID, selector: kAudioDevicePropertyDeviceNameCFString) ?? "Unknown"
        let uid = getStringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID) ?? ""
        let transportType = getUInt32Property(deviceID, selector: kAudioDevicePropertyTransportType) ?? 0
        let outStreams = getOutputStreamCount(deviceID)
        let running = (getUInt32Property(deviceID, selector: kAudioDevicePropertyDeviceIsRunningSomewhere) ?? 0) != 0
        let muteState = getUInt32Property(
            deviceID,
            selector: kAudioDevicePropertyMute,
            scope: kAudioObjectPropertyScopeOutput
        )
        let muteSettable = isPropertySettable(
            deviceID,
            selector: kAudioDevicePropertyMute,
            scope: kAudioObjectPropertyScopeOutput
        )
        return AudioDeviceInfo(
            id: deviceID,
            name: name,
            uid: uid,
            transportType: transportType,
            outputStreamCount: outStreams,
            isRunningSomewhere: running,
            muteState: muteState,
            isMuteSettable: muteSettable
        )
    }

    static func getAllOutputDevices() -> [AudioDeviceInfo] {
        return getAllDeviceIDs()
            .compactMap { getDeviceInfo($0) }
            .filter { $0.outputStreamCount > 0 }
    }

    static func getDefaultOutputDevice() -> AudioDeviceID {
        return getUInt32Property(systemObject, selector: kAudioHardwarePropertyDefaultOutputDevice) ?? kAudioObjectUnknown
    }

    static func getDefaultSystemOutputDevice() -> AudioDeviceID {
        return getUInt32Property(systemObject, selector: kAudioHardwarePropertyDefaultSystemOutputDevice) ?? kAudioObjectUnknown
    }

    @discardableResult
    static func setDefaultOutputDevice(_ deviceID: AudioDeviceID) -> OSStatus {
        return setUInt32Property(systemObject, selector: kAudioHardwarePropertyDefaultOutputDevice, value: deviceID)
    }

    @discardableResult
    static func setDefaultSystemOutputDevice(_ deviceID: AudioDeviceID) -> OSStatus {
        return setUInt32Property(systemObject, selector: kAudioHardwarePropertyDefaultSystemOutputDevice, value: deviceID)
    }

    static func isTargetDevice(_ info: AudioDeviceInfo, filter: String?) -> Bool {
        if let filter = filter, !filter.isEmpty {
            return info.name.localizedCaseInsensitiveContains(filter)
                || info.uid.localizedCaseInsensitiveContains(filter)
        }
        return info.isUSB
    }

    static func findMatchingOutputDevices(filter: String?) -> [AudioDeviceInfo] {
        return getAllOutputDevices().filter { isTargetDevice($0, filter: filter) }
    }

    static func findTargetOutputDevice(filter: String?) -> AudioDeviceInfo? {
        let matches = findMatchingOutputDevices(filter: filter)
        let defaultOut = getDefaultOutputDevice()
        if let activeDefault = matches.first(where: { $0.id == defaultOut }) {
            return activeDefault
        }
        return matches.first
    }

    static func findFallbackOutputDevice(excluding targetID: AudioDeviceID, filter: String?) -> AudioDeviceInfo? {
        let outputs = getAllOutputDevices()
        let nonMatching = outputs.filter { $0.id != targetID && !isTargetDevice($0, filter: filter) }
        let candidates = nonMatching.isEmpty ? outputs.filter { $0.id != targetID } : nonMatching

        if let builtIn = candidates.first(where: { $0.isBuiltIn }) {
            return builtIn
        }
        return candidates.first
    }
}

// MARK: - Guard Controller

final class USBAudioGuard {
    private let deviceFilter: String?

    private let stateQueue = DispatchQueue(label: "com.ilmimris.usb-audio-guard.state")
    private let logReadQueue = DispatchQueue(label: "com.ilmimris.usb-audio-guard.logread")
    private let signalQueue = DispatchQueue(label: "com.ilmimris.usb-audio-guard.signal")
    private let logProcLock = NSLock()

    private var activeKeepAliveDevice: AudioDeviceID = kAudioObjectUnknown
    private var activeIOProcID: AudioDeviceIOProcID?
    private var isSleeping = false
    private var isRecovering = false
    private var isShuttingDown = false

    private var pendingEvalWorkItem: DispatchWorkItem?
    private var lastRecoveryTime: Date = .distantPast
    private var recoveryTimestamps: [Date] = []

    private var logProcess: Process?
    private var logBuffer = Data()
    private var listenersInstalled = false

    private var signalSources: [DispatchSourceSignal] = []

    // CoreAudio listener blocks (retained for process lifetime)
    private var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?

    init(deviceFilter: String?) {
        self.deviceFilter = deviceFilter
    }

    func runDaemon() {
        let filterDesc = deviceFilter.map { "filter=\"\($0)\"" } ?? "filter=all-USB-outputs"
        logMsg("usb-audio-guard starting (Layer 1 keep-alive + Layer 2 usbaudiod monitor, \(filterDesc))")
        installSignalHandlers()
        installCoreAudioListeners()
        installPowerObservers()
        startLogStreamMonitor()

        stateQueue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.evaluateKeepAliveState(reason: "startup")
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.run()
    }

    // MARK: - CLI Commands

    static func printStatus(deviceFilter: String?) {
        let defaultOut = CoreAudioHelper.getDefaultOutputDevice()
        let defaultSys = CoreAudioHelper.getDefaultSystemOutputDevice()
        let outputs = CoreAudioHelper.getAllOutputDevices()
        let matches = CoreAudioHelper.findMatchingOutputDevices(filter: deviceFilter)
        let activeTarget = CoreAudioHelper.findTargetOutputDevice(filter: deviceFilter)
        let fallback = CoreAudioHelper.findFallbackOutputDevice(
            excluding: activeTarget?.id ?? kAudioObjectUnknown,
            filter: deviceFilter
        )

        let defOutInfo = outputs.first(where: { $0.id == defaultOut })
        let defSysInfo = outputs.first(where: { $0.id == defaultSys })

        print("Target Filter:         \(deviceFilter ?? "Any USB audio output")")
        print("Default Output:        \(defOutInfo?.name ?? "None") (ID=\(defaultOut), UID=\(defOutInfo?.uid ?? "-"))")
        print("Default System Output: \(defSysInfo?.name ?? "None") (ID=\(defaultSys), UID=\(defSysInfo?.uid ?? "-"))")
        if matches.isEmpty {
            print("Target USB Devices:    None connected")
        } else {
            for (idx, dev) in matches.enumerated() {
                let prefix = idx == 0 ? "Target USB Devices:    " : "                       "
                let isDef = dev.id == defaultOut ? " [default]" : ""
                print("\(prefix)\(dev.name)\(isDef) (ID=\(dev.id), running=\(dev.isRunningSomewhere), UID=\(dev.uid))")
            }
        }
        if let fb = fallback {
            let muteDesc = fb.muteState.map { "\($0)" } ?? "N/A"
            print("Fallback Device:       \(fb.name) (ID=\(fb.id), mute=\(muteDesc), muteSettable=\(fb.isMuteSettable), UID=\(fb.uid))")
        } else {
            print("Fallback Device:       None")
        }
    }

    func resetNow() -> Int32 {
        var exitCode: Int32 = 0
        stateQueue.sync {
            let ok = self.performRecoveryLocked(reason: "--reset-now", bypassRateLimit: true, reattachKeepAlive: false)
            exitCode = ok ? 0 : 1
        }
        return exitCode
    }

    // MARK: - Signals

    private func installSignalHandlers() {
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signal(SIGUSR1, SIG_IGN)

        for sig in [SIGINT, SIGTERM] {
            let src = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
            src.setEventHandler { [weak self] in
                guard let self = self else { exit(0) }
                // Terminate log stream child immediately so it is never orphaned.
                self.stopLogStreamMonitor()
                let done = DispatchSemaphore(value: 0)
                self.stateQueue.async {
                    self.shutdownLocked(signalNumber: sig)
                    done.signal()
                }
                _ = done.wait(timeout: .now() + 1.5)
                exit(0)
            }
            src.resume()
            signalSources.append(src)
        }

        let usr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: stateQueue)
        usr1.setEventHandler { [weak self] in
            guard let self = self, !self.isShuttingDown else { return }
            logMsg("Received SIGUSR1; triggering recovery test")
            _ = self.performRecoveryLocked(reason: "SIGUSR1", bypassRateLimit: true)
        }
        usr1.resume()
        signalSources.append(usr1)
    }

    private func shutdownLocked(signalNumber: Int32) {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        logMsg("Shutting down on signal \(signalNumber)")
        pendingEvalWorkItem?.cancel()
        pendingEvalWorkItem = nil
        stopKeepAliveLocked(reason: "shutdown")
        stopLogStreamMonitor()
        removeCoreAudioListeners()
    }

    // MARK: - CoreAudio & Power Listeners

    private func installCoreAudioListeners() {
        guard !listenersInstalled else { return }
        listenersInstalled = true

        var defaultOutAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleEvaluate(delay: 0.05, reason: "default-output-changed")
        }
        defaultOutputListenerBlock = defBlock
        AudioObjectAddPropertyListenerBlock(CoreAudioHelper.systemObject, &defaultOutAddr, stateQueue, defBlock)

        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self = self, !self.isShuttingDown else { return }
            // Wait ~500ms after USB/device list changes so KVM reconnect enumeration completes cleanly.
            // However, if active keep-alive device disappeared, detach immediately.
            if self.activeKeepAliveDevice != kAudioObjectUnknown {
                let ids = CoreAudioHelper.getAllDeviceIDs()
                if !ids.contains(self.activeKeepAliveDevice) {
                    self.stopKeepAliveLocked(reason: "device-disconnected")
                }
            }
            self.scheduleEvaluate(delay: 0.5, reason: "devices-changed")
        }
        devicesListenerBlock = devBlock
        AudioObjectAddPropertyListenerBlock(CoreAudioHelper.systemObject, &devicesAddr, stateQueue, devBlock)
    }

    private func removeCoreAudioListeners() {
        guard listenersInstalled else { return }
        listenersInstalled = false

        if let defBlock = defaultOutputListenerBlock {
            var defaultOutAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(CoreAudioHelper.systemObject, &defaultOutAddr, stateQueue, defBlock)
            defaultOutputListenerBlock = nil
        }

        if let devBlock = devicesListenerBlock {
            var devicesAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(CoreAudioHelper.systemObject, &devicesAddr, stateQueue, devBlock)
            devicesListenerBlock = nil
        }
    }

    private func installPowerObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            self?.stateQueue.async {
                guard let self = self, !self.isShuttingDown else { return }
                self.isSleeping = true
                logMsg("System going to sleep; releasing keep-alive")
                self.stopKeepAliveLocked(reason: "will-sleep")
            }
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.stateQueue.async {
                guard let self = self, !self.isShuttingDown else { return }
                self.isSleeping = false
                logMsg("System woke from sleep; scheduling keep-alive evaluation")
                self.scheduleEvaluate(delay: 1.0, reason: "did-wake")
            }
        }
    }

    private func scheduleEvaluate(delay: TimeInterval, reason: String) {
        pendingEvalWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.evaluateKeepAliveState(reason: reason)
        }
        pendingEvalWorkItem = item
        stateQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // MARK: - Layer 1: Silent Keep-Alive

    private func evaluateKeepAliveState(reason: String) {
        guard !isShuttingDown else { return }
        if isSleeping || isRecovering {
            stopKeepAliveLocked(reason: isSleeping ? "sleeping" : "recovering")
            return
        }

        let defaultOut = CoreAudioHelper.getDefaultOutputDevice()
        guard let target = CoreAudioHelper.findTargetOutputDevice(filter: deviceFilter),
              target.id == defaultOut else {
            if activeKeepAliveDevice != kAudioObjectUnknown {
                stopKeepAliveLocked(reason: "target-not-default (\(reason))")
            }
            return
        }

        if activeKeepAliveDevice == target.id, activeIOProcID != nil {
            return
        }

        if activeKeepAliveDevice != kAudioObjectUnknown {
            stopKeepAliveLocked(reason: "device-id-changed")
        }

        startKeepAliveLocked(device: target, reason: reason)
    }

    private func startKeepAliveLocked(device: AudioDeviceInfo, reason: String) {
        var procID: AudioDeviceIOProcID?
        let createStatus = AudioDeviceCreateIOProcID(device.id, silentIOProc, nil, &procID)
        guard createStatus == noErr, let validProcID = procID else {
            logMsg("ERROR: AudioDeviceCreateIOProcID failed for \(device.name) (ID=\(device.id)): \(createStatus)")
            return
        }

        let startStatus = AudioDeviceStart(device.id, validProcID)
        guard startStatus == noErr else {
            logMsg("ERROR: AudioDeviceStart failed for \(device.name) (ID=\(device.id)): \(startStatus)")
            AudioDeviceDestroyIOProcID(device.id, validProcID)
            return
        }

        activeKeepAliveDevice = device.id
        activeIOProcID = validProcID
        logMsg("Layer 1 keep-alive attached to \(device.name) (ID=\(device.id), reason=\(reason))")
    }

    private func stopKeepAliveLocked(reason: String) {
        guard activeKeepAliveDevice != kAudioObjectUnknown, let procID = activeIOProcID else {
            activeKeepAliveDevice = kAudioObjectUnknown
            activeIOProcID = nil
            return
        }

        let devID = activeKeepAliveDevice
        activeKeepAliveDevice = kAudioObjectUnknown
        activeIOProcID = nil

        let stopStatus = AudioDeviceStop(devID, procID)
        let destroyStatus = AudioDeviceDestroyIOProcID(devID, procID)
        logMsg("Layer 1 keep-alive detached from ID=\(devID) (reason=\(reason), stop=\(stopStatus), destroy=\(destroyStatus))")
    }

    // MARK: - Layer 2: usbaudiod Overrun Monitor & Auto-Recovery

    private func startLogStreamMonitor() {
        guard !isShuttingDown else { return }
        stopLogStreamMonitor()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        proc.arguments = [
            "stream",
            "--style", "compact",
            "--predicate", "process == \"usbaudiod\" AND composedMessage CONTAINS \"bad status 0xe00002e8\""
        ]

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            if data.isEmpty {
                fh.readabilityHandler = nil
                return
            }
            self?.handleLogData(data)
        }

        proc.terminationHandler = { [weak self] finishedProc in
            handle.readabilityHandler = nil
            self?.stateQueue.async {
                guard let self = self, !self.isShuttingDown else { return }
                logMsg("log stream exited with status \(finishedProc.terminationStatus); restarting in 2s")
                self.stateQueue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    self?.startLogStreamMonitor()
                }
            }
        }

        do {
            try proc.run()
            logProcLock.lock()
            logProcess = proc
            logProcLock.unlock()
            logMsg("Layer 2 log stream monitor started (PID=\(proc.processIdentifier))")
        } catch {
            logMsg("ERROR: failed to launch /usr/bin/log stream: \(error)")
        }
    }

    private func stopLogStreamMonitor() {
        logProcLock.lock()
        let proc = logProcess
        logProcess = nil
        logProcLock.unlock()
        guard let proc = proc else { return }
        if let pipe = proc.standardOutput as? Pipe {
            pipe.fileHandleForReading.readabilityHandler = nil
        }
        proc.terminationHandler = nil
        if proc.isRunning {
            proc.terminate()
        }
    }

    private func handleLogData(_ data: Data) {
        logReadQueue.async { [weak self] in
            guard let self = self else { return }
            self.logBuffer.append(data)
            while let newlineIdx = self.logBuffer.firstIndex(of: 0x0A) {
                let lineData = self.logBuffer.subdata(in: self.logBuffer.startIndex..<newlineIdx)
                self.logBuffer.removeSubrange(self.logBuffer.startIndex...newlineIdx)
                if let line = String(data: lineData, encoding: .utf8),
                   !line.hasPrefix("Filtering the log data"),
                   line.contains("usbaudiod"),
                   line.contains("bad status 0xe00002e8") {
                    self.stateQueue.async {
                        self.handleOverrunDetectedLocked(logLine: line)
                    }
                }
            }
        }
    }

    private func handleOverrunDetectedLocked(logLine: String) {
        guard !isShuttingDown, !isSleeping, !isRecovering else { return }
        let defaultOut = CoreAudioHelper.getDefaultOutputDevice()
        guard let target = CoreAudioHelper.findTargetOutputDevice(filter: deviceFilter),
              target.id == defaultOut else {
            return
        }
        logMsg("Layer 2 detected USB overrun while \(target.name) is default output: \(logLine)")
        _ = performRecoveryLocked(reason: "usbaudiod-0xe00002e8", bypassRateLimit: false)
    }

    private func performRecoveryLocked(reason: String, bypassRateLimit: Bool, reattachKeepAlive: Bool = true) -> Bool {
        let now = Date()
        if !bypassRateLimit {
            if now.timeIntervalSince(lastRecoveryTime) < 5.0 {
                logMsg("Recovery skipped due to 5s cooldown (reason=\(reason))")
                return false
            }
            recoveryTimestamps = recoveryTimestamps.filter { now.timeIntervalSince($0) < 30.0 }
            if recoveryTimestamps.count >= 3 {
                logMsg("Recovery circuit breaker tripped (3 recoveries in 30s); skipping (reason=\(reason))")
                return false
            }
        }

        guard let target = CoreAudioHelper.findTargetOutputDevice(filter: deviceFilter) else {
            logMsg("Recovery aborted: target USB output device not connected (reason=\(reason))")
            return false
        }
        guard let fallback = CoreAudioHelper.findFallbackOutputDevice(excluding: target.id, filter: deviceFilter) else {
            logMsg("Recovery aborted: no fallback output device available (reason=\(reason))")
            return false
        }

        isRecovering = true
        defer { isRecovering = false }

        stopKeepAliveLocked(reason: "recovery-\(reason)")

        let origSystemOut = CoreAudioHelper.getDefaultSystemOutputDevice()
        let shouldToggleSystemOut = (origSystemOut == target.id)

        let wasMuted = fallback.muteState ?? 0
        var didMuteFallback = false
        if fallback.isMuteSettable && wasMuted == 0 {
            let muteStatus = CoreAudioHelper.setUInt32Property(
                fallback.id,
                selector: kAudioDevicePropertyMute,
                scope: kAudioObjectPropertyScopeOutput,
                value: 1
            )
            if muteStatus == noErr {
                didMuteFallback = true
                logMsg("Muted fallback device \(fallback.name) (ID=\(fallback.id)) for silent toggle")
            } else {
                logMsg("Warning: failed to mute fallback device \(fallback.name): \(muteStatus)")
            }
        }

        // Always restore fallback mute state before returning.
        defer {
            if didMuteFallback {
                let restoreStatus = CoreAudioHelper.setUInt32Property(
                    fallback.id,
                    selector: kAudioDevicePropertyMute,
                    scope: kAudioObjectPropertyScopeOutput,
                    value: wasMuted
                )
                logMsg("Restored fallback device \(fallback.name) mute=\(wasMuted) (status=\(restoreStatus))")
            }
        }

        let sw1 = CoreAudioHelper.setDefaultOutputDevice(fallback.id)
        if shouldToggleSystemOut {
            CoreAudioHelper.setDefaultSystemOutputDevice(fallback.id)
        }
        logMsg("Switched Default Output to fallback \(fallback.name) (ID=\(fallback.id), status=\(sw1), reason=\(reason))")

        // Wait 750ms so usbaudiod completes performStopIO and resets USB pipes cleanly.
        Thread.sleep(forTimeInterval: 0.75)

        guard let targetAfter = CoreAudioHelper.findTargetOutputDevice(filter: deviceFilter) else {
            logMsg("Warning: \(target.name) disappeared during recovery wait; leaving fallback active")
            return false
        }

        let sw2 = CoreAudioHelper.setDefaultOutputDevice(targetAfter.id)
        if shouldToggleSystemOut {
            CoreAudioHelper.setDefaultSystemOutputDevice(targetAfter.id)
        }
        logMsg("Switched Default Output back to \(targetAfter.name) (ID=\(targetAfter.id), status=\(sw2))")

        lastRecoveryTime = Date()
        recoveryTimestamps.append(lastRecoveryTime)

        if reattachKeepAlive {
            // Small settle pause before re-engaging Layer 1 keep-alive.
            Thread.sleep(forTimeInterval: 0.15)
            if !isShuttingDown && !isSleeping {
                let curDefault = CoreAudioHelper.getDefaultOutputDevice()
                if curDefault == targetAfter.id {
                    startKeepAliveLocked(device: targetAfter, reason: "post-recovery")
                }
            }
        }
        return sw2 == noErr
    }
}

// MARK: - CLI Parsing & Entrypoint

private struct CLIOptions {
    var showHelp = false
    var showStatus = false
    var resetNow = false
    var deviceFilter: String? = ProcessInfo.processInfo.environment["USB_AUDIO_GUARD_DEVICE"]
}

private func parseArgs() -> CLIOptions {
    var opts = CLIOptions()
    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "--help", "-h":
            opts.showHelp = true
        case "--status":
            opts.showStatus = true
        case "--reset-now":
            opts.resetNow = true
        case "--device":
            if i + 1 < args.count {
                opts.deviceFilter = args[i + 1]
                i += 1
            } else {
                fputs("Error: --device requires a name or UID substring argument\n", stderr)
                exit(2)
            }
        default:
            if arg.hasPrefix("--device=") {
                opts.deviceFilter = String(arg.dropFirst("--device=".count))
            } else {
                fputs("Unknown argument: \(arg)\nUse --help for usage.\n", stderr)
                exit(2)
            }
        }
        i += 1
    }
    return opts
}

private func printHelp() {
    print("""
    usb-audio-guard — macOS workaround for silent USB audio stalls (usbaudiod 0xe00002e8)

    USAGE:
      usb-audio-guard [OPTIONS]

    OPTIONS:
      --device <name>   Match only USB/output devices whose name or UID contains <name>
                        (default: protects any connected USB audio output device;
                         can also be set via USB_AUDIO_GUARD_DEVICE)
      --status          Print current CoreAudio default output, target USB devices,
                        and fallback speaker mute state, then exit
      --reset-now       Perform a one-shot muted fallback output toggle and exit
      -h, --help        Show this help message
    """)
}

private let opts = parseArgs()
if opts.showHelp {
    printHelp()
    exit(0)
} else if opts.showStatus {
    USBAudioGuard.printStatus(deviceFilter: opts.deviceFilter)
    exit(0)
} else if opts.resetNow {
    let guardApp = USBAudioGuard(deviceFilter: opts.deviceFilter)
    exit(guardApp.resetNow())
} else {
    let guardApp = USBAudioGuard(deviceFilter: opts.deviceFilter)
    guardApp.runDaemon()
}
