import Foundation

struct MacAudioDevice: Equatable {
    enum Transport: Equatable { case builtIn, bluetooth, other }
    let id: UInt32
    let transport: Transport
    let hasInput: Bool
}

struct MacAudioRoutes {
    let input: UInt32
    let output: UInt32
    let devices: [MacAudioDevice]
}

/// Core Audio's default input is system-wide. Borrow it only for a Bluetooth
/// headset, preserve dedicated microphones, and undo only our own selection.
struct MacHeadphoneAudioPolicy {
    private var originalInput: UInt32?
    private var selectedInput: UInt32?

    mutating func update(_ routes: MacAudioRoutes, enabled: Bool, select: (UInt32) -> Bool) {
        if let selectedInput, routes.input != selectedInput,
           routes.devices.first(where: { $0.id == routes.input })?.transport != .bluetooth {
            // A manual choice of a USB/other microphone takes ownership back.
            originalInput = nil
            self.selectedInput = nil
        }
        guard enabled,
              routes.devices.first(where: { $0.id == routes.output })?.transport == .bluetooth else {
            restore(routes, select: select)
            return
        }
        guard routes.devices.first(where: { $0.id == routes.input })?.transport == .bluetooth,
              let microphone = routes.devices.first(where: { $0.transport == .builtIn && $0.hasInput }) else { return }
        guard select(microphone.id) else { return }
        if originalInput == nil { originalInput = routes.input }
        selectedInput = microphone.id
    }

    mutating func restore(_ routes: MacAudioRoutes, select: (UInt32) -> Bool) {
        defer { originalInput = nil; selectedInput = nil }
        guard routes.input == selectedInput, let originalInput,
              routes.devices.contains(where: { $0.id == originalInput && $0.hasInput }) else { return }
        _ = select(originalInput)
    }
}
