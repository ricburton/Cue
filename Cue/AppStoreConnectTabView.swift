//
//  AppStoreConnectTabView.swift
//  Cue
//
//  UI for browsing apps, builds, TestFlight groups and App Store versions
//  via the App Store Connect API. Inspired by App-Store-Connect-CLI
//  (asc apps list / asc builds list / asc testflight …).
//

import SwiftUI

struct AppStoreConnectTabView: View {
    @ObservedObject private var service = AppStoreConnectService.shared

    @State private var apps: [ASCApp] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showingAuth = false

    var body: some View {
        NavigationStack {
            Group {
                if !service.isAuthenticated {
                    signInPrompt
                } else if isLoading && apps.isEmpty {
                    ProgressView("Loading apps…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, apps.isEmpty {
                    errorState(errorMessage)
                } else {
                    appsList
                }
            }
            .navigationTitle("App Store Connect")
            .toolbar {
                if service.isAuthenticated {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                Task { await loadApps() }
                            } label: {
                                Label("Refresh", systemImage: "arrow.clockwise")
                            }
                            if let name = service.credentials?.name {
                                Section("Signed in as \(name)") {
                                    Button(role: .destructive) {
                                        service.signOut()
                                        apps = []
                                    } label: {
                                        Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .sheet(isPresented: $showingAuth) {
                AppStoreConnectAuthView()
            }
            .task {
                if service.isAuthenticated && apps.isEmpty {
                    await loadApps()
                }
            }
            .onChange(of: service.isAuthenticated) { _, authed in
                if authed {
                    Task { await loadApps() }
                }
            }
        }
    }

    // MARK: - Subviews

    private var signInPrompt: some View {
        VStack(spacing: 20) {
            Image(systemName: "app.badge.checkmark")
                .font(.system(size: 60))
                .foregroundStyle(.blue)
            Text("App Store Connect")
                .font(.title2).fontWeight(.semibold)
            Text("Sign in with an App Store Connect API key to browse your apps, builds, and TestFlight beta groups.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button {
                showingAuth = true
            } label: {
                Label("Sign In", systemImage: "key.fill")
                    .font(.headline)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 50))
                .foregroundStyle(.orange)
            Text("Couldn't load apps")
                .font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button {
                Task { await loadApps() }
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var appsList: some View {
        List {
            if apps.isEmpty {
                Text("No apps found for this account.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(apps) { app in
                    NavigationLink {
                        ASCAppDetailView(app: app)
                    } label: {
                        appRow(app)
                    }
                }
            }
        }
        .refreshable {
            await loadApps()
        }
    }

    private func appRow(_ app: ASCApp) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(app.displayName)
                .font(.headline)
            Text(app.bundleId)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Loading

    private func loadApps() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            apps = try await service.listApps()
            print("✅ ASC: Loaded \(apps.count) apps")
        } catch {
            errorMessage = error.localizedDescription
            print("❌ ASC: Load apps failed - \(error)")
        }
    }
}

// MARK: - App detail

struct ASCAppDetailView: View {
    let app: ASCApp
    @ObservedObject private var service = AppStoreConnectService.shared

    @State private var builds: [ASCBuild] = []
    @State private var betaGroups: [ASCBetaGroup] = []
    @State private var versions: [ASCAppStoreVersion] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section("App") {
                LabeledContent("Name", value: app.displayName)
                LabeledContent("Bundle ID", value: app.bundleId)
                if let sku = app.attributes?.sku { LabeledContent("SKU", value: sku) }
                if let locale = app.attributes?.primaryLocale { LabeledContent("Primary Locale", value: locale) }
            }

            Section("Builds") {
                if isLoading && builds.isEmpty {
                    ProgressView()
                } else if builds.isEmpty {
                    Text("No builds found.").foregroundStyle(.secondary)
                } else {
                    ForEach(builds) { build in
                        buildRow(build)
                    }
                }
            }

            Section("TestFlight Beta Groups") {
                if isLoading && betaGroups.isEmpty {
                    ProgressView()
                } else if betaGroups.isEmpty {
                    Text("No beta groups.").foregroundStyle(.secondary)
                } else {
                    ForEach(betaGroups) { group in
                        NavigationLink {
                            ASCBetaGroupDetailView(group: group)
                        } label: {
                            betaGroupRow(group)
                        }
                    }
                }
            }

            Section("App Store Versions") {
                if isLoading && versions.isEmpty {
                    ProgressView()
                } else if versions.isEmpty {
                    Text("No versions submitted.").foregroundStyle(.secondary)
                } else {
                    ForEach(versions) { version in
                        versionRow(version)
                    }
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(app.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadDetails() }
        .refreshable { await loadDetails() }
    }

    private func buildRow(_ build: ASCBuild) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(build.version)
                    .font(.subheadline).fontWeight(.medium)
                HStack(spacing: 6) {
                    Text(build.processingState)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(processingColor(build.processingState).opacity(0.15))
                        .foregroundStyle(processingColor(build.processingState))
                        .clipShape(Capsule())
                    if let date = build.uploadedDate {
                        Text(date, style: .date)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if build.attributes?.expired == true {
                Text("Expired")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func betaGroupRow(_ group: ASCBetaGroup) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.name).font(.subheadline)
                Text(group.isInternal ? "Internal" : "External")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if group.attributes?.publicLinkEnabled == true {
                Image(systemName: "link").foregroundStyle(.blue)
            }
        }
    }

    private func versionRow(_ version: ASCAppStoreVersion) -> some View {
        HStack {
            Text(version.versionString)
                .font(.subheadline).fontWeight(.medium)
            Spacer()
            Text(version.state)
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.blue.opacity(0.15))
                .foregroundStyle(.blue)
                .clipShape(Capsule())
        }
    }

    private func processingColor(_ state: String) -> Color {
        switch state.uppercased() {
        case "VALID": return .green
        case "PROCESSING": return .orange
        case "FAILED", "INVALID": return .red
        default: return .secondary
        }
    }

    private func loadDetails() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        async let buildsTask = service.listBuilds(appID: app.id)
        async let groupsTask = service.listBetaGroups(appID: app.id)
        async let versionsTask = service.listAppStoreVersions(appID: app.id)

        do {
            let (b, g, v) = try await (buildsTask, groupsTask, versionsTask)
            builds = b
            betaGroups = g
            versions = v
        } catch {
            errorMessage = error.localizedDescription
            print("❌ ASC: Load details failed - \(error)")
        }
    }
}

// MARK: - Beta group detail

struct ASCBetaGroupDetailView: View {
    let group: ASCBetaGroup
    @ObservedObject private var service = AppStoreConnectService.shared

    @State private var testers: [ASCBetaTester] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section("Group") {
                LabeledContent("Name", value: group.name)
                LabeledContent("Type", value: group.isInternal ? "Internal" : "External")
                if let link = group.attributes?.publicLink {
                    LabeledContent("Public Link", value: link)
                }
            }

            Section("Testers (\(testers.count))") {
                if isLoading && testers.isEmpty {
                    ProgressView()
                } else if testers.isEmpty {
                    Text("No testers.").foregroundStyle(.secondary)
                } else {
                    ForEach(testers) { tester in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tester.displayName)
                                .font(.subheadline)
                            if !tester.email.isEmpty {
                                Text(tester.email)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage).font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(group.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadTesters() }
        .refreshable { await loadTesters() }
    }

    private func loadTesters() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            testers = try await service.listBetaTesters(betaGroupID: group.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

#Preview {
    AppStoreConnectTabView()
}
