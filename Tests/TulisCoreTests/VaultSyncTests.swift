import Foundation
import Testing
@testable import TulisCore

@Suite struct VaultSyncTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tulis-vault-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePageData(strokeColor: Int32 = -13949372) -> Data {
        let stroke = Stroke(
            brushKind: .pen,
            colorArgb: strokeColor,
            sizePx: 4,
            toolType: .stylus,
            points: [
                StrokePoint(x: 10, y: 20, pressure: 0.5),
                StrokePoint(x: 30, y: 40, pressure: 0.6),
            ]
        )
        return PageCodec.encode(PageContent(strokes: [stroke]))
    }

    private func makeEngine(
        repo: NotebookRepository,
        access: any VaultAccess,
        debounceNanoseconds: UInt64 = 0,
        renderCounter: RenderCounter? = nil,
        emptyInfinite: Bool = false
    ) -> VaultSyncEngine {
        VaultSyncEngine(
            repository: repo,
            access: access,
            appVersion: "1.0-test",
            debounceNanoseconds: debounceNanoseconds
        ) { meta, page in
            renderCounter?.increment()
            if emptyInfinite && meta.mode == .infinite {
                return nil
            }
            return Data("PNG-\(meta.id)-\(page)".utf8)
        }
    }

    // MARK: - VaultMarkdown Parity

    @Test func vaultMarkdownFileNameParity() {
        #expect(VaultMarkdown.fileName("a/b:c*?\"<>|#^[]d", id: "nb1", disambiguate: false) == "abcd.md")
        #expect(VaultMarkdown.fileName("a\u{0001}b\u{007f}", id: "nb1", disambiguate: false) == "ab.md")
        #expect(VaultMarkdown.fileName("a    b", id: "nb1", disambiguate: false) == "a b.md")
        #expect(VaultMarkdown.fileName("  ..Fisika..  ", id: "nb1", disambiguate: false) == "Fisika.md")
        #expect(VaultMarkdown.fileName("", id: "nb1", disambiguate: false) == "Tanpa judul.md")
        #expect(VaultMarkdown.fileName(" ..#/ ", id: "nb1", disambiguate: false) == "Tanpa judul.md")
        #expect(VaultMarkdown.fileName(String(repeating: "x", count: 120), id: "nb1", disambiguate: false) == String(repeating: "x", count: 80) + ".md")
        #expect(VaultMarkdown.fileName(String(repeating: "a", count: 79) + " bcd", id: "nb1", disambiguate: false) == String(repeating: "a", count: 79) + ".md")
        #expect(VaultMarkdown.fileName("Fisika", id: "abcdef123456", disambiguate: true) == "Fisika ~abcdef.md")
    }

    @Test func vaultMarkdownCreateOwnerMergeParity() {
        let ts: Int64 = 1_794_000_600_000
        let embeds = ["![](_assets/nb1/p001.png)", "![](_assets/nb1/p002.png)"]
        let created = VaultMarkdown.create(
            id: "nb1",
            title: "Fisika",
            updatedAt: ts,
            pageCount: 2,
            folderPath: "Kuliah/Fisika",
            hash: "v2:h1",
            embeds: embeds
        )
        #expect(created.contains("tulis-folder: \"Kuliah/Fisika\"\n"))
        #expect(VaultMarkdown.ownerId(created) == "nb1")
        #expect(VaultMarkdown.ownerId("---\ntulis-id: \"abc\"\n---\n") == "abc")
        #expect(VaultMarkdown.ownerId("tulis-id: nb1\n") == nil)
        #expect(VaultMarkdown.ownerId("---\ntulis-id: nb1\n") == nil)

        #expect(!VaultMarkdown.create(id: "nb1", title: "T", updatedAt: ts, pageCount: 1, folderPath: "", hash: "h", embeds: []).contains("tulis-folder"))
        let escaped = VaultMarkdown.create(id: "nb1", title: "T", updatedAt: ts, pageCount: 1, folderPath: "a\"b\\c", hash: "h", embeds: [])
        #expect(escaped.contains("tulis-folder: \"a\\\"b\\\\c\"\n"))

        #expect(VaultMarkdown.merge(existing: created, id: "nb1", updatedAt: ts, pageCount: 2, folderPath: "Kuliah/Fisika", hash: "v2:h1", embeds: embeds) == .ok(created))

        let existing = [
            "---",
            "tulis-id: nb1",
            "tulis-updated: 2020-01-01T00:00:00",
            "tulis-pages: 1",
            "tulis-hash: h0",
            "tulis-aliases: [x]",
            "---",
            "",
            "Catatan atas",
            "%% tulis:begin %%",
            "![](_assets/nb1/p001.png)",
            "%% tulis:end %%",
            "Catatan bawah",
        ].joined(separator: "\n") + "\n"

        if case .ok(let merged) = VaultMarkdown.merge(
            existing: existing,
            id: "nb1",
            updatedAt: ts,
            pageCount: 2,
            folderPath: "Kuliah",
            hash: "v2:h2",
            embeds: embeds
        ) {
            #expect(merged.contains("tulis-aliases: [x]"))
            #expect(merged.contains("tulis-folder: \"Kuliah\""))
            #expect(merged.contains("Catatan atas\n%% tulis:begin %%\n![](_assets/nb1/p001.png)\n![](_assets/nb1/p002.png)\n%% tulis:end %%\nCatatan bawah"))
        } else {
            Issue.record("Expected merge .ok")
        }

        // Remove folder when empty
        if case .ok(let noFolder) = VaultMarkdown.merge(
            existing: created,
            id: "nb1",
            updatedAt: ts,
            pageCount: 2,
            folderPath: "",
            hash: "v2:h1",
            embeds: embeds
        ) {
            #expect(!noFolder.contains("tulis-folder"))
        } else {
            Issue.record("Expected merge .ok when removing folder")
        }

        // CRLF preservation
        let crlf = created.replacingOccurrences(of: "\n", with: "\r\n")
        #expect(VaultMarkdown.merge(existing: crlf, id: "nb1", updatedAt: ts, pageCount: 2, folderPath: "Kuliah/Fisika", hash: "v2:h1", embeds: embeds) == .ok(crlf))
        if case .ok(let crlfChanged) = VaultMarkdown.merge(existing: crlf, id: "nb1", updatedAt: ts, pageCount: 3, folderPath: "Kuliah/Fisika", hash: "v2:h1", embeds: embeds) {
            #expect(crlfChanged.contains("tulis-pages: 3\r\n"))
            #expect(crlfChanged.hasSuffix("%% tulis:end %%\r\n"))
        } else {
            Issue.record("Expected CRLF merge .ok")
        }

        // NotOurs and Broken
        #expect(VaultMarkdown.merge(existing: created, id: "nb2", updatedAt: ts, pageCount: 2, folderPath: "", hash: "h", embeds: embeds) == .notOurs)
        #expect(VaultMarkdown.merge(existing: "# Catatan biasa\n", id: "nb1", updatedAt: ts, pageCount: 2, folderPath: "", hash: "h", embeds: embeds) == .notOurs)
        #expect(VaultMarkdown.merge(existing: "---\ntulis-id: nb1\n---\n\nteks", id: "nb1", updatedAt: ts, pageCount: 2, folderPath: "", hash: "h", embeds: embeds) == .broken("Penanda tidak ditemukan"))
        #expect(VaultMarkdown.merge(existing: "---\ntulis-id: nb1\n---\n%% tulis:begin %%\n%% tulis:end %%\n%% tulis:begin %%\n%% tulis:end %%", id: "nb1", updatedAt: ts, pageCount: 2, folderPath: "", hash: "h", embeds: embeds) == .broken("Penanda rusak"))
        #expect(VaultMarkdown.merge(existing: "---\ntulis-id: nb1\n---\n%% tulis:end %%\n%% tulis:begin %%", id: "nb1", updatedAt: ts, pageCount: 2, folderPath: "", hash: "h", embeds: embeds) == .broken("Penanda rusak"))
    }

    // MARK: - Sync, Persistence & Fast Path

    @Test func initialSyncPersistsStateAndSkipsUnchangedResync() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repoDir = root.appendingPathComponent("repo", isDirectory: true)
        let vaultDir = root.appendingPathComponent("ObsidianVault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let repo = NotebookRepository(rootURL: repoDir)
        let folder = try #require(repo.createFolder(name: "Kuliah", parentId: nil))
        let note = try repo.create(title: "Fisika", mode: .paged, folderId: folder.id)
        try repo.writePage(id: note.id, index: 0, data: makePageData())

        let access = LocalFolderVaultAccess(rootURL: vaultDir)
        let counter = RenderCounter()
        let engine = makeEngine(repo: repo, access: access, renderCounter: counter)

        await engine.syncNow(ids: nil)
        let status = engine.status()
        #expect(status.phase == .idle)
        #expect(status.vaultName == "ObsidianVault")
        #expect(status.lastSuccessAt > 0)
        #expect(status.lastError == nil)
        #expect(status.attention.isEmpty)
        #expect(counter.value == 1)

        let mdURL = vaultDir.appendingPathComponent("Tulis/Fisika.md")
        let pngURL = vaultDir.appendingPathComponent("Tulis/_assets/\(note.id)/p001.png")
        let dataURL = vaultDir.appendingPathComponent("Tulis/_data/\(note.id).tulis")
        #expect(FileManager.default.fileExists(atPath: mdURL.path))
        #expect(FileManager.default.fileExists(atPath: pngURL.path))
        #expect(FileManager.default.fileExists(atPath: dataURL.path))

        let mdText = try String(contentsOf: mdURL, encoding: .utf8)
        #expect(mdText.contains("tulis-id: \(note.id)"))
        #expect(mdText.contains("tulis-folder: \"Kuliah\""))
        #expect(mdText.contains("![](_assets/\(note.id)/p001.png)"))

        // Second sync with nothing changed should skip re-render via persisted state
        let engineReloaded = makeEngine(repo: repo, access: access, renderCounter: counter)
        await engineReloaded.syncNow(ids: nil)
        #expect(counter.value == 1)
        #expect(engineReloaded.persistedStateForTesting(rootKey: access.rootKey!)[note.id]?.md == "Fisika.md")
    }

    @Test func emptyInfiniteNotebookSkipsPngWithoutError() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = NotebookRepository(rootURL: root.appendingPathComponent("repo", isDirectory: true))
        let vaultDir = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let note = try repo.create(title: "Kosong", mode: .infinite)
        let engine = makeEngine(repo: repo, access: LocalFolderVaultAccess(rootURL: vaultDir), emptyInfinite: true)
        await engine.syncNow(ids: nil)

        #expect(engine.status().lastError == nil)
        #expect(FileManager.default.fileExists(atPath: vaultDir.appendingPathComponent("Tulis/_data/\(note.id).tulis").path))
        let md = try String(contentsOf: vaultDir.appendingPathComponent("Tulis/Kosong.md"), encoding: .utf8)
        #expect(!md.contains("p001.png"))
    }

    @Test func renameTitleAndFolderPreservesObsidianUserText() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = NotebookRepository(rootURL: root.appendingPathComponent("repo", isDirectory: true))
        let vaultDir = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let folder = try #require(repo.createFolder(name: "Awal", parentId: nil))
        let note = try repo.create(title: "Judul Lama", mode: .paged, folderId: folder.id)
        try repo.writePage(id: note.id, index: 0, data: makePageData())

        let engine = makeEngine(repo: repo, access: LocalFolderVaultAccess(rootURL: vaultDir))
        await engine.syncNow(ids: nil)

        let oldMdURL = vaultDir.appendingPathComponent("Tulis/Judul Lama.md")
        let withUserText = (try String(contentsOf: oldMdURL, encoding: .utf8)) + "\nCatatan pribadi user\n"
        try Data(withUserText.utf8).write(to: oldMdURL)

        #expect(repo.renameFolder(id: folder.id, name: "Baru"))
        #expect(try repo.rename(id: note.id, title: "Judul Baru"))

        await engine.syncNow(ids: nil)

        let newMdURL = vaultDir.appendingPathComponent("Tulis/Judul Baru.md")
        #expect(!FileManager.default.fileExists(atPath: oldMdURL.path))
        #expect(FileManager.default.fileExists(atPath: newMdURL.path))
        let updatedMd = try String(contentsOf: newMdURL, encoding: .utf8)
        #expect(updatedMd.contains("tulis-folder: \"Baru\""))
        #expect(updatedMd.contains("Catatan pribadi user"))
    }

    // MARK: - Conflict Detection & Resolution

    @Test func conflictUseLocalCreatesTimestampedBackupAndPushesLocal() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = NotebookRepository(rootURL: root.appendingPathComponent("repo", isDirectory: true))
        let vaultDir = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let note = try repo.create(title: "Konflik", mode: .paged)
        try repo.writePage(id: note.id, index: 0, data: makePageData(strokeColor: -13949372))

        let engine = makeEngine(repo: repo, access: LocalFolderVaultAccess(rootURL: vaultDir))
        await engine.syncNow(ids: nil)

        // Mutate vault copy via temporary repo so vault archive has different valid v2 hash
        let remoteRepo = NotebookRepository(rootURL: root.appendingPathComponent("remote", isDirectory: true))
        var remoteMeta = note
        remoteMeta.title = "Versi Vault"
        try FileManager.default.createDirectory(at: remoteRepo.notebookDir(id: note.id), withIntermediateDirectories: true)
        try remoteRepo.writeMeta(meta: remoteMeta)
        try remoteRepo.writePage(id: note.id, index: 0, data: makePageData(strokeColor: -4048097))
        let vaultArchive = vaultDir.appendingPathComponent("Tulis/_data/\(note.id).tulis")
        try NotebookArchive.pack(directory: remoteRepo.notebookDir(id: note.id), to: vaultArchive)

        // Also mutate local copy -> both changed -> .conflict
        try repo.writePage(id: note.id, index: 0, data: makePageData(strokeColor: -13804120))
        await engine.syncNow(ids: [note.id])

        let attention = engine.status().attention
        #expect(attention.count == 1)
        #expect(attention.first?.kind == .conflict)
        #expect(attention.first?.reason == "Berbeda di vault dan lokal")

        let res = await engine.resolveConflict(id: note.id, choice: .useLocal)
        guard case .success = res else {
            Issue.record("Expected useLocal to succeed")
            return
        }
        #expect(engine.status().attention.isEmpty)

        // Timestamped backup exists in _data
        let dataEntries = try FileManager.default.contentsOfDirectory(atPath: vaultDir.appendingPathComponent("Tulis/_data").path)
        let backups = dataEntries.filter { $0.hasPrefix("\(note.id).") && $0 != "\(note.id).tulis" }
        #expect(backups.count == 1)

        // Active vault archive now matches local hash
        let localHash = try NotebookArchive.contentHash(directory: repo.notebookDir(id: note.id))
        #expect(NotebookArchive.readManifest(from: vaultArchive)?.hash == localHash)
    }

    @Test func conflictUseVaultMovesLocalToTrashAndRestoresVault() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = NotebookRepository(rootURL: root.appendingPathComponent("repo", isDirectory: true))
        let vaultDir = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let note = try repo.create(title: "Lokal", mode: .paged)
        try repo.writePage(id: note.id, index: 0, data: makePageData(strokeColor: -13949372))

        let engine = makeEngine(repo: repo, access: LocalFolderVaultAccess(rootURL: vaultDir))
        await engine.syncNow(ids: nil)

        // Replace vault archive with newer version from another device
        let remoteRepo = NotebookRepository(rootURL: root.appendingPathComponent("remote", isDirectory: true))
        var remoteMeta = note
        remoteMeta.title = "Dari Vault"
        try FileManager.default.createDirectory(at: remoteRepo.notebookDir(id: note.id), withIntermediateDirectories: true)
        try remoteRepo.writeMeta(meta: remoteMeta)
        try remoteRepo.writePage(id: note.id, index: 0, data: makePageData(strokeColor: -4048097))
        let vaultArchive = vaultDir.appendingPathComponent("Tulis/_data/\(note.id).tulis")
        try NotebookArchive.pack(directory: remoteRepo.notebookDir(id: note.id), to: vaultArchive)

        await engine.syncNow(ids: nil)
        #expect(engine.status().attention.first?.kind == .vaultNewer)
        #expect(engine.status().attention.first?.reason == "Vault lebih baru")

        let res = await engine.resolveConflict(id: note.id, choice: .useVault)
        guard case .success = res else {
            Issue.record("Expected useVault to succeed")
            return
        }
        #expect(engine.status().attention.isEmpty)
        #expect(repo.readMeta(id: note.id)?.title == "Dari Vault")
        let archived = try #require(repo.listTrash().first { $0.meta.title == "Lokal" })
        #expect(archived.meta.id != note.id)
        try repo.restore(id: archived.meta.id)
        #expect(repo.readMeta(id: archived.meta.id)?.title == "Lokal")
        #expect(repo.readMeta(id: note.id)?.title == "Dari Vault")
    }

    @Test func conflictKeepBothCreatesCopyAndPushesLocal() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = NotebookRepository(rootURL: root.appendingPathComponent("repo", isDirectory: true))
        let vaultDir = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let note = try repo.create(title: "Catatan Ku", mode: .paged)
        try repo.writePage(id: note.id, index: 0, data: makePageData(strokeColor: -13949372))

        let engine = makeEngine(repo: repo, access: LocalFolderVaultAccess(rootURL: vaultDir))
        await engine.syncNow(ids: nil)

        // Mutate vault
        let remoteRepo = NotebookRepository(rootURL: root.appendingPathComponent("remote", isDirectory: true))
        try FileManager.default.createDirectory(at: remoteRepo.notebookDir(id: note.id), withIntermediateDirectories: true)
        try remoteRepo.writeMeta(meta: note)
        try remoteRepo.writePage(id: note.id, index: 0, data: makePageData(strokeColor: -4048097))
        let vaultArchive = vaultDir.appendingPathComponent("Tulis/_data/\(note.id).tulis")
        try NotebookArchive.pack(directory: remoteRepo.notebookDir(id: note.id), to: vaultArchive)

        // Mutate local
        try repo.writePage(id: note.id, index: 0, data: makePageData(strokeColor: -12681905))
        await engine.syncNow(ids: nil)
        #expect(engine.status().attention.first?.kind == .conflict)

        let res = await engine.resolveConflict(id: note.id, choice: .keepBoth)
        guard case .success = res else {
            Issue.record("Expected keepBoth to succeed")
            return
        }
        #expect(engine.status().attention.isEmpty)

        let allNotes = repo.list()
        #expect(allNotes.count == 2)
        #expect(allNotes.contains(where: { $0.id != note.id && $0.title == "Catatan Ku (dari vault)" }))
        let localHash = try NotebookArchive.contentHash(directory: repo.notebookDir(id: note.id))
        #expect(NotebookArchive.readManifest(from: vaultArchive)?.hash == localHash)
    }

    // MARK: - Safe Restore, Folder Restore, Corrupt & Recovery

    @Test func listRestorableAndSafeRestoreRestoresFolders() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceRepo = NotebookRepository(rootURL: root.appendingPathComponent("source", isDirectory: true))
        let targetRepo = NotebookRepository(rootURL: root.appendingPathComponent("target", isDirectory: true))
        let vaultDir = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let f1 = try #require(sourceRepo.createFolder(name: "Kuliah", parentId: nil))
        let f2 = try #require(sourceRepo.createFolder(name: "Matematika", parentId: f1.id))
        let noteNew = try sourceRepo.create(title: "Aljabar", mode: .paged, folderId: f2.id)
        try sourceRepo.writePage(id: noteNew.id, index: 0, data: makePageData())

        let noteSame = try sourceRepo.create(title: "Sama", mode: .infinite)
        try sourceRepo.writePage(id: noteSame.id, index: 0, data: makePageData())

        let sourceEngine = makeEngine(repo: sourceRepo, access: LocalFolderVaultAccess(rootURL: vaultDir))
        await sourceEngine.syncNow(ids: nil)

        // Put noteSame with identical content in targetRepo, and create colliding folder name "Kuliah" with different ID
        _ = targetRepo.createFolder(name: "Kuliah", parentId: nil)
        try FileManager.default.createDirectory(at: targetRepo.notebookDir(id: noteSame.id), withIntermediateDirectories: true)
        try targetRepo.writeMeta(meta: noteSame)
        try targetRepo.writePage(id: noteSame.id, index: 0, data: makePageData())

        let targetEngine = makeEngine(repo: targetRepo, access: LocalFolderVaultAccess(rootURL: vaultDir))
        let listResult = await targetEngine.listRestorable()
        guard case .success(let items) = listResult else {
            Issue.record("Expected listRestorable success")
            return
        }
        #expect(items.count == 2)
        #expect(items[0].id == noteNew.id)
        #expect(items[0].state == .new)
        #expect(items[0].folderPath == "Kuliah / Matematika")
        #expect(items[1].id == noteSame.id)
        #expect(items[1].state == .same)

        let restoreResult = await targetEngine.restore(id: noteNew.id, mode: .replace)
        guard case .success = restoreResult else {
            Issue.record("Expected restore success")
            return
        }
        let restoredMeta = try #require(targetRepo.readMeta(id: noteNew.id))
        #expect(restoredMeta.folderId == f2.id)
        let restoredPath = targetRepo.folderPath(folderId: restoredMeta.folderId).map(\.name)
        #expect(restoredPath == ["Kuliah (pulih)", "Matematika"])

        // Safe restore in copy mode refuses overwrite and creates "(dari vault)" copy
        var modified = try #require(targetRepo.readMeta(id: noteNew.id))
        modified.title = "Diubah Lokal"
        try targetRepo.writeMeta(meta: modified)
        let copyResult = await targetEngine.restore(id: noteNew.id, mode: .copy)
        guard case .success = copyResult else {
            Issue.record("Expected copy restore success")
            return
        }
        #expect(targetRepo.readMeta(id: noteNew.id)?.title == "Diubah Lokal")
        #expect(targetRepo.list().contains(where: { $0.id != noteNew.id && $0.title == "Aljabar (dari vault)" }))
    }

    @Test func debounceCoalescesAndClearCancelsPendingSync() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = NotebookRepository(rootURL: root.appendingPathComponent("repo", isDirectory: true))
        let vaultDir = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let note = try repo.create(title: "Debounce", mode: .paged)
        try repo.writePage(id: note.id, index: 0, data: makePageData())

        let counter = RenderCounter()
        let engine = makeEngine(
            repo: repo,
            access: LocalFolderVaultAccess(rootURL: vaultDir),
            debounceNanoseconds: 60_000_000,
            renderCounter: counter
        )
        engine.requestSync(ids: [note.id], now: false)
        engine.requestSync(ids: [note.id], now: false)
        try await Task.sleep(nanoseconds: 250_000_000)
        #expect(counter.value == 1)
        #expect(FileManager.default.fileExists(atPath: engine.stateFileURL.path))

        engine.requestSync(ids: [note.id], now: false)
        engine.onVaultCleared()
        #expect(!FileManager.default.fileExists(atPath: engine.stateFileURL.path))
        #expect(engine.status().pending == 0)
    }

    @Test func unrelatedArchiveAtExpectedPathIsNeverOverwritten() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = NotebookRepository(rootURL: root.appending(path: "repo"))
        let vault = root.appending(path: "vault")
        let local = try repo.create(title: "Sama", mode: .paged)
        let otherRepo = NotebookRepository(rootURL: root.appending(path: "other"))
        let other = try otherRepo.create(title: "Sama", mode: .paged)
        let file = vault.appending(path: "Tulis/_data/\(local.id).tulis")
        try NotebookArchive.pack(directory: otherRepo.notebookDir(id: other.id), to: file)
        let original = try Data(contentsOf: file)
        let engine = makeEngine(repo: repo, access: LocalFolderVaultAccess(rootURL: vault))
        await engine.syncNow()
        #expect(engine.status().attention.first?.kind == .vaultCorrupt)
        try repo.rename(id: local.id, title: "Berubah")
        await engine.syncNow()
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func recoversPrevArchiveAndFlagsCorruptVaultArchive() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = NotebookRepository(rootURL: root.appendingPathComponent("repo", isDirectory: true))
        let vaultDir = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let note = try repo.create(title: "Pulih", mode: .paged)
        try repo.writePage(id: note.id, index: 0, data: makePageData())

        let engine = makeEngine(repo: repo, access: LocalFolderVaultAccess(rootURL: vaultDir))
        await engine.syncNow(ids: nil)

        // Simulate interrupted write leaving only .prev
        let dataDir = vaultDir.appendingPathComponent("Tulis/_data", isDirectory: true)
        let activeURL = dataDir.appendingPathComponent("\(note.id).tulis")
        let prevURL = dataDir.appendingPathComponent(".\(note.id).tulis.prev")
        try FileManager.default.moveItem(at: activeURL, to: prevURL)

        await engine.syncNow(ids: [note.id])
        #expect(FileManager.default.fileExists(atPath: activeURL.path))
        #expect(!FileManager.default.fileExists(atPath: prevURL.path))
        #expect(engine.status().attention.isEmpty)

        // Corrupt vault archive -> VAULT_CORRUPT attention
        try Data("not-a-zip".utf8).write(to: activeURL)
        await engine.syncNow(ids: [note.id])
        #expect(engine.status().attention.first?.kind == .vaultCorrupt)
        #expect(engine.status().attention.first?.reason == "Berkas vault rusak")
    }

    @Test func deleteFromVaultRemovesOwnedFilesAndPreservesForeignNotes() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = NotebookRepository(rootURL: root.appendingPathComponent("repo", isDirectory: true))
        let vaultDir = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let note = try repo.create(title: "HapusAku", mode: .paged)
        try repo.writePage(id: note.id, index: 0, data: makePageData())

        let engine = makeEngine(repo: repo, access: LocalFolderVaultAccess(rootURL: vaultDir))
        await engine.syncNow(ids: nil)

        // Add unrelated Obsidian markdown file in Tulis/
        let foreignMd = vaultDir.appendingPathComponent("Tulis/Catatan Lain.md")
        try Data("# Milik User\n".utf8).write(to: foreignMd)

        let res = await engine.deleteFromVault(ids: [note.id])
        guard case .success = res else {
            Issue.record("Expected deleteFromVault success")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: vaultDir.appendingPathComponent("Tulis/HapusAku.md").path))
        #expect(!FileManager.default.fileExists(atPath: vaultDir.appendingPathComponent("Tulis/_assets/\(note.id)").path))
        #expect(!FileManager.default.fileExists(atPath: vaultDir.appendingPathComponent("Tulis/_data/\(note.id).tulis").path))
        #expect(FileManager.default.fileExists(atPath: foreignMd.path))
        #expect(engine.persistedStateForTesting(rootKey: vaultDir.standardizedFileURL.path)[note.id] == nil)
    }

    @Test func permissionLossTransitionsToNeedRepickAndBrokenMarkdownReportsAttention() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = NotebookRepository(rootURL: root.appendingPathComponent("repo", isDirectory: true))
        let vaultDir = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let note = try repo.create(title: "Catatan", mode: .paged)
        try repo.writePage(id: note.id, index: 0, data: makePageData())

        let access = ToggleableVaultAccess(rootURL: vaultDir)
        let engine = makeEngine(repo: repo, access: access)
        await engine.syncNow(ids: nil)

        // Break markers in Obsidian markdown -> reports attention
        let mdURL = vaultDir.appendingPathComponent("Tulis/Catatan.md")
        try Data("---\ntulis-id: \(note.id)\n---\n\nUser deleted markers\n".utf8).write(to: mdURL)
        try repo.writePage(id: note.id, index: 0, data: makePageData(strokeColor: -4048097))
        await engine.syncNow(ids: nil)
        #expect(engine.status().attention.first?.kind == .other)
        #expect(engine.status().attention.first?.reason == "Catatan Obsidian rusak: Penanda tidak ditemukan")

        // Simulate lost security-scoped permission
        access.failWithPermissionLost = true
        await engine.syncNow(ids: nil)
        #expect(engine.status().phase == .needRepick)

        // Re-pick restores idle while keeping persisted state
        access.failWithPermissionLost = false
        engine.onVaultConfigured(resetState: false)
        #expect(engine.status().phase == .idle)
    }
}

private final class RenderCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() {
        lock.withLock { count += 1 }
    }
}

private final class ToggleableVaultAccess: VaultAccess, @unchecked Sendable {
    private let lock = NSLock()
    let rootURL: URL
    var failWithPermissionLost = false

    init(rootURL: URL) {
        self.rootURL = rootURL
    }

    var isConfigured: Bool { true }
    var rootKey: String? { rootURL.standardizedFileURL.path }
    var displayName: String? { rootURL.lastPathComponent }

    func withVaultRoot<T: Sendable>(_ body: @Sendable (URL) async throws -> T) async throws -> T {
        if lock.withLock({ failWithPermissionLost }) {
            throw VaultAccessError.permissionLost
        }
        return try await body(rootURL)
    }
}
