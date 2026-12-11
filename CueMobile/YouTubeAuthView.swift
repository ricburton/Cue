//
//  YouTubeAuthView.swift
//  Cue
//
//  YouTube OAuth using Safari (ASWebAuthenticationSession)
//

import SwiftUI
import AuthenticationServices

struct YouTubeAuthView: View {
    @Environment(\.dismiss) var dismiss
    @StateObject private var authService = YouTubeAuthService.shared
    @State private var authCoordinator = YouTubeAuthCoordinator()
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 24) {
            if let error = errorMessage {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 60))
                    .foregroundColor(.red)

                Text("Authentication Failed")
                    .font(.title2)
                    .fontWeight(.semibold)

                Text(error)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                Button("Try Again") {
                    errorMessage = nil
                    startAuthentication()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Image(systemName: "safari")
                    .font(.system(size: 60))
                    .foregroundColor(.blue)

                Text("Connecting to YouTube...")
                    .font(.title2)
                    .fontWeight(.semibold)

                Text("You'll be redirected to sign in with your Google account")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                ProgressView()
                    .scaleEffect(1.2)
            }

            Button("Cancel") {
                dismiss()
            }
            .foregroundColor(.secondary)
            .padding(.top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { startAuthentication() }
        .onDisappear {
            authCoordinator.cancel()
            authService.cancelAuthorization()
        }
    }

    private func startAuthentication() {
        guard let authURL = authService.getAuthorizationURL() else {
            errorMessage = "Missing YouTube OAuth Client ID. Add YouTubeOAuthClientID to Secrets.plist"
            return
        }

        print("YouTube Auth: Starting authentication with Safari")

        let callbackScheme = authService.callbackURLScheme
        print("YouTube Auth: Using callback scheme: \(callbackScheme)")

        authCoordinator.authenticate(url: authURL, callbackScheme: callbackScheme) { success, error in
            Task {
                if success {
                    print("YouTube Auth: Authentication successful")
                    // Fetch liked videos immediately after auth
                    await authService.fetchLikedMixes()
                } else {
                    print("YouTube Auth: Authentication failed")
                    if let error = error {
                        await MainActor.run {
                            self.errorMessage = error
                        }
                        return
                    }
                }
                await MainActor.run {
                    dismiss()
                }
            }
        }
    }
}

// MARK: - YouTube Authentication Coordinator

class YouTubeAuthCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var authSession: ASWebAuthenticationSession?
    private var window: UIWindow?
    private var completion: ((Bool, String?) -> Void)?

    func authenticate(url: URL, callbackScheme: String, completion: @escaping (Bool, String?) -> Void) {
        self.completion = completion

        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first else {
            completion(false, "Bring Cue to the foreground to connect YouTube.")
            return
        }
        self.window = window

        authSession = ASWebAuthenticationSession(
            url: url,
            callbackURLScheme: callbackScheme
        ) { [weak self] callbackURL, error in
            guard let self = self else { return }

            if let error = error as? ASWebAuthenticationSessionError {
                if error.code == .canceledLogin {
                    print("YouTube Auth: User cancelled login")
                    Task { @MainActor in
                        self.completion?(false, nil) // No error message for user cancel
                    }
                    return
                }
                print("YouTube Auth: Authentication error - \(error.localizedDescription)")
                Task { @MainActor in
                    self.completion?(false, error.localizedDescription)
                }
                return
            }

            if let error = error {
                print("YouTube Auth: Authentication failed - \(error.localizedDescription)")
                Task { @MainActor in
                    self.completion?(false, error.localizedDescription)
                }
                return
            }

            guard let callbackURL = callbackURL else {
                print("YouTube Auth: No callback URL received")
                Task { @MainActor in
                    self.completion?(false, "No response from Google")
                }
                return
            }



            // Check for errors in the callback
            if let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
               let errorParam = components.queryItems?.first(where: { $0.name == "error" })?.value {
                print("YouTube Auth: Error in callback: \(errorParam)")
                Task { @MainActor in
                    self.completion?(false, "Google returned an error: \(errorParam)")
                }
                return
            }

            Task {
                let success = await YouTubeAuthService.shared.handleCallback(url: callbackURL)
                await MainActor.run {
                    self.completion?(success, success ? nil : "Failed to exchange authorization code")
                }
            }
        }

        authSession?.presentationContextProvider = self
        authSession?.prefersEphemeralWebBrowserSession = false
        if authSession?.start() != true { completion(false, "Couldn’t open Google sign-in.") }
    }

    func cancel() {
        completion = nil
        authSession?.cancel()
        authSession = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }
}
