#if canImport(UIKit)
import SwiftUI
import TulisCore
import UIKit
import UniformTypeIdentifiers

public struct ObjectEditorView: View {
    public let meta: NotebookMeta
    public let repository: NotebookRepository
    public let center: CGPoint
    private let strokes: [Stroke]
    public let onSave: ([TextItem], [PageImage]) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var document: ObjectEditorDocument
    @State private var imageCache = ObjectEditorImageCache()

    @State private var showFileImporter = false
    @State private var isImportingImage = false
    @State private var errorMessage: String?

    @State private var editingTextModal: TextModalTarget?
    @State private var lockImageAspectRatio = true

    private enum TextModalTarget: Identifiable {
        case new
        case edit(ObjectEditorTextEntry)

        var id: String {
            switch self {
            case .new:
                return "new"
            case .edit(let entry):
                return entry.id.uuidString
            }
        }
    }

    public init(
        meta: NotebookMeta,
        repository: NotebookRepository,
        texts: [TextItem],
        images: [PageImage],
        center: CGPoint,
        strokes: [Stroke] = [],
        onSave: @escaping ([TextItem], [PageImage]) -> Void
    ) {
        self.meta = meta
        self.repository = repository
        self.center = center
        self.strokes = StrokeMath.sortedInDrawOrder(strokes)
        self.onSave = onSave
        self._document = State(initialValue: ObjectEditorDocument(meta: meta, texts: texts, images: images))
    }

