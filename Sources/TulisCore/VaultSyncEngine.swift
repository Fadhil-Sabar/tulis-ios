import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum VaultSyncPhase: String, Equatable, Sendable {
    case notConfigured
    case needRepick
    case idle
    case running
}

public enum VaultRestoreState: Int, Equatable, Sendable, Comparable {
    case new = 0
    case different = 1
    case same = 2

    public static func < (lhs: VaultRestoreState, rhs: VaultRestoreState) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct VaultRestoreItem: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let pageCount: Int
    public let folderPath: String
    public let state: VaultRestoreState
    public let modifiedAtMs: Int64

    public init(
        id: String,
        title: String,
        pageCount: Int,
        folderPath: String,
        state: VaultRestoreState,
        modifiedAtMs: Int64
    ) {
        self.id = id
        self.title = title
        self.pageCount = pageCount
        self.folderPath = folderPath
        self.state = state
        self.modifiedAtMs = modifiedAtMs
    }
}

public enum VaultRestoreMode: Equatable, Sendable {
    case replace
    case copy
}

public enum VaultAttentionKind: Equatable, Sendable {
    case vaultNewer
    case conflict
    case vaultCorrupt
    case other
}

public struct VaultAttentionItem: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let reason: String
    public let kind: VaultAttentionKind

    public init(id: String, title: String, reason: String, kind: VaultAttentionKind) {
        self.id = id
        self.title = title
        self.reason = reason
        self.kind = kind
    }
}

public enum VaultConflictChoice: Equatable, Sendable {
    case useLocal
    case useVault
    case keepBoth
}

public struct VaultSyncStatus: Equatable, Sendable {
    public let phase: VaultSyncPhase
    public let vaultName: String?
    public let lastSuccessAt: Int64
    public let pending: Int
    public let attention: [VaultAttentionItem]
    public let lastError: String?

    public init(
        phase: VaultSyncPhase,
        vaultName: String?,
        lastSuccessAt: Int64,
        pending: Int,
        attention: [VaultAttentionItem],
        lastError: String?
    ) {
        self.phase = phase
        self.vaultName = vaultName
        self.lastSuccessAt = lastSuccessAt
        self.pending = pending
        self.attention = attention
        self.lastError = lastError
    }
}

public enum VaultAccessError: Error, LocalizedError, Equatable, Sendable {
    case notConfigured
    case permissionLost
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Belum ada vault yang dipilih."
        case .permissionLost:
            return "Izin ke vault hilang."
        case .message(let text):
            return text
        }
    }
}

public protocol VaultAccess: Sendable {
    var isConfigured: Bool { get }
    var rootKey: String? { get }
    var displayName: String? { get }
    func withVaultRoot<T: Sendable>(_ body: @Sendable (URL) async throws -> T) async throws -> T
}

public final class LocalFolderVaultAccess: VaultAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var rootURL: URL?

    public init(rootURL: URL? = nil) {
        self.rootURL = rootURL
    }

    public var isConfigured: Bool {
        lock.withLock { rootURL != nil }
    }

    public var rootKey: String? {
        lock.withLock { rootURL?.standardizedFileURL.path }
    }

    public var displayName: String? {
        lock.withLock { rootURL?.lastPathComponent }
    }

    public func setRootURL(_ url: URL?) {
        lock.withLock { rootURL = url }
    }

    public func withVaultRoot<T: Sendable>(_ body: @Sendable (URL) async throws -> T) async throws -> T {
        guard let url = lock.withLock({ rootURL }) else {
            throw VaultAccessError.notConfigured
        }
        return try await body(url)
    }
}

public typealias VaultPageRenderer = @Sendable (NotebookMeta, Int) async throws -> Data?

public final class VaultSyncEngine: @unchecked Sendable {
    public static let defaultDebounceNanoseconds: UInt64 = 3_000_000_000

    private static let stateFileName = "vault-state.json"
    private static let fallbackMessage = "Penyedia berkas tidak mendukung ganti nama (tulis tidak atomik)"
    private static let vaultNotReadyMessage = "Vault belum siap"
    private static let noteReadLimit = 4 * 1024 * 1024
    private static let metaFingerprintKeys = [
        "title", "mode", "paper", "paperSpacing", "orientation", "folderId", "pageCount",
    ]

    public struct NotebookState: Codable, Equatable, Sendable {
        public var hash: String
        public var fp: String
        public var mod: Int64
        public var size: Int64
        public var at: Int64
        public var md: String?
        public var pg: String?

        public init(
            hash: String,
            fp: String,
            mod: Int64,
            size: Int64,
            at: Int64,
            md: String? = nil,
            pg: String? = nil
        ) {
            self.hash = hash
            self.fp = fp
            self.mod = mod
            self.size = size
            self.at = at
            self.md = md
            self.pg = pg
        }
    }

    private struct PersistedState: Codable {
        var root: String
        var lastSuccessAt: Int64?
        var nb: [String: NotebookState]
    }

    private struct VaultEntry {
        let url: URL
        let name: String
        let isDirectory: Bool
        let modifiedMs: Int64
        let size: Int64
    }

    public let repository: NotebookRepository
    public let stateFileURL: URL
    public let access: any VaultAccess
    private let pageRenderer: VaultPageRenderer
    private let appVersion: String
    private let debounceNanoseconds: UInt64

    private let stateLock = NSRecursiveLock()
    private let operationGate = AsyncSerialGate()

    private var pendingIds: [String] = []
    private var pendingSet = Set<String>()
    private var allPending = false
    private var running = false
    private var remaining = 0
    private var lastError: String?
    private var lastSuccessAt: Int64 = 0
    private var needRepick = false
    private var cachedVaultName: String?
    private var attentionOrder: [String] = []
    private var attentionMap: [String: VaultAttentionItem] = [:]
    private var debounceTask: Task<Void, Never>?
    private var activeSyncTask: Task<Void, Never>?
    private var observers: [UUID: @Sendable (VaultSyncStatus) -> Void] = [:]

