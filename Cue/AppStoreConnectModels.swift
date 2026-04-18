//
//  AppStoreConnectModels.swift
//  Cue
//
//  Data models for App Store Connect API responses.
//  Mirrors the subset of schemas used by App-Store-Connect-CLI (rorkai/App-Store-Connect-CLI).
//

import Foundation

// MARK: - Top-level envelopes

struct ASCResponse<T: Decodable>: Decodable {
    let data: T
    let included: [ASCIncluded]?
    let links: ASCLinks?
    let meta: ASCMeta?
}

struct ASCLinks: Decodable {
    let `self`: String?
    let next: String?
}

struct ASCMeta: Decodable {
    let paging: ASCPaging?
}

struct ASCPaging: Decodable {
    let total: Int?
    let limit: Int?
}

struct ASCIncluded: Decodable {
    let id: String
    let type: String
}

// MARK: - Error response

struct ASCErrorResponse: Decodable, Error {
    let errors: [ASCError]
}

struct ASCError: Decodable {
    let id: String?
    let status: String?
    let code: String?
    let title: String
    let detail: String?
}

// MARK: - Apps

struct ASCApp: Decodable, Identifiable, Hashable {
    let id: String
    let type: String
    let attributes: Attributes?

    struct Attributes: Decodable, Hashable {
        let name: String?
        let bundleId: String?
        let sku: String?
        let primaryLocale: String?
        let isOrEverWasMadeForKids: Bool?
        let subscriptionStatusUrl: String?
    }

    var displayName: String { attributes?.name ?? id }
    var bundleId: String { attributes?.bundleId ?? "—" }
}

// MARK: - Builds

struct ASCBuild: Decodable, Identifiable, Hashable {
    let id: String
    let type: String
    let attributes: Attributes?

    struct Attributes: Decodable, Hashable {
        let version: String?
        let uploadedDate: String?
        let expirationDate: String?
        let expired: Bool?
        let processingState: String?
        let usesNonExemptEncryption: Bool?
        let minOsVersion: String?
        let iconAssetToken: IconAssetToken?
    }

    struct IconAssetToken: Decodable, Hashable {
        let templateUrl: String?
        let width: Int?
        let height: Int?
    }

    var version: String { attributes?.version ?? "—" }
    var processingState: String { attributes?.processingState ?? "UNKNOWN" }
    var uploadedDate: Date? {
        guard let raw = attributes?.uploadedDate else { return nil }
        return ASCDateFormatter.shared.date(from: raw)
    }
}

// MARK: - Beta Groups (TestFlight)

struct ASCBetaGroup: Decodable, Identifiable, Hashable {
    let id: String
    let type: String
    let attributes: Attributes?

    struct Attributes: Decodable, Hashable {
        let name: String?
        let isInternalGroup: Bool?
        let publicLinkEnabled: Bool?
        let publicLink: String?
        let publicLinkLimit: Int?
        let publicLinkLimitEnabled: Bool?
        let createdDate: String?
    }

    var name: String { attributes?.name ?? "Unnamed group" }
    var isInternal: Bool { attributes?.isInternalGroup ?? false }
}

// MARK: - Beta Testers

struct ASCBetaTester: Decodable, Identifiable, Hashable {
    let id: String
    let type: String
    let attributes: Attributes?

    struct Attributes: Decodable, Hashable {
        let firstName: String?
        let lastName: String?
        let email: String?
        let inviteType: String?
        let state: String?
    }

    var displayName: String {
        let first = attributes?.firstName ?? ""
        let last = attributes?.lastName ?? ""
        let full = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        return full.isEmpty ? (attributes?.email ?? id) : full
    }

    var email: String { attributes?.email ?? "" }
}

// MARK: - App Store Versions

struct ASCAppStoreVersion: Decodable, Identifiable, Hashable {
    let id: String
    let type: String
    let attributes: Attributes?

    struct Attributes: Decodable, Hashable {
        let platform: String?
        let versionString: String?
        let appStoreState: String?
        let createdDate: String?
        let releaseType: String?
    }

    var versionString: String { attributes?.versionString ?? "—" }
    var state: String { attributes?.appStoreState ?? "UNKNOWN" }
}

// MARK: - Date helpers

/// Thread-safe ISO8601 parser used across all ASC models.
enum ASCDateFormatter {
    static let shared: ISO8601DateFormatter = {
        let df = ISO8601DateFormatter()
        df.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return df
    }()

    static func format(_ date: Date) -> String {
        shared.string(from: date)
    }
}