    private var notebookDir: URL {
        repository.notebookDir(id: meta.id)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ObjectEditorCanvas(
                    document: $document,
                    meta: meta,
                    notebookDir: notebookDir,
                    center: center,
                    imageCache: imageCache,
                    strokes: strokes,
                    onEditText: { entry in
                        editingTextModal = .edit(entry)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                bottomPanel
                    .background(Color(uiColor: TulisPalette.uiCanvas))
            }
            .navigationTitle("Objek Halaman")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Batal") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Simpan") {
                        do {
                            try imageCache.commit(document.images, to: notebookDir)
                            onSave(document.texts, document.images)
                            dismiss()
                        } catch {
                            errorMessage = "Gambar gagal disimpan. \(error.localizedDescription)"
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .interactiveDismissDisabled(isImportingImage)
        .preferredColorScheme(.light)
        .tint(Color(uiColor: TulisPalette.uiInk))
        .overlay {
            if isImportingImage {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    ProgressView("Memuat gambar…")
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            handleFileImportResult(result)
        }
        .sheet(item: $editingTextModal) { target in
            ObjectEditorTextSheet(
                initialText: {
                    if case .edit(let entry) = target { return entry.item.text }
                    return ""
                }(),
                initialSize: {
                    if case .edit(let entry) = target { return entry.item.sizeWorld }
                    return ObjectEditorMath.defaultTextSizeWorld
                }(),
                initialWidth: {
                    if case .edit(let entry) = target { return entry.item.widthWorld }
                    return ObjectEditorMath.defaultTextWidthWorld
                }(),
                initialColorArgb: {
                    if case .edit(let entry) = target { return entry.item.colorArgb }
                    return ObjectEditorMath.defaultInkArgb
                }(),
                isNew: {
                    if case .new = target { return true }
                    return false
                }(),
                maxWidth: meta.mode == .paged ? meta.orientation.pageW : 1200,
                onCommit: { text, size, width, color in
                    switch target {
                    case .new:
                        _ = document.addText(
                            text,
                            at: (Float(center.x), Float(center.y)),
                            sizeWorld: size,
                            widthWorld: width,
                            colorArgb: color
                        )
                    case .edit(let entry):
                        _ = document.updateText(
                            id: entry.id,
                            text: text,
                            sizeWorld: size,
                            widthWorld: width,
                            colorArgb: color
                        )
                    }
                },
                onDelete: {
                    if case .edit(let entry) = target {
                        _ = document.deleteText(id: entry.id)
                    }
                }
            )
        }
        .alert(
            "Objek Halaman",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("Tutup") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Bottom Panel

    private var bottomPanel: some View {
        VStack(spacing: 10) {
            addAndObjectStrip
                .padding(.horizontal, 14)
                .padding(.top, 10)

            if let textEntry = document.selectedTextEntry {
                textInspector(for: textEntry)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            } else if let imageEntry = document.selectedImageEntry {
                imageInspector(for: imageEntry)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            } else {
                Text(
                    document.textEntries.isEmpty && document.imageEntries.isEmpty
                        ? "Belum ada teks atau gambar. Tambahkan dari tombol di atas."
                        : "Ketuk objek di kanvas atau daftar untuk memindah, mengubah ukuran, rotasi, atau menghapus."
                )
                .font(.footnote)
                .foregroundStyle(Color(uiColor: TulisPalette.uiInkSoft))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
    }

    private var addAndObjectStrip: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    editingTextModal = .new
                } label: {
                    Label("Tambah Teks", systemImage: "textformat")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.bordered)
                .tint(Color(uiColor: TulisPalette.uiInk))

                Button {
                    showFileImporter = true
                } label: {
                    Label("Impor Gambar", systemImage: "photo.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.bordered)
                .tint(Color(uiColor: TulisPalette.uiInk))
                .disabled(isImportingImage)
            }

            if !document.textEntries.isEmpty || !document.imageEntries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(document.imageEntries.enumerated()), id: \.element.id) { index, entry in
                            let selected = document.selection == .image(entry.id)
                            Button {
                                document.selection = .image(entry.id)
                            } label: {
                                Label("Gambar \(index + 1)", systemImage: "photo")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        selected
                                            ? Color(uiColor: TulisPalette.uiInk)
                                            : Color(uiColor: TulisPalette.uiCard),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(
                                        selected
                                            ? Color(uiColor: TulisPalette.uiCanvas)
                                            : Color(uiColor: TulisPalette.uiInk)
                                    )
                                    .overlay(
                                        Capsule().stroke(
                                            Color(uiColor: TulisPalette.uiInk).opacity(0.25),
                                            lineWidth: 1
                                        )
                                    )
                            }
                        }

                        ForEach(document.textEntries) { entry in
                            let selected = document.selection == .text(entry.id)
                            let labelText = entry.item.text
                                .replacingOccurrences(of: "\n", with: " ")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            let preview = labelText.isEmpty ? "Teks" : String(labelText.prefix(18))
                            Button {
                                document.selection = .text(entry.id)
                            } label: {
                                Label(preview, systemImage: "textformat")
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        selected
                                            ? Color(uiColor: TulisPalette.uiInk)
                                            : Color(uiColor: TulisPalette.uiCard),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(
                                        selected
                                            ? Color(uiColor: TulisPalette.uiCanvas)
                                            : Color(uiColor: TulisPalette.uiInk)
                                    )
                                    .overlay(
                                        Capsule().stroke(
                                            Color(uiColor: TulisPalette.uiInk).opacity(0.25),
                                            lineWidth: 1
                                        )
                                    )
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Text Inspector

    private func textInspector(for entry: ObjectEditorTextEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Teks")
                    .font(.subheadline.bold())
                    .foregroundStyle(Color(uiColor: TulisPalette.uiInk))

                Spacer()

                if document.textEntries.count > 1 {
                    Button {
                        _ = document.sendSelectedBackward()
                    } label: {
                        Image(systemName: "square.2.layers.3d.bottom.filled")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Mundurkan lapisan")

                    Button {
                        _ = document.bringSelectedForward()
                    } label: {
                        Image(systemName: "square.2.layers.3d.top.filled")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Majukan lapisan")
                }

                Button("Ke Pusat") {
                    _ = document.updateText(
                        id: entry.id,
                        x: Float(center.x) - entry.item.widthWorld * 0.5,
                        y: Float(center.y) - entry.item.heightWorld * 0.5
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Ubah") {
                    editingTextModal = .edit(entry)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    _ = document.deleteText(id: entry.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Hapus teks")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(TulisPalette.colors, id: \.self) { argb in
                        let isSelected = entry.item.colorArgb == argb
                        Button {
                            _ = document.updateText(id: entry.id, colorArgb: argb)
                        } label: {
                            Circle()
                                .fill(Color(uiColor: StrokeConversion.uiColor(fromArgb: argb)))
                                .frame(width: 26, height: 26)
                                .overlay(
                                    Circle().stroke(
                                        isSelected ? Color(uiColor: TulisPalette.uiInk) : Color.clear,
                                        lineWidth: 2.5
                                    )
                                    .padding(-3)
                                )
                        }
                        .accessibilityLabel(TulisPalette.colorName(for: argb))
                    }
                }
                .padding(.vertical, 3)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ukuran: \(Int(entry.item.sizeWorld.rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color(uiColor: TulisPalette.uiInkSoft))
                    Slider(
                        value: Binding(
                            get: { Double(entry.item.sizeWorld) },
                            set: { _ = document.updateText(id: entry.id, sizeWorld: Float($0)) }
                        ),
                        in: Double(ObjectEditorMath.minTextSizeWorld)...96
                    )
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Lebar: \(Int(entry.item.widthWorld.rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color(uiColor: TulisPalette.uiInkSoft))
                    Slider(
                        value: Binding(
                            get: { Double(entry.item.widthWorld) },
                            set: { _ = document.resizeText(id: entry.id, widthWorld: Float($0)) }
                        ),
                        in: Double(ObjectEditorMath.minTextWidthWorld)...Double(meta.mode == .paged ? meta.orientation.pageW : 1200)
                    )
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: TulisPalette.uiCard), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color(uiColor: TulisPalette.uiInk).opacity(0.18), lineWidth: 1)
        )
    }

    // MARK: - Image Inspector

    private func imageInspector(for entry: ObjectEditorImageEntry) -> some View {
        let maxW: Double = meta.mode == .paged ? Double(meta.orientation.pageW) : 2000
        let maxH: Double = meta.mode == .paged ? Double(meta.orientation.pageH) : 2000
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Gambar")
                    .font(.subheadline.bold())
                    .foregroundStyle(Color(uiColor: TulisPalette.uiInk))

                Spacer()

                if document.imageEntries.count > 1 {
                    Button {
                        _ = document.sendSelectedBackward()
                    } label: {
                        Image(systemName: "square.2.layers.3d.bottom.filled")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Mundurkan lapisan")

                    Button {
                        _ = document.bringSelectedForward()
                    } label: {
                        Image(systemName: "square.2.layers.3d.top.filled")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Majukan lapisan")
                }

                Button("Ke Pusat") {
                    _ = try? document.setImagePosition(
                        id: entry.id,
                        cx: Float(center.x),
                        cy: Float(center.y)
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    lockImageAspectRatio.toggle()
                } label: {
                    Image(systemName: lockImageAspectRatio ? "lock" : "lock.open")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(lockImageAspectRatio ? "Rasio terkunci" : "Rasio bebas")

                Button(role: .destructive) {
                    _ = document.deleteImage(id: entry.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Hapus gambar")
            }

            HStack(spacing: 8) {
                Text("Rotasi: \(Int(entry.item.rotationDeg.rounded()))°")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color(uiColor: TulisPalette.uiInkSoft))
                    .frame(width: 78, alignment: .leading)

                Slider(
                    value: Binding(
                        get: { Double(entry.item.rotationDeg) },
                        set: { _ = try? document.rotateImage(id: entry.id, rotationDeg: Float($0), snap: false) }
                    ),
                    in: -180...180
                )

                Button("-90°") {
                    _ = try? document.rotateImage(id: entry.id, deltaDeg: -90, snap: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("+90°") {
                    _ = try? document.rotateImage(id: entry.id, deltaDeg: 90, snap: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("0°") {
                    _ = try? document.rotateImage(id: entry.id, rotationDeg: 0, snap: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lebar: \(Int(entry.item.width.rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color(uiColor: TulisPalette.uiInkSoft))
                    Slider(
                        value: Binding(
                            get: { Double(entry.item.width) },
                            set: { newVal in
                                _ = try? document.resizeImage(
                                    id: entry.id,
                                    width: Float(newVal),
                                    height: entry.item.height,
                                    preserveAspect: lockImageAspectRatio
                                )
                            }
                        ),
                        in: Double(ObjectEditorMath.minImageWorldSide)...maxW
                    )
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Tinggi: \(Int(entry.item.height.rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color(uiColor: TulisPalette.uiInkSoft))
                    Slider(
                        value: Binding(
                            get: { Double(entry.item.height) },
                            set: { newVal in
                                _ = try? document.resizeImage(
                                    id: entry.id,
                                    width: entry.item.width,
                                    height: Float(newVal),
                                    preserveAspect: lockImageAspectRatio
                                )
                            }
                        ),
                        in: Double(ObjectEditorMath.minImageWorldSide)...maxH
                    )
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: TulisPalette.uiCard), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color(uiColor: TulisPalette.uiInk).opacity(0.18), lineWidth: 1)
        )
    }

    // MARK: - File Import

    private func handleFileImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            isImportingImage = true
            let dir = imageCache.staging
            let repo = repository
            let insertionCenter = center
            Task {
                defer { isImportingImage = false }
                do {
                    let imported = try await ObjectEditorImageImporter.importFromFileURL(
                        url,
                        into: dir,
                        repository: repo
                    )
                    _ = try document.addImage(
                        name: imported.name,
                        pixelWidth: imported.pixelWidth,
                        pixelHeight: imported.pixelHeight,
                        at: (Float(insertionCenter.x), Float(insertionCenter.y))
                    )
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct ObjectEditorTextSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var text: String
    @State private var sizeWorld: Float
    @State private var widthWorld: Float
    @State private var colorArgb: Int32

    let isNew: Bool
    let maxWidth: Float
    let onCommit: (String, Float, Float, Int32) -> Void
    let onDelete: () -> Void

    init(
        initialText: String,
        initialSize: Float,
        initialWidth: Float,
        initialColorArgb: Int32,
        isNew: Bool,
        maxWidth: Float,
        onCommit: @escaping (String, Float, Float, Int32) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self._text = State(initialValue: initialText)
        self._sizeWorld = State(initialValue: initialSize)
        self._widthWorld = State(initialValue: initialWidth)
        self._colorArgb = State(initialValue: initialColorArgb)
        self.isNew = isNew
        self.maxWidth = maxWidth
        self.onCommit = onCommit
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Isi Teks") {
                    TextEditor(text: $text)
                        .frame(minHeight: 110)
                }

                Section("Warna") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(TulisPalette.colors, id: \.self) { argb in
                                let selected = colorArgb == argb
                                Button {
                                    colorArgb = argb
                                } label: {
                                    Circle()
                                        .fill(Color(uiColor: StrokeConversion.uiColor(fromArgb: argb)))
                                        .frame(width: 30, height: 30)
                                        .overlay(
                                            Circle().stroke(
                                                selected ? Color(uiColor: TulisPalette.uiInk) : Color.clear,
                                                lineWidth: 2.5
                                            )
                                            .padding(-3)
                                        )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(TulisPalette.colorName(for: argb))
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("Ukuran & Lebar") {
                    VStack(alignment: .leading) {
                        Text("Ukuran huruf: \(Int(sizeWorld.rounded()))")
                            .font(.subheadline.monospacedDigit())
                        Slider(
                            value: Binding(
                                get: { Double(sizeWorld) },
                                set: { sizeWorld = Float($0) }
                            ),
                            in: Double(ObjectEditorMath.minTextSizeWorld)...96
                        )
                    }
                    VStack(alignment: .leading) {
                        Text("Lebar kotak: \(Int(widthWorld.rounded()))")
                            .font(.subheadline.monospacedDigit())
                        Slider(
                            value: Binding(
                                get: { Double(widthWorld) },
                                set: { widthWorld = Float($0) }
                            ),
                            in: Double(ObjectEditorMath.minTextWidthWorld)...Double(max(maxWidth, 200))
                        )
                    }
                }

                if !isNew {
                    Section {
                        Button("Hapus Teks", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "Tambah Teks" : "Ubah Teks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Batal") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Simpan") {
                        onCommit(text, sizeWorld, widthWorld, colorArgb)
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif
