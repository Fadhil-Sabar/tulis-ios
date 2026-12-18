#if canImport(UIKit)
import Foundation
import SwiftUI
import TulisCore

final class SecurityScopedVaultAccess: VaultAccess, @unchecked Sendable {
    private static let keyBookmark = "tulis_vault_bookmark_data"
    private static let keyRootKey = "tulis_vault_root_key"
    private static let keyDisplayName = "tulis_vault_display_name"

    private let lock = NSLock()
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isConfigured: Bool {
        lock.withLock { defaults.data(forKey: Self.keyBookmark) != nil }
    }

    var rootKey: String? {
        lock.withLock { defaults.string(forKey: Self.keyRootKey) }
    }

    var displayName: String? {
        lock.withLock { defaults.string(forKey: Self.keyDisplayName) }
    }

    func saveBookmark(for url: URL) throws -> (resetState: Bool, name: String) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        if !accessed && !FileManager.default.isReadableFile(atPath: url.path) {
            throw VaultAccessError.permissionLost
        }

        let bookmarkData = try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let newRootKey = url.standardizedFileURL.path
        let name = url.lastPathComponent.isEmpty ? "Vault" : url.lastPathComponent

        let resetState: Bool = lock.withLock {
            let previousKey = defaults.string(forKey: Self.keyRootKey)
            defaults.set(bookmarkData, forKey: Self.keyBookmark)
            defaults.set(newRootKey, forKey: Self.keyRootKey)
            defaults.set(name, forKey: Self.keyDisplayName)
            return previousKey != nil && previousKey != newRootKey
        }
        return (resetState, name)
    }

    func clearBookmark() {
        lock.withLock {
            defaults.removeObject(forKey: Self.keyBookmark)
            defaults.removeObject(forKey: Self.keyRootKey)
            defaults.removeObject(forKey: Self.keyDisplayName)
        }
    }

    func withVaultRoot<T: Sendable>(_ body: @Sendable (URL) async throws -> T) async throws -> T {
        guard let bookmarkData = lock.withLock({ defaults.data(forKey: Self.keyBookmark) }) else {
            throw VaultAccessError.notConfigured
        }

        var isStale = false
        let resolvedURL: URL
        do {
            resolvedURL = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            throw VaultAccessError.permissionLost
        }

        let accessed = resolvedURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { resolvedURL.stopAccessingSecurityScopedResource() }
        }

        if !accessed && !FileManager.default.isWritableFile(atPath: resolvedURL.path) {
            throw VaultAccessError.permissionLost
        }

        if isStale {
            if let refreshed = try? resolvedURL.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                lock.withLock {
                    defaults.set(refreshed, forKey: Self.keyBookmark)
                    defaults.set(resolvedURL.standardizedFileURL.path, forKey: Self.keyRootKey)
                    if !resolvedURL.lastPathComponent.isEmpty {
                        defaults.set(resolvedURL.lastPathComponent, forKey: Self.keyDisplayName)
                    }
                }
            }
        }

        return try await body(resolvedURL)
    }
}

private final class VaultObserverToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cleanup: (@Sendable () -> Void)?

    func set(_ cleanup: @escaping @Sendable () -> Void) {
        lock.withLock { self.cleanup = cleanup }
    }

    deinit {
        let block = lock.withLock {
            let current = cleanup
            cleanup = nil
            return current
        }
        block?()
    }
}

@MainActor
final class VaultSyncStore: ObservableObject {
    @Published private(set) var status: VaultSyncStatus
    @Published var pickingVault = false
    @Published var showingVaultSheet = false
    @Published var showingRestoreSheet = false
    @Published var selectedAttention: VaultAttentionItem?
    @Published var errorMessage: String?

    private let access: SecurityScopedVaultAccess
    let engine: VaultSyncEngine
    private let observerToken = VaultObserverToken()

    init(repo: NotebookRepository) {
        let access = SecurityScopedVaultAccess()
        self.access = access
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let engine = VaultSyncEngine(
            repository: repo,
            access: access,
            appVersion: appVersion
        ) { meta, index in
            try await MainActor.run {
                do {
                    return try NotebookExport.render(meta, repository: repo, pdf: false, page: index)
                } catch NotebookExportError.emptyInfiniteNotebook {
                    return nil
                }
            }
        }
        self.engine = engine
        self.status = engine.status()
        let token = engine.addStatusObserver { [weak self] nextStatus in
            Task { @MainActor [weak self] in
                self?.status = nextStatus
            }
        }
        observerToken.set(token)
    }

    var isVaultActive: Bool {
        status.phase == .idle || status.phase == .running
    }

    func requestSync(ids: [String]? = nil, now: Bool = false) {
        engine.requestSync(ids: ids, now: now)
    }

    func handlePickedFolder(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            do {
                let saved = try access.saveBookmark(for: url)
                engine.onVaultConfigured(resetState: saved.resetState)
                status = engine.status()
                engine.requestSync(ids: nil, now: true)
            } catch {
                errorMessage = "Izin ke folder vault gagal disimpan. \(error.localizedDescription)"
            }
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
                return
            }
            errorMessage = "Gagal memilih folder vault. \(error.localizedDescription)"
        }
    }

    func clearVault() {
        access.clearBookmark()
        engine.onVaultCleared()
        status = engine.status()
    }

    func listRestorable() async -> Result<[VaultRestoreItem], VaultAccessError> {
        await engine.listRestorable()
    }

    func restore(id: String, mode: VaultRestoreMode) async -> Result<Void, VaultAccessError> {
        await engine.restore(id: id, mode: mode)
    }

    func resolveConflict(id: String, choice: VaultConflictChoice) async -> Result<Void, VaultAccessError> {
        await engine.resolveConflict(id: id, choice: choice)
    }

    func deleteFromVault(ids: [String]) async -> Result<Void, VaultAccessError> {
        await engine.deleteFromVault(ids: ids)
    }
}
#endif
