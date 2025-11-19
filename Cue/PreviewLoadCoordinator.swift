import Foundation

actor PreviewLoadCoordinator {
    static let shared = PreviewLoadCoordinator()

    struct Token: Hashable {
        let id: UUID
        let assetIdentifier: String
    }

    private let maxConcurrentLoads = 3
    private var activeTokens: [UUID: String] = [:]
    private var waiters: [(assetIdentifier: String, continuation: CheckedContinuation<Token, Never>)] = []

    private init() {}

    func acquireSlot(for assetIdentifier: String) async -> Token {
        if activeTokens.count < maxConcurrentLoads {
            let token = Token(id: UUID(), assetIdentifier: assetIdentifier)
            activeTokens[token.id] = assetIdentifier
            return token
        }

        return await withCheckedContinuation { continuation in
            waiters.append((assetIdentifier, continuation))
        }
    }

    func release(_ token: Token) {
        guard activeTokens.removeValue(forKey: token.id) != nil else { return }
        guard !waiters.isEmpty else { return }

        let next = waiters.removeFirst()
        let token = Token(id: UUID(), assetIdentifier: next.assetIdentifier)
        activeTokens[token.id] = next.assetIdentifier
        next.continuation.resume(returning: token)
    }

    func cancelWait(for assetIdentifier: String) {
        waiters.removeAll { waiter in
            if waiter.assetIdentifier == assetIdentifier {
                waiter.continuation.resume(returning: Token(id: UUID(), assetIdentifier: assetIdentifier))
                return true
            }
            return false
        }
    }
}
