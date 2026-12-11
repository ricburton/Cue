import Foundation

extension Notification.Name {
    static let cueShowVideoMixes = Notification.Name("CueShowVideoMixes")
    static let cueShowLibraryPlayer = Notification.Name("CueShowLibraryPlayer")
    static let cuePlaybackFocusChanged = Notification.Name("CuePlaybackFocusChanged")
}

@MainActor
enum CuePlaybackFocus {
    enum Source: String { case library, soundcloud, photos, youtube, audio }
    private(set) static var current: Source?
    static func claim(_ source: Source) {
        guard current != source else { return }
        current = source
        UserDefaults.standard.set(source.rawValue, forKey: "CueLastPlaybackSource")
        NotificationCenter.default.post(name: .cuePlaybackFocusChanged, object: source.rawValue)
    }
}
