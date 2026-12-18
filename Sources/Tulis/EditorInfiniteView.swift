#if canImport(UIKit)
import SwiftUI
import TulisCore

public struct EditorInfiniteView: View {
    @ObservedObject var viewModel: EditorViewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var overview: (image: UIImage, world: CGRect)?
    private struct ObjectSession: Identifiable {
        let id: Int
        let center: CGPoint
        let texts: [TextItem]
        let images: [PageImage]
        let strokes: [Stroke]
    }

    @State private var objects: ObjectSession?
    @State private var showPages = false
    @State private var showDeleteConfirmation = false

    public init(viewModel: EditorViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack {
            CanvasRepresentable(editorState: viewModel)
                .ignoresSafeArea()
                .allowsHitTesting(viewModel.loadError == nil || viewModel.notebookMeta.mode == .paged)

            if let message = viewModel.loadError {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Color(TulisPalette.uiInk))
                    .padding(12)
                    .background(Color(TulisPalette.uiCard))
                    .frame(maxWidth: 360)
                    .padding(.top, 64)
                    .frame(maxHeight: .infinity, alignment: .top)
            }

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                HStack {
                    centerButton
                    Spacer()
                    Button {
                        guard let view = viewModel.canvasContainerView else { return }
                        let vp = view.currentViewport()
                        let index = viewModel.currentPageIndex
                        let offset = view.pageStack?.offsetY(for: index) ?? 0
                        var x = (Float(view.bounds.midX) - vp.tx) / vp.scale
                        var y = (Float(view.bounds.midY) - vp.ty) / vp.scale - offset
                        if let stack = view.pageStack {
                            x = min(max(x, 0), stack.pageWidth)
                            y = min(max(y, 0), stack.pageHeight)
                        }
                        overview = nil
                        objects = ObjectSession(id: index, center: CGPoint(x: CGFloat(x), y: CGFloat(y)),
                                                texts: viewModel.loadedTexts, images: viewModel.loadedImages,
                                                strokes: view.pageStack == nil ? view.extractStrokes() : view.extractStrokes(forPage: index))
                    } label: {
                        Image(systemName: "text.badge.plus").frame(width: 40, height: 38)
                            .background(Color(uiColor: TulisPalette.uiCard), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .disabled(viewModel.loadError != nil)
                    .accessibilityLabel("Teks dan gambar")
                    if viewModel.notebookMeta.mode == .infinite {
                        Button {
                            overview = overview == nil ? viewModel.preview() : nil
                        } label: {
                            Image(systemName: "map").frame(width: 40, height: 38)
                                .background(Color(uiColor: TulisPalette.uiCard), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .accessibilityLabel("Peta mini")
                    }
                    zoomIndicator
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                if viewModel.notebookMeta.mode == .paged {
                    pageControls.padding(.top, 8)
                }
                if let overview {
                    Image(uiImage: overview.image)
                        .resizable().frame(width: 180, height: 180)
                        .border(Color(uiColor: TulisPalette.uiInk))
                        .onTapGesture { location in
                            let x = overview.world.minX + location.x * overview.world.width / 180
                            let y = overview.world.minY + location.y * overview.world.height / 180
                            viewModel.navigate(to: CGPoint(x: x, y: y))
                            self.overview = nil
                        }
                        .accessibilityLabel("Ketuk posisi tujuan pada peta")
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 16)
                }
                if let error = viewModel.saveError {
                    Button(error) { viewModel.saveNow() }
                        .padding(8).background(.regularMaterial)
                }
                Spacer()

                if viewModel.showToolOptions {
                    toolOptionsPopover
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                bottomToolbar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            if newPhase == .background || newPhase == .inactive {
                viewModel.saveNow()
                viewModel.saveThumbnail()
            }
        }
        .onDisappear {
            viewModel.saveNow()
        }
        .sheet(item: $objects) { session in
            ObjectEditorView(meta: viewModel.notebookMeta, repository: viewModel.repository,
                             texts: session.texts, images: session.images, center: session.center, strokes: session.strokes) { texts, images in
                if viewModel.currentPageIndex != session.id { viewModel.goToPage(session.id) }
                viewModel.replaceObjects(texts: texts, images: images)
                viewModel.saveNow()
            }
        }
        .sheet(isPresented: $showPages) {
            NavigationStack {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120))], spacing: 20) {
                        ForEach(0..<viewModel.notebookMeta.pageCount, id: \.self) { index in
                            Button {
                                viewModel.goToPage(index)
                                showPages = false
                            } label: {
                                VStack {
                                    if let data = viewModel.repository.readPageThumb(id: viewModel.notebookMeta.id, index: index),
                                       let image = UIImage(data: data) {
                                        Image(uiImage: image).resizable().scaledToFit().frame(height: 120)
                                    } else {
                                        Image(systemName: "doc").font(.largeTitle).frame(height: 120)
                                    }
                                    Text("Halaman \(index + 1)")
                                        .bold(index == viewModel.currentPageIndex)
                                }
                            }
                        }
                    }.padding()
                }
                .navigationTitle("Daftar halaman")
                .toolbar { Button("Tutup") { showPages = false } }
            }
        }
        .confirmationDialog(
            "Hapus halaman ini?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Hapus", role: .destructive) {
                viewModel.deleteCurrentPage()
            }
            Button("Batal", role: .cancel) {}
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                guard viewModel.saveBeforeExit() else { return }
                viewModel.saveThumbnail()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(Color(uiColor: TulisPalette.uiInk))
                    .frame(width: 44, height: 44)
            }
            .background(Color(uiColor: TulisPalette.uiCard))
            .cornerRadius(12)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color(uiColor: TulisPalette.uiInk), lineWidth: 2)
            )

            HStack(spacing: 8) {
                Image(systemName: "book.closed")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(Color(uiColor: TulisPalette.uiInk))

                Text(viewModel.notebookMeta.title)
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundColor(Color(uiColor: TulisPalette.uiInk))
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(Color(uiColor: TulisPalette.uiCard))
            .cornerRadius(12)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color(uiColor: TulisPalette.uiInk), lineWidth: 2)
            )

            Spacer()

            if viewModel.isSaving {
                ProgressView()
                    .tint(Color(uiColor: TulisPalette.uiInk))
                    .frame(width: 32, height: 44)
            }

            HStack(spacing: 2) {
                Button {
                    viewModel.performUndo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(Color(uiColor: TulisPalette.uiInk))
                        .frame(width: 44, height: 44)
                }
                .disabled(!viewModel.canUndo)
                .opacity(viewModel.canUndo ? 1.0 : 0.35)

                Button {
                    viewModel.performRedo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(Color(uiColor: TulisPalette.uiInk))
                        .frame(width: 44, height: 44)
                }
                .disabled(!viewModel.canRedo)
                .opacity(viewModel.canRedo ? 1.0 : 0.35)
            }
            .padding(.horizontal, 4)
            .frame(height: 44)
            .background(Color(uiColor: TulisPalette.uiCard))
            .cornerRadius(12)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color(uiColor: TulisPalette.uiInk), lineWidth: 2)
            )
        }
    }

    private var centerButton: some View {
        Button {
            viewModel.resetCenter()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "scope")
                    .font(.system(size: 16, weight: .bold))
                Text("Pusatkan")
                    .font(.system(size: 15, weight: .medium, design: .rounded))
            }
            .foregroundColor(Color(uiColor: TulisPalette.uiInk))
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Color(uiColor: TulisPalette.uiCard))
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color(uiColor: TulisPalette.uiInk), lineWidth: 2)
            )
        }
    }

    private var pageControls: some View {
        HStack(spacing: 6) {
            Button {
                viewModel.previousPage()
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 34, height: 34)
            }
            .disabled(viewModel.currentPageIndex == 0)

            Button {
                viewModel.saveThumbnail()
                showPages = true
            } label: {
                Label("\(viewModel.currentPageIndex + 1) / \(viewModel.notebookMeta.pageCount)", systemImage: "square.grid.2x2")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.7).frame(width: 98)
            }
            .accessibilityLabel("Daftar halaman")

            Button {
                viewModel.nextPage()
            } label: {
                Image(systemName: "chevron.right")
                    .frame(width: 34, height: 34)
            }
            .disabled(viewModel.currentPageIndex >= viewModel.notebookMeta.pageCount - 1)

            Button {
                viewModel.addPage()
            } label: {
                Image(systemName: "plus")
                    .frame(width: 34, height: 34)
            }

            if viewModel.notebookMeta.pageCount > 1 {
                Button {
                    showDeleteConfirmation = true
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 34, height: 34)
                }
            }
        }
        .foregroundColor(Color(uiColor: TulisPalette.uiInk))
        .padding(.horizontal, 8)
        .background(Color(uiColor: TulisPalette.uiCard))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(uiColor: TulisPalette.uiInk), lineWidth: 2)
        )
    }

    private var zoomIndicator: some View {
        Button {
            viewModel.resetCenter()
        } label: {
            Text("\(viewModel.zoomPercentage)%")
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundColor(Color(uiColor: TulisPalette.uiInk))
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Color(uiColor: TulisPalette.uiCard))
                .cornerRadius(10)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color(uiColor: TulisPalette.uiInk), lineWidth: 2)
                )
        }
    }

    private var bottomToolbar: some View {
        HStack(spacing: 6) {
            toolButton(title: "Pena", systemImage: "pencil.tip", tool: .pen)
            toolButton(title: "Spidol", systemImage: "paintbrush.pointed", tool: .marker)
            toolButton(title: "Stabilo", systemImage: "highlighter", tool: .highlighter)
            toolButton(title: "Hapus", systemImage: "eraser", tool: .eraser)
            toolButton(title: "Geser", systemImage: "hand.draw", tool: .pan)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(uiColor: TulisPalette.uiCard))
        .cornerRadius(18)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color(uiColor: TulisPalette.uiInk), lineWidth: 2)
        )
    }

    private func toolButton(title: String, systemImage: String, tool: Tool) -> some View {
        let isSelected = viewModel.activeTool == tool
        return Button {
            viewModel.selectTool(tool)
        } label: {
            VStack(spacing: 2) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: systemImage)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(Color(uiColor: TulisPalette.uiInk))
                        .frame(width: 28, height: 28)

                    if (tool == .pen || tool == .marker || tool == .highlighter) {
                        Circle()
                            .fill(Color(uiColor: StrokeConversion.uiColor(fromArgb: ToolPreferences.color(for: tool))))
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(Color(uiColor: TulisPalette.uiInk), lineWidth: 1))
                            .offset(x: 4, y: -2)
                    }
                }

                Text(title)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(Color(uiColor: TulisPalette.uiInk))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(isSelected ? Color(uiColor: TulisPalette.uiYellow) : Color.clear)
            .cornerRadius(12)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isSelected ? Color(uiColor: TulisPalette.uiInk) : Color.clear, lineWidth: isSelected ? 2 : 0)
            )
        }
    }

    private var toolOptionsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Warna")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundColor(Color(uiColor: TulisPalette.uiInkSoft))

            HStack(spacing: 12) {
                ForEach(TulisPalette.colors, id: \.self) { colorArgb in
                    let isChosen = (viewModel.currentColor == colorArgb)
                    Button {
                        viewModel.setColor(colorArgb)
                    } label: {
                        Circle()
                            .fill(Color(uiColor: StrokeConversion.uiColor(fromArgb: colorArgb)))
                            .frame(width: 32, height: 32)
                            .overlay(
                                Circle()
                                    .stroke(Color(uiColor: TulisPalette.uiInk), lineWidth: isChosen ? 3 : 1)
                            )
                            .overlay(
                                isChosen ?
                                Circle()
                                    .stroke(Color.white, lineWidth: 2)
                                    .padding(2) : nil
                            )
                    }
                }
            }

            Text("Ketebalan")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundColor(Color(uiColor: TulisPalette.uiInkSoft))
                .padding(.top, 4)

            HStack(spacing: 12) {
                Slider(
                    value: Binding(
                        get: { Double(viewModel.currentWidth) },
                        set: { viewModel.setWidth(Float($0)) }
                    ),
                    in: Double(ToolPreferences.widthRange(for: viewModel.activeTool).lowerBound)...Double(ToolPreferences.widthRange(for: viewModel.activeTool).upperBound)
                )
                .tint(Color(uiColor: TulisPalette.uiInk))

                Text(String(format: "%.1f", viewModel.currentWidth))
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(uiColor: TulisPalette.uiInk))
                    .frame(width: 38, alignment: .trailing)
            }

            Divider()
                .padding(.vertical, 2)

            Toggle(isOn: $viewModel.fingerDraws) {
                Text("Jari bisa menggambar")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundColor(Color(uiColor: TulisPalette.uiInk))
            }
            .tint(Color(uiColor: TulisPalette.uiYellow))
        }
        .padding(14)
        .background(Color(uiColor: TulisPalette.uiCard))
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color(uiColor: TulisPalette.uiInk), lineWidth: 2)
        )
    }
}
#endif
