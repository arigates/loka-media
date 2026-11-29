import MediaCore
import SwiftUI

struct CompressView: View {
    @ObservedObject var model: BatchImageModel
    @EnvironmentObject private var app: AppState
    @Local private var showInspector = true

    var body: some View {
        Group {
            if model.items.isEmpty {
                EmptyDropView(symbol: "photo.stack", title: "Drop Images to Compress",
                              message: "JPEG, PNG, HEIC, TIFF, WebP and more. Drop files or whole folders. Originals are never modified.",
                              buttonTitle: "Choose Images…") { model.add(Files.open(.image)) } extra: {
                    Button("Paste from Clipboard") { app.paste(into: .images) }
                }
            } else {
                List(selection: $model.selection) {
                    ForEach(model.items) { item in
                        ImageRow(item: item)
                            .tag(item.id)
                            .contextMenu {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([item.outputURL ?? item.url])
                                }
                                SendToMenu(from: .images, urls: [item.outputURL ?? item.url])
                                Button("Remove") { model.remove(item.id) }.disabled(model.isRunning)
                            }
                    }
                }
                .listStyle(.inset)
                .onDeleteCommand {
                    if let id = model.selection, !model.isRunning { model.remove(id) }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in app.drop(urls, on: .images) }
        .navigationTitle("Compress Images")
        .navigationSubtitle(model.summary)
        .toolbar {
            ToolbarItemGroup {
                Button { model.add(Files.open(.image)) } label: { Label("Add Images", systemImage: "plus") }
                    .help("Add images")
                Button { app.paste(into: .images) } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .help("Paste a copied image (⌘V)")
                Button { model.clear() } label: { Label("Clear", systemImage: "trash") }
                    .help("Remove all images from the list")
                    .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.run(useWatermark: false) } label: {
                    Label(model.isRunning ? "Compressing…" : "Compress", systemImage: "bolt.fill")
                        .labelStyle(.titleAndIcon)
                }
                .primaryActionStyle()
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem {
                SendToMenu(from: .images, urls: model.resultURLs).disabled(model.items.isEmpty)
            }
            ToolbarItem {
                Button { showInspector.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                    .help("Show or hide settings")
            }
        }
        .inspector(isPresented: $showInspector) {
            Form {
                ImageFormatSection(settings: $model.settings)
                Section("Resize") {
                    Picker("Mode", selection: $model.settings.resizeMode) {
                        ForEach(ResizeMode.allCases) { Text($0.title).tag($0) }
                    }
                    switch model.settings.resizeMode {
                    case .none:
                        EmptyView()
                    case .percent:
                        SliderRow(title: "Scale", value: $model.settings.resizePercent, range: 5...100, unit: "%")
                    default:
                        TextField("Pixels", value: $model.settings.resizePixels, format: .number.grouping(.never))
                    }
                    if model.settings.resizeMode != .none {
                        Text("Aspect ratio is kept. Images are never enlarged.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                OutputSection(destination: $model.destination, suffix: $model.suffix)
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 260, ideal: 290, max: 380)
        }
    }
}

/// Format and quality controls, shared with the Watermark tool.
struct ImageFormatSection: View {
    @Binding var settings: ImageSettings

    var body: some View {
        Section("Format") {
            Picker("Format", selection: $settings.format) {
                ForEach(ImageFormat.allCases) { Text($0.title).tag($0) }
            }
            if settings.format != .png {
                SliderRow(title: "Quality",
                          value: $settings.quality, range: 0.1...1, scale: 100)
                if settings.format == .webp {
                    Text("At 100% quality WebP is saved lossless.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if settings.format == .png || settings.format == .original {
                Toggle("Smart Lossy PNG", isOn: $settings.pngLossy)
                if settings.pngLossy {
                    Picker("Colors", selection: $settings.pngColors) {
                        ForEach([256, 128, 64, 32, 16], id: \.self) { Text("\($0)").tag($0) }
                    }
                    Toggle("Dithering", isOn: $settings.pngDither)
                    Text("Reduces PNGs to an optimised colour palette for much smaller files. Transparency is preserved.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle("Keep Metadata", isOn: $settings.keepMetadata)
        }
    }
}

struct ImageRow: View {
    let item: BatchImageModel.Item

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(image: item.thumbnail)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(item.dimensions.isEmpty ? " " : item.dimensions)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            switch item.status {
            case .pending:
                Text(formatBytes(item.originalBytes)).foregroundStyle(.secondary).monospacedDigit()
            case .processing:
                ProgressView().controlSize(.small)
            case .done:
                Text("\(formatBytes(item.originalBytes)) → \(formatBytes(item.outputBytes ?? 0))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                SavingsBadge(original: item.originalBytes, output: item.outputBytes ?? 0)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}
