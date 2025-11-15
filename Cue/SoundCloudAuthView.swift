//
//  SoundCloudAuthView.swift
//  Cue
//
//  SoundCloud OAuth WebView
//

import SwiftUI
import WebKit

struct SoundCloudAuthView: View {
    @Environment(\.dismiss) var dismiss
    @StateObject private var service = SoundCloudService.shared
    @State private var isLoading = true
    
    var body: some View {
        NavigationStack {
            ZStack {
                if let url = service.getAuthorizationURL() {
                    SoundCloudWebView(
                        url: url,
                        isLoading: $isLoading,
                        onCallback: { callbackURL in
                            Task {
                                let success = await service.handleCallback(url: callbackURL)
                                await MainActor.run {
                                    if success {
                                        dismiss()
                                    }
                                }
                            }
                        }
                    )
                }
                
                if isLoading {
                    ProgressView()
                        .scaleEffect(1.5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.3))
                }
            }
            .navigationTitle("Connect SoundCloud")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
    }
}

struct SoundCloudWebView: UIViewRepresentable {
    let url: URL
    @Binding var isLoading: Bool
    let onCallback: (URL) -> Void
    
    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading, onCallback: onCallback)
    }
    
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()

        // Enable JavaScript (required for OAuth)
        configuration.preferences.javaScriptEnabled = true

        // Allow popups for third-party OAuth (Google, Facebook, etc.)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        // Set background to avoid white screen
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground

        print("🌐 OAuth: Loading initial URL - \(url.absoluteString)")
        webView.load(URLRequest(url: url))
        return webView
    }
    
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    
    class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var isLoading: Bool
        let onCallback: (URL) -> Void
        var popupWebView: WKWebView?

        init(isLoading: Binding<Bool>, onCallback: @escaping (URL) -> Void) {
            self._isLoading = isLoading
            self.onCallback = onCallback
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            print("🌐 OAuth: Started loading - \(webView.url?.absoluteString ?? "unknown")")
            isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            print("✅ OAuth: Finished loading - \(webView.url?.absoluteString ?? "unknown")")
            isLoading = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            print("❌ OAuth: Navigation failed - \(error.localizedDescription)")
            isLoading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            print("❌ OAuth: Provisional navigation failed - \(error.localizedDescription)")
            isLoading = false
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            print("🔍 OAuth: Navigating to - \(url.absoluteString)")

            // Check for callback URL
            if url.scheme == "cue", url.host == "soundcloud" {
                print("✅ OAuth: Callback detected - \(url.absoluteString)")
                onCallback(url)
                decisionHandler(.cancel)
                return
            }

            decisionHandler(.allow)
        }

        // MARK: - WKUIDelegate (for popup windows)

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            print("🪟 OAuth: Popup requested for - \(navigationAction.request.url?.absoluteString ?? "unknown")")

            // Handle popup windows (Google/Facebook OAuth)
            if navigationAction.targetFrame == nil {
                print("🔄 OAuth: Loading popup URL in main webView")
                // Load the URL in the main webView instead of creating a popup
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            print("⚠️ OAuth: Alert - \(message)")
            completionHandler()
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            print("❓ OAuth: Confirm - \(message)")
            completionHandler(true)
        }
    }
}