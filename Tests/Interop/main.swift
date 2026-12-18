import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let repo = NotebookRepository(rootURL: root.appending(path: "ios"))
let store = BinaryPageStore(repository: repo)
let note = try repo.importArchive(from: root.appending(path: "android.tulis"), folderID: nil)
precondition(note.mode == .paged && note.orientation == .landscape && note.pageCount == 2)
var pages = PagedNotebookCoordinator(pageCount: note.pageCount, orientation: note.orientation)
let window = pages.stack.loadWindow(top: 990, bottom: 1500)
pages.updateWindow(window) { try store.load(notebookId: note.id, pageIndex: $0) }
let first = pages.residentPages[0]!
let second = pages.residentPages[1]!
precondition(first.strokes == second.strokes && !second.strokes.isEmpty && second.images.count == 1)
var objects = ObjectEditorDocument(meta: note, texts: second.texts, images: second.images)
let id = objects.imageEntries[0].id
try objects.moveImage(id: id, dx: 20, dy: 0)
try objects.rotateImage(id: id, rotationDeg: 90)
precondition(pages.replaceObjects(texts: objects.texts, images: objects.images, onPage: 1))
let result = pages.saveDirtyPages(saver: { try store.save(notebookId: note.id, pageIndex: $0, content: $1) })
precondition(result.saved == [1] && result.failed.isEmpty)
var third = ObjectEditorDocument(meta: note, texts: [], images: [])
let textID = third.addText("Uji iOS\n数学", at: (120, 100), sizeWorld: 24, widthWorld: 220, colorArgb: -1)!
third.updateText(id: textID, x: 10, y: 15)
try repo.insertPage(id: note.id, index: 2, pageCount: 3, data: PageCodec.encode(PageContent(texts: third.texts)))
let renamed = try repo.rename(id: note.id, title: "Kuliah 📝")
precondition(renamed)
try repo.softDelete(id: note.id)
precondition(repo.list().isEmpty)
try repo.restore(id: note.id)
precondition(repo.list().first?.pageCount == 3)
let vault = root.appending(path: "vault")
try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
let fixturePNG = try Data(contentsOf: repo.notebookDir(id: note.id).appending(path: second.images[0].name))
let engine = VaultSyncEngine(repository: repo, access: LocalFolderVaultAccess(rootURL: vault),
                             appVersion: "interop", debounceNanoseconds: 0) { _, _ in fixturePNG }
await engine.syncNow()
precondition(engine.status().lastError == nil && engine.status().attention.isEmpty)
let markdown = try String(contentsOf: vault.appending(path: "Tulis/Kuliah 📝.md"), encoding: .utf8)
precondition(markdown.contains("p003.png"))
try FileManager.default.copyItem(at: vault.appending(path: "Tulis/_data/\(note.id).tulis"),
                                 to: root.appending(path: "ios.tulis"))
print("Swift mengimpor arsip Android, mengedit objek, menambah halaman, memulihkan dari sampah dan menyinkronkan vault dengan PNG fixture.")
