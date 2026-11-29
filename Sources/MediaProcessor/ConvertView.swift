import MediaCore
import SwiftUI
import UniformTypeIdentifiers

struct ConvertView: View {
    @ObservedObject var model: ConvertModel
    @EnvironmentObject private var app: AppState
    @Local private var showInspector = true

    var body: some View {
        Group {
            if model.items.isEmpty {
                EmptyDropView(symbol: "arrow.triangle.2.circlepath", title: "Drop Files to Convert",
                              message: "Change images between JPEG, PNG, HEIC and WebP, and MOV videos to MP4 (or back). Originals are never modified.",
                              buttonTitle: "Choose Files…", action: chooseFiles) {
                    Button("Paste from Clipboard") { app.paste(into: .convert) }
                }
            } else {
                List(selection: $model.selection) {
                    ForEach(model.items) { item in
                        ConvertRow(item: item, target: model.targetExtension(for: item))
                            .tag(item.id)
                            .contextMenu {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([item.outputURL ?? item.url])
                                }
                                SendToMenu(from: .convert, urls: [item.outputURL ?? item.url])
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
        .dropDestination(for: URL.self) { urls, _ in app.drop(urls, on: .convert) }
        .navigationTitle("Convert Format")
        .navigationSubtitle(model.summary)
        .toolbar {
            ToolbarItemGroup {
                Button(action: chooseFiles) { Label("Add Files", systemImage: "plus") }
                    .help("Add images or videos")
                Button { app.paste(into: .convert) } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .help("Paste a copied image (⌘V)")
                Button { model.clear() } label: { Label("Clear", systemImage: "trash") }
                    .help("Remove all files from the list")
                    .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem(placement: .primaryAction) {
                if model.isRunning {
                    Button(role: .cancel) { model.cancel() } label: {
                        Label("Stop", systemImage: "stop.fill").labelStyle(.titleAndIcon)
                    }
                } else {
                    Button { model.start() } label: {
                        Label("Convert", systemImage: "arrow.triangle.2.circlepath").labelStyle(.titleAndIcon)
                    }
                    .primaryActionStyle()
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.items.isEmpty)
                }
            }
            ToolbarItem {
                SendToMenu(from: .convert, urls: model.resultURLs).disabled(model.items.isEmpty)
            }
            ToolbarItem {
                Button { showInspector.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                    .help("Show or hide settings")
            }
        }
        .inspector(isPresented: $showInspector) {
            Form {
                Section("Images") {
                    Picker("Convert To", selection: $model.imageFormat) {
                        ForEach(ConvertModel.imageFormats) { Text($0.title).tag($0) }
                    }
                    if model.imageFormat != .png {
                        SliderRow(title: "Quality", value: $model.quality, range: 0.1...1, scale: 100)
                    }
                    Toggle("Keep Metadata", isOn: $model.keepMetadata)
                    if model.imageFormat == .webp {
                        Text("At 100% quality WebP is saved lossless.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if model.imageFormat == .jpeg {
                        Text("JPEG has no transparency: transparent areas become white.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Videos") {
                    Picker("Convert To", selection: $model.container) {
                        ForEach(VideoContainer.allCases) { Text($0.title).tag($0) }
                    }
                    Text("Video and audio are copied as they are whenever the new format allows it, so conversion is fast and loses no quality. Otherwise the video is re-encoded at high quality.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                OutputSection(destination: $model.destination, suffix: $model.suffix)
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 270, ideal: 300, max: 380)
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { model.add(panel.urls) }
    }
}

struct ConvertRow: View {
    let item: ConvertModel.Item
    let target: String

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(image: item.thumbnail)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(verbatim: "\(item.url.pathExtension.uppercased()) → \(target.uppercased()) · \(formatBytes(item.originalBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            switch item.status {
            case .pending:
                EmptyView()
            case .processing(let progress):
                if let progress {
                    ProgressView(value: progress).frame(width: 140)
                } else {
                    ProgressView().controlSize(.small)
                }
            case .done(let note):
                VStack(alignment: .trailing, spacing: 2) {
                    Label(item.outputURL?.lastPathComponent ?? "Done", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .lineLimit(1)
                    Text(verbatim: "\(note) · \(formatBytes(item.outputBytes ?? 0))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .skipped(let reason):
                Text(reason).foregroundStyle(.secondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}
