import CoreAudio
import Foundation

public struct OutputDeviceSnapshot: Equatable, Sendable {
    public let deviceID: AudioObjectID
    public let deviceUID: String
    public let deviceName: String
    public let isRunning: Bool
    public let hasOtherActiveOutputProcesses: Bool
    public let nominalSampleRate: Double

    public init(
        deviceID: AudioObjectID,
        deviceUID: String,
        deviceName: String,
        isRunning: Bool,
        hasOtherActiveOutputProcesses: Bool? = nil,
        nominalSampleRate: Double
    ) {
        self.deviceID = deviceID
        self.deviceUID = deviceUID
        self.deviceName = deviceName
        self.isRunning = isRunning
        self.hasOtherActiveOutputProcesses = hasOtherActiveOutputProcesses ?? isRunning
        self.nominalSampleRate = nominalSampleRate
    }
}

public protocol OutputDeviceMonitoring: AnyObject, Sendable {
    func start(onChange: @escaping @Sendable (OutputDeviceSnapshot) -> Void) -> OutputDeviceSnapshot
    func currentSnapshot() -> OutputDeviceSnapshot
    func stop()
}

public final class DefaultOutputMonitor: OutputDeviceMonitoring, @unchecked Sendable {
    private let queue = DispatchQueue(label: "ai.hexly.veil.output.monitor")
    private var onChange: (@Sendable (OutputDeviceSnapshot) -> Void)?
    private var defaultDeviceBlock: AudioObjectPropertyListenerBlock?
    private var isRunningBlock: AudioObjectPropertyListenerBlock?
    private var sampleRateBlock: AudioObjectPropertyListenerBlock?
    private var observedDeviceID: AudioObjectID = kAudioObjectUnknown
    private var lastSnapshot: OutputDeviceSnapshot?

    public init() {}

    deinit {
        stop()
    }

    public func start(onChange: @escaping @Sendable (OutputDeviceSnapshot) -> Void) -> OutputDeviceSnapshot {
        queue.sync {
            self.onChange = onChange
            let initial = querySnapshotLocked()
            self.lastSnapshot = initial
            installSystemListenerLocked()
            rebindDeviceListenersLocked(deviceID: initial.deviceID)
            return initial
        }
    }

    public func currentSnapshot() -> OutputDeviceSnapshot {
        queue.sync {
            let snapshot = querySnapshotLocked()
            self.lastSnapshot = snapshot
            return snapshot
        }
    }

    public func stop() {
        queue.sync {
            removeDeviceListenersLocked()
            if let block = defaultDeviceBlock {
                var address = AudioObjectPropertyAddress(
                    mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject),
                    &address,
                    queue,
                    block
                )
                defaultDeviceBlock = nil
            }
            onChange = nil
        }
    }

    private func installSystemListenerLocked() {
        guard defaultDeviceBlock == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleChangeLocked(rebindDevice: true)
        }
        defaultDeviceBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            queue,
            block
        )
    }

    private func removeDeviceListenersLocked() {
        guard observedDeviceID != kAudioObjectUnknown else { return }
        if let block = isRunningBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &addr, queue, block)
            isRunningBlock = nil
        }
        if let block = sampleRateBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &addr, queue, block)
            sampleRateBlock = nil
        }
        observedDeviceID = kAudioObjectUnknown
    }

    private func rebindDeviceListenersLocked(deviceID: AudioObjectID) {
        removeDeviceListenersLocked()
        guard deviceID != kAudioObjectUnknown else { return }

        var runningAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let runningBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleChangeLocked(rebindDevice: false)
        }
        if AudioObjectAddPropertyListenerBlock(deviceID, &runningAddr, queue, runningBlock) == noErr {
            isRunningBlock = runningBlock
        }

        var rateAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let rateBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleChangeLocked(rebindDevice: false)
        }
        if AudioObjectAddPropertyListenerBlock(deviceID, &rateAddr, queue, rateBlock) == noErr {
            sampleRateBlock = rateBlock
        }

        observedDeviceID = deviceID
    }

    private func handleChangeLocked(rebindDevice: Bool) {
        let snapshot = querySnapshotLocked()
        if rebindDevice || snapshot.deviceID != observedDeviceID {
            rebindDeviceListenersLocked(deviceID: snapshot.deviceID)
        }
        if snapshot != lastSnapshot {
            lastSnapshot = snapshot
            onChange?(snapshot)
        }
    }

    private func querySnapshotLocked() -> OutputDeviceSnapshot {
        let deviceID = Self.defaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown else {
            return OutputDeviceSnapshot(
                deviceID: kAudioObjectUnknown,
                deviceUID: "",
                deviceName: "无输出设备",
                isRunning: false,
                hasOtherActiveOutputProcesses: false,
                nominalSampleRate: 48_000
            )
        }
        let running = Self.isDeviceRunningSomewhere(deviceID)
        return OutputDeviceSnapshot(
            deviceID: deviceID,
            deviceUID: Self.deviceStringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID) ?? "",
            deviceName: Self.deviceStringProperty(deviceID, selector: kAudioDevicePropertyDeviceNameCFString) ?? "Default Output",
            isRunning: running,
            hasOtherActiveOutputProcesses: Self.hasOtherActiveOutputProcesses(fallback: running),
            nominalSampleRate: Self.nominalSampleRate(deviceID)
        )
    }

    public static func hasOtherActiveOutputProcesses(fallback: Bool) -> Bool {
        var listSize: UInt32 = 0
        var listAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddress,
            0,
            nil,
            &listSize
        ) == noErr, listSize > 0 else {
            return fallback
        }

        let count = Int(listSize) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddress,
            0,
            nil,
            &listSize,
            &objects
        ) == noErr else {
            return fallback
        }

        let selfPID = getpid()
        for obj in objects {
            var isOut: UInt32 = 0
            var outSize = UInt32(MemoryLayout<UInt32>.size)
            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(obj, &outAddr, 0, nil, &outSize, &isOut) == noErr,
                  isOut != 0 else {
                continue
            }
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectGetPropertyData(obj, &pidAddr, 0, nil, &pidSize, &pid) == noErr,
               pid == selfPID {
                continue
            }
            return true
        }
        return false
    }

    public static func defaultOutputDeviceID() -> AudioObjectID {
        var deviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : kAudioObjectUnknown
    }

    public static func deviceStringProperty(_ deviceID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let value = cfStr?.takeRetainedValue() else { return nil }
        return value as String
    }

    public static func isDeviceRunningSomewhere(_ deviceID: AudioObjectID) -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &running)
        return status == noErr && running != 0
    }

    public static func nominalSampleRate(_ deviceID: AudioObjectID) -> Double {
        var rate: Float64 = 48_000
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        return status == noErr && rate > 0 ? rate : 48_000
    }
}
