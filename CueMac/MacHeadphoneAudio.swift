import AppKit
import CoreAudio
import OSLog

/// Keeps Bluetooth headphones in their music playback mode while Cue is open.
/// This chooses an existing microphone; it never opens or records from one.
@MainActor
final class MacHeadphoneAudio {
    static let shared = MacHeadphoneAudio()
    static let enabledKey = "macPreferBuiltInMicrophone"
    private let log = Logger(subsystem: "Cue.Mac", category: "HeadphoneAudio")
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var policy = MacHeadphoneAudioPolicy()
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var terminationObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var isStarted = false

    private init() {}

    func start() {
        guard !isStarted else { return }
        isStarted = true
        for selector in [kAudioHardwarePropertyDefaultInputDevice,
                         kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyDevices] {
            var address = Self.address(selector)
            let callback = Self.listener(self)
            if AudioObjectAddPropertyListenerBlock(system, &address, .main, callback) == noErr {
                listeners.append((address, callback))
            }
        }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
        refresh()
    }

    private nonisolated static func listener(_ owner: MacHeadphoneAudio) -> AudioObjectPropertyListenerBlock {
        { [weak owner] _, _ in Task { @MainActor in owner?.scheduleRefresh() } }
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            self?.refresh()
        }
    }

    func refresh() {
        guard let routes = routes() else { return }
        let enabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        policy.update(routes, enabled: enabled, select: selectInput)
    }

    private func stop() {
        refreshTask?.cancel()
        for (var address, callback) in listeners {
            AudioObjectRemovePropertyListenerBlock(system, &address, .main, callback)
        }
        listeners.removeAll()
        isStarted = false
        if let routes = routes() { policy.restore(routes, select: selectInput) }
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        terminationObserver = nil
    }

    private func selectInput(_ id: UInt32) -> Bool {
        var address = Self.address(kAudioHardwarePropertyDefaultInputDevice)
        var input = id
        let result = AudioObjectSetPropertyData(system, &address, 0, nil,
                                               UInt32(MemoryLayout.size(ofValue: input)), &input)
        if result == noErr {
            log.info("Selected microphone device \(id) without changing headphone output")
        } else {
            log.error("Could not select microphone device \(id): Core Audio status \(result)")
        }
        return result == noErr
    }

    private func routes() -> MacAudioRoutes? {
        guard let input = value(system, kAudioHardwarePropertyDefaultInputDevice),
              let output = value(system, kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        var address = Self.address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        guard size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let result = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, $0.baseAddress!)
        }
        guard result == noErr else { return nil }
        let devices = ids.map { id -> MacAudioDevice in
            let transport: MacAudioDevice.Transport
            switch value(id, kAudioDevicePropertyTransportType) {
            case kAudioDeviceTransportTypeBuiltIn: transport = .builtIn
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: transport = .bluetooth
            default: transport = .other
            }
            var streamAddress = Self.address(kAudioDevicePropertyStreams)
            streamAddress.mScope = kAudioObjectPropertyScopeInput
            var streamSize: UInt32 = 0
            let status = AudioObjectGetPropertyDataSize(id, &streamAddress, 0, nil, &streamSize)
            return MacAudioDevice(id: id, transport: transport, hasInput: status == noErr && streamSize > 0)
        }
        return MacAudioRoutes(input: input, output: output, devices: devices)
    }

    private func value(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = Self.address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private nonisolated static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