    public init(
        repository: NotebookRepository,
        stateFileURL: URL? = nil,
        access: any VaultAccess,
        appVersion: String = "",
        debounceNanoseconds: UInt64 = defaultDebounceNanoseconds,
        pageRenderer: @escaping VaultPageRenderer
    ) {
        self.repository = repository
        self.stateFileURL = stateFileURL ?? repository.rootURL.appendingPathComponent(Self.stateFileName)
        self.access = access
        self.appVersion = appVersion
        self.debounceNanoseconds = debounceNanoseconds
        self.pageRenderer = pageRenderer
        if let rootKey = access.rootKey, let loaded = Self.readPersistedState(at: self.stateFileURL, rootKey: rootKey) {
            self.lastSuccessAt = loaded.lastSuccessAt ?? 0
        }
    }

    public func status() -> VaultSyncStatus {
        stateLock.withLock {
            let currentPhase = computePhaseLocked()
            return VaultSyncStatus(
                phase: currentPhase,
                vaultName: cachedVaultName ?? access.displayName,
                lastSuccessAt: lastSuccessAt,
                pending: pendingIds.count + remaining,
                attention: attentionOrder.compactMap { attentionMap[$0] },
                lastError: lastError
            )
        }
    }

    public func attentionItems() -> [VaultAttentionItem] {
        stateLock.withLock {
            attentionOrder.compactMap { attentionMap[$0] }
        }
    }

    @discardableResult
    public func addStatusObserver(_ observer: @escaping @Sendable (VaultSyncStatus) -> Void) -> @Sendable () -> Void {
        let id = UUID()
        stateLock.withLock {
            observers[id] = observer
        }
        return { [weak self] in
            self?.stateLock.withLock {
                _ = self?.observers.removeValue(forKey: id)
            }
        }
    }

    public func onVaultConfigured(resetState: Bool) {
        stateLock.withLock {
            debounceTask?.cancel()
            debounceTask = nil
            needRepick = false
            lastError = nil
            cachedVaultName = access.displayName
            pendingIds.removeAll()
            pendingSet.removeAll()
            allPending = false
            attentionOrder.removeAll()
            attentionMap.removeAll()
            if resetState {
                lastSuccessAt = 0
                try? FileManager.default.removeItem(at: stateFileURL)
            } else if let rootKey = access.rootKey,
                      let loaded = Self.readPersistedState(at: stateFileURL, rootKey: rootKey) {
                lastSuccessAt = loaded.lastSuccessAt ?? lastSuccessAt
            }
        }
        publishStatus()
    }

    public func onVaultCleared() {
        stateLock.withLock {
            debounceTask?.cancel()
            debounceTask = nil
            pendingIds.removeAll()
            pendingSet.removeAll()
            allPending = false
            remaining = 0
            lastError = nil
            lastSuccessAt = 0
            needRepick = false
            cachedVaultName = nil
            attentionOrder.removeAll()
            attentionMap.removeAll()
            try? FileManager.default.removeItem(at: stateFileURL)
        }
        publishStatus()
    }

