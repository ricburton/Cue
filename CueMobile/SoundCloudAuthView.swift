import AuthenticationServices
import SwiftUI

struct SoundCloudAuthView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var coordinator = AuthenticationCoordinator()
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let error {
                    ContentUnavailableView {
                        Label("Couldn’t connect SoundCloud", systemImage: "waveform")
                    } description: { Text(error) } actions: {
                        Button("Try again") { start() }
                    }
                } else {
                    ProgressView("Connecting to SoundCloud…")
                }
            }
            .navigationTitle("Connect SoundCloud")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() } }
        }
        .onAppear { start() }
        .onDisappear { coordinator.cancel() }
    }

    private func start() {
        error = nil
        do {
            let url = try SoundCloudService.shared.getAuthorizationURL()
            try coordinator.authenticate(url: url) { callback, sessionError in
                Task { @MainActor in
                    if (sessionError as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                        dismiss()
                    } else if let callback, await SoundCloudService.shared.handleCallback(url: callback) {
                        dismiss()
                    } else {
                        error = sessionError?.localizedDescription ?? SoundCloudError.authFailed.localizedDescription
                    }
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

@MainActor
private final class AuthenticationCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var window: UIWindow?

    func authenticate(url: URL, completion: @escaping (URL?, Error?) -> Void) throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first else { throw SoundCloudError.authFailed }
        self.window = window
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "cue", completionHandler: completion)
        session.presentationContextProvider = self
        self.session = session
        guard session.start() else { throw SoundCloudError.authFailed }
    }

    func cancel() {
        session?.cancel()
        session = nil
        SoundCloudService.shared.cancelAuthorization()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }
}
