//
//  SoundCloudAuthView.swift
//  Cue
//
//  SoundCloud OAuth using Safari
//

import SwiftUI
import AuthenticationServices

struct SoundCloudAuthView: View {
    @Environment(\.dismiss) var dismiss
    @StateObject private var service = SoundCloudService.shared
    @State private var authCoordinator = AuthenticationCoordinator()

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "safari")
                .font(.system(size: 60))
                .foregroundColor(.blue)

            Text("Opening Safari...")
                .font(.title2)
                .fontWeight(.semibold)

            Text("You'll be redirected to Safari to complete authentication")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            ProgressView()
                .scaleEffect(1.2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            startAuthentication()
        }
    }

    private func startAuthentication() {
        guard let authURL = service.getAuthorizationURL() else {
            print("❌ OAuth: Failed to get authorization URL")
            dismiss()
            return
        }

        print("🌐 OAuth: Starting authentication with Safari")

        authCoordinator.authenticate(url: authURL) { success in
            Task {
                if success {
                    print("✅ OAuth: Authentication successful")
                } else {
                    print("❌ OAuth: Authentication failed")
                }
                await MainActor.run {
                    dismiss()
                }
            }
        }
    }
}

// MARK: - Authentication Coordinator

class AuthenticationCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var authSession: ASWebAuthenticationSession?
    private var completion: ((Bool) -> Void)?

    func authenticate(url: URL, completion: @escaping (Bool) -> Void) {
        self.completion = completion

        authSession = ASWebAuthenticationSession(
            url: url,
            callbackURLScheme: "cue"
        ) { [weak self] callbackURL, error in
            guard let self = self else { return }

            if let error = error {
                print("❌ OAuth: Authentication failed - \(error.localizedDescription)")
                Task { @MainActor in
                    self.completion?(false)
                }
                return
            }

            guard let callbackURL = callbackURL else {
                print("❌ OAuth: No callback URL received")
                Task { @MainActor in
                    self.completion?(false)
                }
                return
            }

            print("✅ OAuth: Callback received - \(callbackURL.absoluteString)")

            Task {
                let success = await SoundCloudService.shared.handleCallback(url: callbackURL)
                await MainActor.run {
                    self.completion?(success)
                }
            }
        }

        authSession?.presentationContextProvider = self
        authSession?.prefersEphemeralWebBrowserSession = false // Allow using saved cookies/passwords
        authSession?.start()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // Get the first window from the connected scenes
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first else {
            // Fallback - create a new window for the scene
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                return UIWindow(windowScene: scene)
            }
            fatalError("Unable to find a valid window scene")
        }
        return window
    }
}