    public func requestSync(ids: [String]? = nil, now: Bool = false) {
        var shouldStart = false
        let delay = debounceNanoseconds
        stateLock.withLock {
            let current = computePhaseLocked()
            guard current != .notConfigured && current != .needRepick else { return }
            if let ids {
                for id in ids where !pendingSet.contains(id) {
                    pendingSet.insert(id)
                    pendingIds.append(id)
                }
            } else {
                allPending = true
                pendingIds.removeAll()
                pendingSet.removeAll()
            }
            debounceTask?.cancel()
            debounceTask = nil
            if now || delay == 0 {
                shouldStart = !running
            } else {
                debounceTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: delay)
                    guard !Task.isCancelled else { return }
                    self?.triggerRunIfNeeded()
                }
            }
        }
        publishStatus()
        if shouldStart {
            triggerRunIfNeeded()
        }
    }

    public func syncNow(ids: [String]? = nil) async {
        let shouldProceed: Bool = stateLock.withLock {
            let current = computePhaseLocked()
            guard current != .notConfigured && current != .needRepick else { return false }
            if let ids {
                for id in ids where !pendingSet.contains(id) {
                    pendingSet.insert(id)
                    pendingIds.append(id)
                }
            } else {
                allPending = true
                pendingIds.removeAll()
                pendingSet.removeAll()
            }
            debounceTask?.cancel()
            debounceTask = nil
            return true
        }
        guard shouldProceed else { return }
        publishStatus()
        triggerRunIfNeeded()
        while true {
            let task = stateLock.withLock { activeSyncTask }
            if let task {
                await task.value
            }
            let morePending = stateLock.withLock { !running && (allPending || !pendingIds.isEmpty) }
            if !morePending { break }
            triggerRunIfNeeded()
        }
    }

    public func listRestorable() async -> Result<[VaultRestoreItem], VaultAccessError> {
        await operationGate.run {
            await self.listRestorableInternal()
        }
    }

    public func restore(id: String, mode: VaultRestoreMode) async -> Result<Void, VaultAccessError> {
        let result: Result<Void, VaultAccessError> = await operationGate.run {
            await self.restoreInternal(id: id, mode: mode)
        }
        if case .success = result {
            await syncNow(ids: nil)
        }
        return result
    }

    public func resolveConflict(id: String, choice: VaultConflictChoice) async -> Result<Void, VaultAccessError> {
        let outcome: (result: Result<Void, VaultAccessError>, pushId: String?) = await operationGate.run {
            switch choice {
            case .useVault:
                let r = await self.restoreInternal(id: id, mode: .replace)
                if case .success = r {
                    self.setAttention(id: id, item: nil)
                }
                return (r, nil)
            case .keepBoth:
                let copyResult = await self.restoreInternal(id: id, mode: .copy)
                guard case .success = copyResult else { return (copyResult, nil) }
                let localResult = await self.prepareUseLocalInternal(id: id)
                if case .success = localResult {
                    return (localResult, id)
                }
                return (localResult, nil)
            case .useLocal:
                let localResult = await self.prepareUseLocalInternal(id: id)
                if case .success = localResult {
                    return (localResult, id)
                }
                return (localResult, nil)
            }
        }
        if case .success = outcome.result {
            if let pushId = outcome.pushId {
                await syncNow(ids: [pushId])
            } else {
                await syncNow(ids: nil)
            }
        } else {
            publishStatus()
        }
        return outcome.result
    }

    public func deleteFromVault(ids: [String]) async -> Result<Void, VaultAccessError> {
        let result: Result<Void, VaultAccessError> = await operationGate.run {
            await self.deleteFromVaultInternal(ids: ids)
        }
        publishStatus()
        return result
    }

    public func persistedStateForTesting(rootKey: String) -> [String: NotebookState] {
        Self.readPersistedState(at: stateFileURL, rootKey: rootKey)?.nb ?? [:]
    }

    // MARK: - Run Loop

    private func triggerRunIfNeeded() {
        let work: (snapshot: [String]?, startTask: Bool) = stateLock.withLock {
            let current = computePhaseLocked()
            guard current != .notConfigured && current != .needRepick else { return (nil, false) }
            guard !running, (allPending || !pendingIds.isEmpty) else { return (nil, false) }
            let snapshot: [String]? = allPending ? nil : pendingIds
            if allPending {
                attentionOrder.removeAll()
                attentionMap.removeAll()
            }
            pendingIds.removeAll()
            pendingSet.removeAll()
            allPending = false
            running = true
            lastError = nil
            return (snapshot, true)
        }
        guard work.startTask else { return }
        publishStatus()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.operationGate.run {
                await self.processSync(ids: work.snapshot)
            }
            self.finishRun()
        }
        stateLock.withLock {
            activeSyncTask = task
        }
    }

    private func finishRun() {
        var shouldRestart = false
        stateLock.withLock {
            running = false
            remaining = 0
            activeSyncTask = nil
            if lastError == nil && !needRepick {
                lastSuccessAt = Self.nowMillis()
                if let rootKey = access.rootKey {
                    let nb = Self.readPersistedState(at: stateFileURL, rootKey: rootKey)?.nb ?? [:]
                    try? savePersistedState(rootKey: rootKey, nb: nb, lastSuccessAt: lastSuccessAt)
                }
            }
            let current = computePhaseLocked()
            shouldRestart = (current == .idle) && (allPending || !pendingIds.isEmpty)
        }
        publishStatus()
        if shouldRestart {
            triggerRunIfNeeded()
        }
    }

    private func processSync(ids: [String]?) async {
        guard let expectedRootKey = access.rootKey else {
            stateLock.withLock { needRepick = true }
            return
        }
        do {
            try await access.withVaultRoot { rootURL in
                try Self.verifyReadableDirectory(rootURL)
                let rootName = rootURL.lastPathComponent
                self.stateLock.withLock {
                    if !rootName.isEmpty {
                        self.cachedVaultName = rootName
                    }
                }
                let tulisDir = try Self.ensureDir(parent: rootURL, name: "Tulis")
                let dataDir = try Self.ensureDir(parent: tulisDir, name: "_data")
                var files = Dictionary(
                    uniqueKeysWithValues: try Self.listChildren(in: dataDir).map { ($0.name, $0) }
                )
                var nb = Self.readPersistedState(at: self.stateFileURL, rootKey: expectedRootKey)?.nb ?? [:]
                let todo = ids ?? self.repository.list().map(\.id)
                self.stateLock.withLock { self.remaining = todo.count }
                for id in todo {
                    guard self.access.rootKey == expectedRootKey else { break }
                    do {
                        try await self.syncOne(
                            id: id,
                            rootKey: expectedRootKey,
                            tulisDir: tulisDir,
                            dataDir: dataDir,
                            files: &files,
                            nb: &nb
                        )
                    } catch {
                        if Self.isPermissionError(error) {
                            throw error
                        }
                        self.noteError(Self.describe(error))
                    }
                    self.stateLock.withLock {
                        self.remaining = max(0, self.remaining - 1)
                    }
                }
            }
        } catch {
            if Self.isPermissionError(error) {
                stateLock.withLock { needRepick = true }
            } else {
                noteError(Self.describe(error))
            }
        }
    }

    private func syncOne(
        id: String,
        rootKey: String,
        tulisDir: URL,
        dataDir: URL,
        files: inout [String: VaultEntry],
        nb: inout [String: NotebookState]
    ) async throws {
        guard Self.isValidNotebookId(id) else { throw VaultAccessError.message("ID catatan tidak valid") }
        let name = "\(id).tulis"
        let prevName = ".\(name).prev"
        let dir = repository.notebookDir(id: id)
        setAttention(id: id, item: nil)
        guard FileManager.default.fileExists(atPath: repository.metaFile(id: id).path) else {
            return
        }

        if files[name] == nil, let prev = files[prevName] {
            let restoredURL = dataDir.appendingPathComponent(name)
            do {
                try FileManager.default.moveItem(at: prev.url, to: restoredURL)
                files.removeValue(forKey: prevName)
                if let entry = Self.entryFor(url: restoredURL) {
                    files[name] = entry
                }
            } catch {
                if Self.isPermissionError(error) { throw error }
                throw VaultAccessError.message("Gagal memulihkan berkas vault")
            }
        }

        let state = nb[id]
        let vf = files[name]
        let fp = try fingerprint(id: id, dir: dir)

        if let state, let vf, state.fp == fp, vf.modifiedMs == state.mod, vf.size == state.size {
            if state.md == nil {
                try await publishQuietly(id: id, rootKey: rootKey, tulisDir: tulisDir, nb: &nb, hash: state.hash)
            }
            return
        }

        let localHash = try NotebookArchive.contentHash(directory: dir)

        guard let vf else {
            try await push(id: id, rootKey: rootKey, tulisDir: tulisDir, dataDir: dataDir, files: &files, nb: &nb, fp: fp)
            return
        }

        let title = repository.readMeta(id: id)?.title ?? id
        let unchanged = (state != nil && vf.modifiedMs == state!.mod && vf.size == state!.size)
        let vaultHash: String? = unchanged ? state?.hash : Self.remoteHash(at: vf.url)

        guard let vaultHash else {
            setAttention(id: id, item: VaultAttentionItem(id: id, title: title, reason: "Berkas vault rusak", kind: .vaultCorrupt))
            return
        }

        if !vaultHash.hasPrefix(NotebookArchive.hashPrefix) {
            setAttention(id: id, item: VaultAttentionItem(id: id, title: title, reason: "Format cadangan tidak dikenal", kind: .conflict))
        } else if vaultHash == localHash {
            let previousFp = state?.fp
            nb[id] = NotebookState(
                hash: localHash,
                fp: fp,
                mod: vf.modifiedMs,
                size: vf.size,
                at: state?.at ?? Self.nowMillis(),
                md: state?.md,
                pg: state?.pg
            )
            try savePersistedState(rootKey: rootKey, nb: nb)
            if state?.md == nil || previousFp != fp {
                try await publishQuietly(id: id, rootKey: rootKey, tulisDir: tulisDir, nb: &nb, hash: localHash)
            }
        } else if vaultHash == state?.hash {
            try await push(id: id, rootKey: rootKey, tulisDir: tulisDir, dataDir: dataDir, files: &files, nb: &nb, fp: fp)
        } else if localHash == state?.hash {
            setAttention(id: id, item: VaultAttentionItem(id: id, title: title, reason: "Vault lebih baru", kind: .vaultNewer))
        } else {
            setAttention(id: id, item: VaultAttentionItem(id: id, title: title, reason: "Berbeda di vault dan lokal", kind: .conflict))
        }
    }

    private func push(
        id: String,
        rootKey: String,
        tulisDir: URL,
        dataDir: URL,
        files: inout [String: VaultEntry],
        nb: inout [String: NotebookState],
        fp: String
    ) async throws {
        guard let meta = repository.readMeta(id: id) else { return }
        let name = "\(id).tulis"
        let tmpZip = FileManager.default.temporaryDirectory
            .appendingPathComponent("tulis-vault-push-\(UUID().uuidString)-\(name)")
        defer { try? FileManager.default.removeItem(at: tmpZip) }

        let dir = repository.notebookDir(id: id)
        try NotebookArchive.pack(
            directory: dir,
            folderPath: repository.folderPath(folderId: meta.folderId),
            appVersion: appVersion,
            to: tmpZip
        )
        guard let hash = NotebookArchive.readManifest(from: tmpZip)?.hash else {
            throw VaultAccessError.message("Arsip lokal tidak terbaca")
        }
        guard try fingerprint(id: id, dir: dir) == fp else {
            requestSync(ids: [id])
            return
        }
        let targetURL = dataDir.appendingPathComponent(name)
        let fallback = try Self.writeAtomic(from: tmpZip, to: targetURL, files: &files)
        if fallback {
            noteError(Self.fallbackMessage)
        }
        guard let after = Self.entryFor(url: targetURL) else {
            throw VaultAccessError.message("Berkas vault hilang setelah ditulis")
        }
        files[name] = after
        let old = nb[id]
        nb[id] = NotebookState(
            hash: hash,
            fp: fp,
            mod: after.modifiedMs,
            size: after.size,
            at: Self.nowMillis(),
            md: old?.md,
            pg: old?.pg
        )
        try savePersistedState(rootKey: rootKey, nb: nb)
        try await publishQuietly(id: id, rootKey: rootKey, tulisDir: tulisDir, nb: &nb, hash: hash)
    }

    private func publishQuietly(
        id: String,
        rootKey: String,
        tulisDir: URL,
        nb: inout [String: NotebookState],
        hash: String
    ) async throws {
        do {
            try await publishView(id: id, rootKey: rootKey, tulisDir: tulisDir, nb: &nb, hash: hash)
        } catch {
            if Self.isPermissionError(error) { throw error }
            noteError(Self.describe(error))
        }
    }

    private func publishView(
        id: String,
        rootKey: String,
        tulisDir: URL,
        nb: inout [String: NotebookState],
        hash: String
    ) async throws {
        guard let state = nb[id], let meta = repository.readMeta(id: id) else { return }
        let dir = repository.notebookDir(id: id)
        let pageCount = meta.mode == .infinite ? 1 : meta.pageCount
        let assetsRoot = try Self.ensureDir(parent: tulisDir, name: "_assets")
        let assetDir = try Self.ensureDir(parent: assetsRoot, name: id)
        var assetFiles = Dictionary(
            uniqueKeysWithValues: try Self.listChildren(in: assetDir).map { ($0.name, $0) }
        )
        let prev = state.pg?.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        let styleKey = "\(meta.paperStyle.jsonName):\(String(format: "%.2f", meta.paperSpacing)):\(meta.orientation.jsonName)"
        var pg: [String] = []
        pg.reserveCapacity(pageCount)
        var embeds: [String] = []
        embeds.reserveCapacity(pageCount)

        for i in 0..<pageCount {
            let pageURL = dir.appendingPathComponent("page_\(i).bin")
            let part: String
            if let attrs = try? FileManager.default.attributesOfItem(atPath: pageURL.path) {
                let len = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let mod = Self.millis(from: attrs[.modificationDate] as? Date)
                part = "\(len):\(mod):\(styleKey)"
            } else {
                part = "missing:\(styleKey)"
            }
            let imageName = VaultMarkdown.imageName(i)
            let isFresh = (prev != nil && i < prev!.count && prev![i] == part && assetFiles[imageName] != nil)
            let present: Bool
            if isFresh {
                present = true
            } else {
                present = try await renderAndWritePage(
                    meta: meta,
                    index: i,
                    assetDir: assetDir,
                    assetFiles: &assetFiles
                )
            }
            pg.append(present ? part : "")
            if present {
                embeds.append("![](_assets/\(id)/\(imageName))")
            }
        }

        let folder = repository.folderPath(folderId: meta.folderId).map(\.name).joined(separator: "/")
        var listing = Dictionary(
            uniqueKeysWithValues: try Self.listChildren(in: tulisDir).map { ($0.name, $0) }
        )
        let base = VaultMarkdown.fileName(meta.title, id: id, disambiguate: false)
        let alt = VaultMarkdown.fileName(meta.title, id: id, disambiguate: true)

        func lookup(_ name: String) -> VaultEntry? {
            if let exact = listing[name] { return exact }
            return listing.values.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }

        let ours: VaultEntry? = state.md.flatMap { name in
            guard let entry = listing[name], Self.ownedBy(id: id, entry: entry) else { return nil }
            return entry
        }
        let baseEntry = lookup(base)
        let wanted = (baseEntry == nil || Self.ownedBy(id: id, entry: baseEntry!)) ? base : alt
        let wantedEntry = lookup(wanted)
        let taken = wantedEntry != nil && !Self.ownedBy(id: id, entry: wantedEntry!)

        var pickName: String?
        var pickEntry: VaultEntry?
        if let ours {
            if !taken && wanted != ours.name {
                let targetURL = tulisDir.appendingPathComponent(wanted)
                if (try? FileManager.default.moveItem(at: ours.url, to: targetURL)) != nil,
                   let renamed = Self.entryFor(url: targetURL) {
                    listing.removeValue(forKey: ours.name)
                    listing[renamed.name] = renamed
                    pickName = renamed.name
                    pickEntry = renamed
                } else {
                    pickName = ours.name
                    pickEntry = ours
                }
            } else {
                pickName = ours.name
                pickEntry = ours
            }
        } else if taken {
            setAttention(id: id, item: VaultAttentionItem(id: id, title: meta.title, reason: "Nama catatan bentrok", kind: .other))
        } else {
            pickName = wanted
            pickEntry = wantedEntry
        }

        var mdName: String?
        if let name = pickName {
            let textToWrite: String?
            if let current = pickEntry {
                if let existing = Self.readNote(at: current.url) {
                    switch VaultMarkdown.merge(
                        existing: existing,
                        id: id,
                        updatedAt: meta.updatedAt,
                        pageCount: pageCount,
                        folderPath: folder,
                        hash: hash,
                        embeds: embeds
                    ) {
                    case .ok(let merged):
                        textToWrite = merged
                    case .broken(let reason):
                        setAttention(id: id, item: VaultAttentionItem(id: id, title: meta.title, reason: "Catatan Obsidian rusak: \(reason)", kind: .other))
                        textToWrite = nil
                    case .notOurs:
                        setAttention(id: id, item: VaultAttentionItem(id: id, title: meta.title, reason: "Nama catatan bentrok", kind: .other))
                        textToWrite = nil
                    }
                } else {
                    setAttention(id: id, item: VaultAttentionItem(id: id, title: meta.title, reason: "Nama catatan bentrok", kind: .other))
                    textToWrite = nil
                }
            } else {
                textToWrite = VaultMarkdown.create(
                    id: id,
                    title: meta.title,
                    updatedAt: meta.updatedAt,
                    pageCount: pageCount,
                    folderPath: folder,
                    hash: hash,
                    embeds: embeds
                )
            }

            if let textToWrite {
                let noteURL = tulisDir.appendingPathComponent(name)
                let tmpNote = FileManager.default.temporaryDirectory
                    .appendingPathComponent("tulis-vault-note-\(UUID().uuidString).md")
                defer { try? FileManager.default.removeItem(at: tmpNote) }
                try Data(textToWrite.utf8).write(to: tmpNote)
                if try Self.writeAtomic(from: tmpNote, to: noteURL, files: &listing) {
                    noteError(Self.fallbackMessage)
                }
                mdName = name
            }
        }

        nb[id] = NotebookState(
            hash: state.hash,
            fp: state.fp,
            mod: state.mod,
            size: state.size,
            at: state.at,
            md: mdName,
            pg: pg.joined(separator: ",")
        )
        try savePersistedState(rootKey: rootKey, nb: nb)
    }

    private func renderAndWritePage(
        meta: NotebookMeta,
        index: Int,
        assetDir: URL,
        assetFiles: inout [String: VaultEntry]
    ) async throws -> Bool {
        guard let pngData = try await pageRenderer(meta, index) else {
            return false
        }
        let name = VaultMarkdown.imageName(index)
        let tmpPNG = FileManager.default.temporaryDirectory
            .appendingPathComponent("tulis-vault-png-\(UUID().uuidString)-\(name)")
        defer { try? FileManager.default.removeItem(at: tmpPNG) }
        try pngData.write(to: tmpPNG)
        let targetURL = assetDir.appendingPathComponent(name)
        if try Self.writeAtomic(from: tmpPNG, to: targetURL, files: &assetFiles) {
            noteError(Self.fallbackMessage)
        }
        guard let written = Self.entryFor(url: targetURL) else {
            throw VaultAccessError.message("Berkas PNG hilang setelah ditulis")
        }
        assetFiles[name] = written
        return true
    }

    // MARK: - Restore / Conflict / Delete

    private func listRestorableInternal() async -> Result<[VaultRestoreItem], VaultAccessError> {
        guard readyVaultPhase() else {
            return .failure(.message(Self.vaultNotReadyMessage))
        }
        do {
            let items: [VaultRestoreItem] = try await access.withVaultRoot { rootURL in
                try Self.verifyReadableDirectory(rootURL)
                let tulisURL = rootURL.appendingPathComponent("Tulis", isDirectory: true)
                let dataURL = tulisURL.appendingPathComponent("_data", isDirectory: true)
                guard FileManager.default.fileExists(atPath: dataURL.path) else {
                    return []
                }
                let children = try Self.listChildren(in: dataURL)
                var out: [VaultRestoreItem] = []
                for entry in children {
                    guard !entry.isDirectory,
                          !entry.name.hasPrefix("."),
                          entry.name.hasSuffix(".tulis"),
                          let manifest = NotebookArchive.readManifest(from: entry.url),
                          Self.isValidNotebookId(manifest.id),
                          entry.name == "\(manifest.id).tulis"
                    else { continue }

                    let localMetaExists = FileManager.default.fileExists(
                        atPath: self.repository.metaFile(id: manifest.id).path
                    )
                    let restoreState: VaultRestoreState
                    if !localMetaExists {
                        restoreState = .new
                    } else if (try? NotebookArchive.contentHash(directory: self.repository.notebookDir(id: manifest.id))) == manifest.hash {
                        restoreState = .same
                    } else {
                        restoreState = .different
                    }

                    out.append(
                        VaultRestoreItem(
                            id: manifest.id,
                            title: manifest.title,
                            pageCount: manifest.pageCount,
                            folderPath: manifest.folderPath.map(\.name).joined(separator: " / "),
                            state: restoreState,
                            modifiedAtMs: entry.modifiedMs
                        )
                    )
                }
                return out.sorted {
                    if $0.state != $1.state { return $0.state < $1.state }
                    return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
            }
            return .success(items)
        } catch {
            if Self.isPermissionError(error) {
                stateLock.withLock { needRepick = true }
                publishStatus()
                return .failure(.permissionLost)
            }
            return .failure(.message(Self.describe(error)))
        }
    }

    private func restoreInternal(id: String, mode: VaultRestoreMode) async -> Result<Void, VaultAccessError> {
        guard Self.isValidNotebookId(id) else {
            return .failure(.message("Cadangan tidak valid"))
        }
        guard readyVaultPhase() else {
            return .failure(.message(Self.vaultNotReadyMessage))
        }
        let fm = FileManager.default
        let tempZip = fm.temporaryDirectory.appendingPathComponent("tulis-restore-\(UUID().uuidString)-\(id).tulis")
        let staging = repository.rootURL.appendingPathComponent("restore-staging-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: tempZip)
            try? fm.removeItem(at: staging)
        }

        do {
            try await access.withVaultRoot { rootURL in
                try Self.verifyReadableDirectory(rootURL)
                let backupURL = rootURL
                    .appendingPathComponent("Tulis", isDirectory: true)
                    .appendingPathComponent("_data", isDirectory: true)
                    .appendingPathComponent("\(id).tulis", isDirectory: false)
                guard FileManager.default.fileExists(atPath: backupURL.path) else {
                    throw VaultAccessError.message("Cadangan tidak ditemukan")
                }
                try FileManager.default.copyItem(at: backupURL, to: tempZip)
            }

            let unpacked = try NotebookArchive.unpack(from: tempZip, to: staging)
            guard unpacked.id == id else {
                return .failure(.message("Arsip tidak cocok"))
            }
            let manifestURL = staging.appendingPathComponent("manifest.json")
            if fm.fileExists(atPath: manifestURL.path) {
                try? fm.removeItem(at: manifestURL)
            }
            let thumbWebp = staging.appendingPathComponent("thumb.webp")
            if fm.fileExists(atPath: thumbWebp.path) {
                let thumbPng = staging.appendingPathComponent("thumb.png")
                if fm.fileExists(atPath: thumbPng.path) { try? fm.removeItem(at: thumbPng) }
                try fm.moveItem(at: thumbWebp, to: thumbPng)
            }

            let metaURL = staging.appendingPathComponent("meta.json")
            guard var meta = NotebookMeta.parse(data: try Data(contentsOf: metaURL)),
                  (1...NotebookArchive.maxEntries).contains(meta.pageCount),
                  meta.pageCount == unpacked.pageCount,
                  meta.mode == .paged || meta.pageCount == 1,
                  meta.vpTx.isFinite, meta.vpTy.isFinite
            else {
                return .failure(.message("Metadata arsip tidak valid"))
            }

            meta.lastPage = min(max(meta.lastPage, 0), meta.pageCount - 1)
            if !(0.01...100).contains(meta.vpScale) { meta.vpScale = 1 }

            let targetSummary: NotebookArchiveSummary
            if mode == .copy {
                let newId = UUID().uuidString.lowercased()
                let newTitle = "\(unpacked.title) (dari vault)"
                meta.id = newId
                meta.title = newTitle
                targetSummary = NotebookArchiveSummary(
                    id: newId,
                    title: newTitle,
                    hash: unpacked.hash,
                    pageCount: unpacked.pageCount,
                    folderPath: unpacked.folderPath
                )
            } else {
                targetSummary = unpacked
            }
            try meta.serialize().write(to: metaURL, options: .atomic)

            try repository.installVaultStaging(
                stagingURL: staging,
                summary: targetSummary,
                replaceExisting: mode == .replace
            )
            return .success(())
        } catch {
            if Self.isPermissionError(error) {
                stateLock.withLock { needRepick = true }
                publishStatus()
                return .failure(.permissionLost)
            }
            return .failure(.message(Self.describe(error)))
        }
    }

    private func prepareUseLocalInternal(id: String) async -> Result<Void, VaultAccessError> {
        guard Self.isValidNotebookId(id) else {
            return .failure(.message("ID catatan tidak valid"))
        }
        guard readyVaultPhase(), let rootKey = access.rootKey else {
            return .failure(.message(Self.vaultNotReadyMessage))
        }
        do {
            try await access.withVaultRoot { rootURL in
                try Self.verifyReadableDirectory(rootURL)
                let dataURL = rootURL
                    .appendingPathComponent("Tulis", isDirectory: true)
                    .appendingPathComponent("_data", isDirectory: true)
                let fileURL = dataURL.appendingPathComponent("\(id).tulis", isDirectory: false)
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.dateFormat = "yyyyMMdd-HHmmss"
                    let stamp = formatter.string(from: Date())
                    var backupURL = dataURL.appendingPathComponent("\(id).\(stamp).tulis", isDirectory: false)
                    var suffix = 1
                    while FileManager.default.fileExists(atPath: backupURL.path) {
                        backupURL = dataURL.appendingPathComponent("\(id).\(stamp)-\(suffix).tulis", isDirectory: false)
                        suffix += 1
                    }
                    do {
                        try FileManager.default.moveItem(at: fileURL, to: backupURL)
                    } catch {
                        if Self.isPermissionError(error) { throw error }
                        throw VaultAccessError.message("Gagal menyimpan cadangan vault")
                    }
                }
                var nb = Self.readPersistedState(at: self.stateFileURL, rootKey: rootKey)?.nb ?? [:]
                nb.removeValue(forKey: id)
                try self.savePersistedState(rootKey: rootKey, nb: nb)
                self.setAttention(id: id, item: nil)
            }
            return .success(())
        } catch {
            if Self.isPermissionError(error) {
                stateLock.withLock { needRepick = true }
                return .failure(.permissionLost)
            }
            return .failure(.message(Self.describe(error)))
        }
    }

    private func deleteFromVaultInternal(ids: [String]) async -> Result<Void, VaultAccessError> {
        guard readyVaultPhase(), let rootKey = access.rootKey else {
            return .failure(.message(Self.vaultNotReadyMessage))
        }
        do {
            let firstError: String? = try await access.withVaultRoot { rootURL in
                try Self.verifyReadableDirectory(rootURL)
                let fm = FileManager.default
                let tulisDir = rootURL.appendingPathComponent("Tulis", isDirectory: true)
                let assetsDir = tulisDir.appendingPathComponent("_assets", isDirectory: true)
                let dataDir = tulisDir.appendingPathComponent("_data", isDirectory: true)
                var nb = Self.readPersistedState(at: self.stateFileURL, rootKey: rootKey)?.nb ?? [:]
                var capturedError: String?

                for id in ids where Self.isValidNotebookId(id) {
                    do {
                        if fm.fileExists(atPath: tulisDir.path) {
                            try Self.deleteNoteMarkdown(tulisDir: tulisDir, id: id, knownMd: nb[id]?.md)
                        }
                        let noteAssets = assetsDir.appendingPathComponent(id, isDirectory: true)
                        if fm.fileExists(atPath: noteAssets.path) {
                            try fm.removeItem(at: noteAssets)
                        }
                        if fm.fileExists(atPath: dataDir.path) {
                            try Self.deleteNoteDataFiles(dataDir: dataDir, id: id)
                        }
                        nb.removeValue(forKey: id)
                        try self.savePersistedState(rootKey: rootKey, nb: nb)
                        self.setAttention(id: id, item: nil)
                    } catch {
                        if Self.isPermissionError(error) { throw error }
                        if capturedError == nil {
                            capturedError = Self.describe(error)
                        }
                    }
                }
                return capturedError
            }
            if let firstError {
                return .failure(.message(firstError))
            }
            return .success(())
        } catch {
            if Self.isPermissionError(error) {
                stateLock.withLock { needRepick = true }
                return .failure(.permissionLost)
            }
            return .failure(.message(Self.describe(error)))
        }
    }

    // MARK: - Helpers

    private func computePhaseLocked() -> VaultSyncPhase {
        guard access.isConfigured else { return .notConfigured }
        if needRepick { return .needRepick }
        if running { return .running }
        return .idle
    }

    private func readyVaultPhase() -> Bool {
        stateLock.withLock {
            let current = computePhaseLocked()
            return current == .idle || current == .running
        }
    }

    private func noteError(_ message: String) {
        stateLock.withLock {
            lastError = message
        }
    }

    private func setAttention(id: String, item: VaultAttentionItem?) {
        stateLock.withLock {
            if let item {
                if attentionMap[id] == nil {
                    attentionOrder.append(id)
                }
                attentionMap[id] = item
            } else {
                attentionMap.removeValue(forKey: id)
                attentionOrder.removeAll { $0 == id }
            }
        }
    }

    private func publishStatus() {
        let current = status()
        let snapshot = stateLock.withLock { Array(observers.values) }
        for observer in snapshot {
            observer(current)
        }
    }

    private func savePersistedState(
        rootKey: String,
        nb: [String: NotebookState],
        lastSuccessAt overrideSuccess: Int64? = nil
    ) throws {
        let existingSuccess = overrideSuccess ?? stateLock.withLock { lastSuccessAt }
        let payload = PersistedState(root: rootKey, lastSuccessAt: existingSuccess > 0 ? existingSuccess : nil, nb: nb)
        let data = try JSONEncoder().encode(payload)
        try repository.atomicWrite(to: stateFileURL, data: data)
    }

    private static func readPersistedState(at url: URL, rootKey: String) -> PersistedState? {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PersistedState.self, from: data),
              decoded.root == rootKey
        else { return nil }
        return decoded
    }

    private func fingerprint(id: String, dir: URL) throws -> String {
        let metaData = try Data(contentsOf: dir.appendingPathComponent("meta.json"))
        guard let metaObj = try JSONSerialization.jsonObject(with: metaData) as? [String: Any] else {
            throw VaultAccessError.message("meta.json rusak")
        }
        var lines: [String] = []
        for key in Self.metaFingerprintKeys {
            let valueStr: String
            if let value = metaObj[key] {
                if value is NSNull {
                    valueStr = ""
                } else if let str = value as? String {
                    valueStr = str
                } else if let num = value as? NSNumber {
                    valueStr = num.stringValue
                } else {
                    valueStr = String(describing: value)
                }
            } else {
                valueStr = ""
            }
            lines.append("\(key)=\(valueStr)")
        }
        let folderId = metaObj["folderId"] as? String
        let folderPathString = repository.folderPath(folderId: (folderId?.isEmpty == true) ? nil : folderId)
            .map(\.name)
            .joined(separator: "/")
        lines.append("folderPath=\(folderPathString)")

        let pageCount = (metaObj["pageCount"] as? NSNumber)?.intValue ?? 0
        for i in 0..<pageCount {
            let pageURL = dir.appendingPathComponent("page_\(i).bin")
            if let attrs = try? FileManager.default.attributesOfItem(atPath: pageURL.path) {
                let len = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let mod = Self.millis(from: attrs[.modificationDate] as? Date)
                lines.append("\(i)=\(len):\(mod)")
            } else {
                lines.append("\(i)=missing")
            }
        }

        if let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            let imageEntries = entries
                .filter { Self.isImageFileName($0.lastPathComponent) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for img in imageEntries {
                if let attrs = try? FileManager.default.attributesOfItem(atPath: img.path) {
                    let len = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    let mod = Self.millis(from: attrs[.modificationDate] as? Date)
                    lines.append("img:\(img.lastPathComponent)=\(len):\(mod)")
                }
            }
        }

        let payload = lines.joined(separator: "\n") + "\n"
        return Self.sha256Hex(Data(payload.utf8))
    }

    private static func verifyReadableDirectory(_ url: URL) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw VaultAccessError.permissionLost
        }
        _ = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    }

    private static func ensureDir(parent: URL, name: String) throws -> URL {
        let dir = parent.appendingPathComponent(name, isDirectory: true)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) {
            if isDir.boolValue { return dir }
            throw VaultAccessError.message("\(name) bukan folder")
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func listChildren(in directory: URL) throws -> [VaultEntry] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: []
        )
        return urls.compactMap { entryFor(url: $0) }
    }

    private static func entryFor(url: URL) -> VaultEntry? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        let type = attrs[.type] as? FileAttributeType
        let isDir = (type == .typeDirectory)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
        let mod = millis(from: attrs[.modificationDate] as? Date)
        return VaultEntry(url: url, name: url.lastPathComponent, isDirectory: isDir, modifiedMs: mod, size: size)
    }

    private static func writeAtomic(
        from sourceURL: URL,
        to targetURL: URL,
        files: inout [String: VaultEntry]
    ) throws -> Bool {
        let fm = FileManager.default
        let dir = targetURL.deletingLastPathComponent()
        let name = targetURL.lastPathComponent
        let tmpName = ".\(name).tmp"
        let prevName = ".\(name).prev"
        let tmpURL = dir.appendingPathComponent(tmpName)
        let prevURL = dir.appendingPathComponent(prevName)

        files.removeValue(forKey: tmpName)
        if fm.fileExists(atPath: tmpURL.path) {
            try? fm.removeItem(at: tmpURL)
        }
        let sourceData = try Data(contentsOf: sourceURL)
        try sourceData.write(to: tmpURL)

        let writtenSize = (try? fm.attributesOfItem(atPath: tmpURL.path)[.size] as? NSNumber)?.int64Value ?? -1
        if writtenSize >= 0 && Int(writtenSize) != sourceData.count {
            try? fm.removeItem(at: tmpURL)
            throw VaultAccessError.message("Ukuran berkas vault tidak cocok")
        }

        var hadTargetBackup = false
        if fm.fileExists(atPath: targetURL.path) {
            if fm.fileExists(atPath: prevURL.path) {
                try? fm.removeItem(at: prevURL)
            }
            do {
                try fm.moveItem(at: targetURL, to: prevURL)
                hadTargetBackup = true
            } catch {
                if isPermissionError(error) { throw error }
                try sourceData.write(to: targetURL)
                try? fm.removeItem(at: tmpURL)
                return true
            }
        }

        do {
            try fm.moveItem(at: tmpURL, to: targetURL)
        } catch {
            if isPermissionError(error) { throw error }
            try sourceData.write(to: targetURL)
            try? fm.removeItem(at: tmpURL)
            if hadTargetBackup {
                try? fm.removeItem(at: prevURL)
            }
            files.removeValue(forKey: prevName)
            return true
        }

        if hadTargetBackup {
            try? fm.removeItem(at: prevURL)
        }
        files.removeValue(forKey: prevName)
        return false
    }

    private static func remoteHash(at url: URL) -> String? {
        guard let manifest = NotebookArchive.readManifest(from: url),
              manifest.id == url.deletingPathExtension().lastPathComponent else { return nil }
        return manifest.hash
    }

    private static func ownedBy(id: String, entry: VaultEntry) -> Bool {
        guard !entry.isDirectory, let text = readNote(at: entry.url) else { return false }
        return VaultMarkdown.ownerId(text) == id
    }

    private static func readNote(at url: URL) -> String? {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > noteReadLimit {
            return nil
        }
        guard let data = try? Data(contentsOf: url), data.count <= noteReadLimit else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func deleteNoteMarkdown(tulisDir: URL, id: String, knownMd: String?) throws {
        let listing = try listChildren(in: tulisDir)
        if let knownMd,
           let exact = listing.first(where: { $0.name == knownMd && ownedBy(id: id, entry: $0) }) {
            try FileManager.default.removeItem(at: exact.url)
            return
        }
        for entry in listing where !entry.isDirectory && entry.name.hasSuffix(".md") && !entry.name.hasPrefix(".") {
            if ownedBy(id: id, entry: entry) {
                try FileManager.default.removeItem(at: entry.url)
            }
        }
    }

    private static func deleteNoteDataFiles(dataDir: URL, id: String) throws {
        let exact = Set([".\(id).tulis.tmp", ".\(id).tulis.prev"])
        let escaped = NSRegularExpression.escapedPattern(for: id)
        let regex = try NSRegularExpression(pattern: "^\(escaped)(\\.\\d{8}-\\d{6}(-\\d+)?)?\\.tulis$")
        for entry in try listChildren(in: dataDir) where !entry.isDirectory {
            let range = NSRange(entry.name.startIndex..., in: entry.name)
            if exact.contains(entry.name) || regex.firstMatch(in: entry.name, range: range) != nil {
                try FileManager.default.removeItem(at: entry.url)
            }
        }
    }

    private static func isValidNotebookId(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
        }
    }

    private static func isImageFileName(_ name: String) -> Bool {
        name.utf8.count <= 49 &&
        name.range(of: #"^img_[0-9a-f]{40}\.(webp|png|jpg)\z"#, options: .regularExpression) != nil
    }

    private static func millis(from date: Date?) -> Int64 {
        guard let date else { return -1 }
        return Int64((date.timeIntervalSince1970 * 1000.0).rounded())
    }

    private static func nowMillis() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000.0)
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        if case VaultAccessError.permissionLost = error {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            if nsError.code == CocoaError.fileReadNoPermission.rawValue
                || nsError.code == CocoaError.fileWriteNoPermission.rawValue {
                return true
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            if nsError.code == Int(EACCES) || nsError.code == Int(EPERM) {
                return true
            }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isPermissionError(underlying)
        }
        return false
    }

    private static func describe(_ error: Error) -> String {
        if let accessError = error as? VaultAccessError, let desc = accessError.errorDescription {
            return desc
        }
        return error.localizedDescription
    }

    private static func sha256Hex(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        var hasher = SHA256()
        hasher.update(data: data)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #endif
    }
}

private actor AsyncSerialGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ operation: @Sendable () async -> T) async -> T {
        await acquire()
        defer { release() }
        return await operation()
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }
}
