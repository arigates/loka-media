import MediaCore
import SwiftUI

struct WatermarkView: View {
    @ObservedObject var model: BatchImageModel
    @EnvironmentObject private var app: AppState
    @Local private var showInspector = true
    @Local private var preview: CGImage?

    private struct PreviewKey: Hashable {
        var url: URL?
        var settings: WatermarkSettings
    }

    var body: some View {
        Group {
            if model.items.isEmpty {
                EmptyDropView(symbol: "seal", title: "Drop Images to Watermark",
                              message: "Add a text or logo watermark to one image or a whole batch. The preview updates as you adjust.",
                              buttonTitle: "Choose Images…") { model.add(Files.open(.image)) } extra: {
                    Button("Paste from Clipboard") { app.paste(into: .watermark) }
                }
            } else {
                VStack(spacing: 0) {
                    ZStack {
                        if let preview {
                            Image(decorative: preview, scale: 1)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                                .padding(28)
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    ImageFilmstrip(model: model, tool: .watermark)
                }
                .background(Color(nsColor: .underPageBackgroundColor))
            }
        }
        .task(id: PreviewKey(url: model.selectedItem?.url, settings: model.watermark)) {
            guard let url = model.selectedItem?.url else {
                preview = nil
                return
            }
            let settings = model.watermark
            let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let base = PreviewCache.shared.image(for: url) else { return nil }
                return Watermarker.apply(to: base, settings: settings)
            }.value
            if !Task.isCancelled { preview = image }
        }
        .dropDestination(for: URL.self) { urls, _ in app.drop(urls, on: .watermark) }
        .navigationTitle("Watermark")
        .navigationSubtitle(model.summary)
        .toolbar {
            ToolbarItemGroup {
                Button { model.add(Files.open(.image)) } label: { Label("Add Images", systemImage: "plus") }
                    .help("Add images")
                Button { app.paste(into: .watermark) } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .help("Paste a copied image (⌘V)")
                Button { model.clear() } label: { Label("Clear", systemImage: "trash") }
                    .help("Remove all images from the list")
                    .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.run(useWatermark: true) } label: {
                    Label(model.isRunning ? "Exporting…" : "Export All", systemImage: "square.and.arrow.up")
                        .labelStyle(.titleAndIcon)
                }
                .primaryActionStyle()
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem {
                SendToMenu(from: .watermark, urls: model.resultURLs).disabled(model.items.isEmpty)
            }
            ToolbarItem {
                Button { showInspector.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                    .help("Show or hide settings")
            }
        }
        .inspector(isPresented: $showInspector) {
            Form {
                watermarkSections
                ImageFormatSection(settings: $model.settings)
                OutputSection(destination: $model.destination, suffix: $model.suffix)
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 270, ideal: 300, max: 380)
        }
    }

    @ViewBuilder
    private var watermarkSections: some View {
        Section("Watermark") {
            Picker("Type", selection: $model.watermark.kind) {
                Text("Text").tag(WatermarkSettings.Kind.text)
                Text("Image").tag(WatermarkSettings.Kind.image)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if model.watermark.kind == .text {
                TextField("Text", text: $model.watermark.text)
                ColorPicker("Color", selection: Binding(
                    get: { Color(model.watermark.color) },
                    set: { model.watermark.color = $0.rgba }
                ), supportsOpacity: false)
                Toggle("Bold", isOn: $model.watermark.bold)
                Toggle("Shadow", isOn: $model.watermark.shadow)
            } else {
                LabeledContent("Logo") {
                    Button(model.watermark.imageURL?.lastPathComponent ?? "Choose Image…") {
                        if let url = Files.open(.image, multiple: false).first { model.watermark.imageURL = url }
                    }
                }
                if model.watermark.imageURL == nil {
                    Text("A PNG with a transparent background works best.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }

        Section("Appearance") {
            SliderRow(title: "Size", value: $model.watermark.size, range: 0.05...1, scale: 100)
            SliderRow(title: "Opacity", value: $model.watermark.opacity, range: 0.05...1, scale: 100)
            SliderRow(title: "Rotation", value: $model.watermark.rotation, range: -90...90, unit: "°")
        }

        Section("Placement") {
            Toggle("Tile Across Image", isOn: $model.watermark.tiled)
            if !model.watermark.tiled {
                LabeledContent("Position") { PositionGrid(selection: $model.watermark.position) }
                SliderRow(title: "Margin", value: $model.watermark.margin, range: 0...0.2, scale: 100)
            }
        }
    }
}

/// 3×3 anchor picker.
struct PositionGrid: View {
    @Binding var selection: WatermarkSettings.Position

    var body: some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { column in
                        let position = WatermarkSettings.Position(rawValue: row * 3 + column) ?? .center
                        Button { selection = position } label: {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(selection == position ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary))
                                .frame(width: 28, height: 20)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(describing: position))
                    }
                }
            }
        }
    }
}

/// Keeps the downscaled preview base so slider drags only redo the watermark pass.
final class PreviewCache: @unchecked Sendable {
    static let shared = PreviewCache()
    private let lock = NSLock()
    private var url: URL?
    private var image: CGImage?

    func image(for url: URL) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        if self.url == url, let image { return image }
        image = ImageEngine.loadImage(url: url, maxPixel: 1600)
        self.url = url
        return image
    }
}
