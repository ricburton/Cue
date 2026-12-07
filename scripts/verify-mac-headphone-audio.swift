import Foundation

@main struct Tests {
    static let headset = MacAudioDevice(id: 1, transport: .bluetooth, hasInput: true)
    static let builtin = MacAudioDevice(id: 2, transport: .builtIn, hasInput: true)
    static let usb = MacAudioDevice(id: 3, transport: .other, hasInput: true)
    static let speakers = MacAudioDevice(id: 4, transport: .builtIn, hasInput: false)

    static func main() {
        var policy = MacHeadphoneAudioPolicy()
        var input: UInt32 = 1
        var writes: [UInt32] = []
        var devices = [headset, builtin, usb, speakers]
        func routes(output: UInt32 = 1) -> MacAudioRoutes {
            MacAudioRoutes(input: input, output: output, devices: devices)
        }
        func select(_ id: UInt32) -> Bool { input = id; writes.append(id); return true }

        policy.update(routes(), enabled: true, select: select)
        precondition(input == 2 && writes == [2], "Bluetooth mic should use the built-in input")
        policy.update(routes(), enabled: true, select: select)
        precondition(writes == [2], "No redundant writes or route feedback loop")
        input = 1 // macOS picked the headset again after a reconnection.
        policy.update(routes(), enabled: true, select: select)
        precondition(input == 2)
        policy.update(routes(), enabled: false, select: select)
        precondition(input == 1, "Disabling restores the borrowed input")

        policy.update(routes(), enabled: true, select: select)
        input = 3 // User takes over with a USB microphone.
        policy.update(routes(), enabled: true, select: select)
        policy.restore(routes(), select: select)
        precondition(input == 3, "Never override or restore over a user's dedicated mic")

        input = 1
        policy.update(routes(output: 4), enabled: true, select: select)
        precondition(input == 1, "Non-Bluetooth output does not change the input")
        policy.update(routes(), enabled: true, select: select)
        policy.update(routes(output: 4), enabled: true, select: select)
        precondition(input == 1, "Leaving Bluetooth output releases the borrowed input")

        devices = [headset, usb, speakers]
        policy.update(routes(), enabled: true, select: select)
        precondition(input == 1, "Missing built-in microphone is a no-op")
        devices = [headset, builtin, usb, speakers]
        policy.update(routes(), enabled: true, select: { _ in false })
        policy.restore(routes(), select: select)
        precondition(input == 1, "A rejected write must not claim ownership")

        policy.update(routes(), enabled: true, select: select)
        devices = [builtin, usb, speakers] // Headset disconnected before quit.
        let beforeRestore = writes.count
        policy.restore(routes(output: 4), select: select)
        precondition(input == 2 && writes.count == beforeRestore, "Never restore a missing device")

        policy = MacHeadphoneAudioPolicy()
        devices = [headset, builtin, usb, speakers]
        input = 2 // Already the user's preferred microphone before Cue starts.
        policy.update(routes(), enabled: true, select: select)
        policy.restore(routes(), select: select)
        precondition(input == 2, "An existing built-in preference survives quitting")
        print("PASS: Bluetooth selection, reconnect repair, no feedback loop, opt-out restore, USB mic preservation, speaker route, missing hardware, rejected writes, quit cleanup")
    }
}
