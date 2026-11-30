import MediaCore
import SwiftUI

struct CompressPDFView: View {
    @ObservedObject var model: PDFModel
    @EnvironmentObject private var app: AppState
    @Local private var showInspector = true

    var body: some View {
        Group {
            if model.items.isEmpty {
                EmptyDropView(symbol: Tool.pdf.symbol, title: "Drop PDFs to Compress",
                              message: "Shrinks the images inside a PDF. Text and drawings are left untouched, so they stay sharp and selectable. Originals are never modified.",
                              buttonTitle: "Choose PDFs…") { model.add(Files.open(.pdf)) }
            } else {
                List(selection: $model.selection) {
                    ForEach(model.items) { item in
                        PDFRow(item: item)
                            .tag(item.id)
                            .contextMenu {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([item.outputURL ?? item.url])
                                }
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
        .dropDestination(for: URL.self) { urls, _ in app.drop(urls, on: .pdf) }
        .navigationTitle("Compress PDF")
        .navigationSubtitle(model.summary)
        .toolbar {
            ToolbarItemGroup {
                Button { model.add(Files.open(.pdf)) } label: { Label("Add PDFs", systemImage: "plus") }
                    .help("Add PDFs")
                Button { app.paste(into: .pdf) } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .help("Paste PDF files copied in Finder (⌘V)")
                Button { model.clear() } label: { Label("Clear", systemImage: "trash") }
                    .help("Remove all PDFs from the list")
                    .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.start() } label: {
                    Label(model.isRunning ? "Compressing…" : "Compress", systemImage: "bolt.fill")
                        .labelStyle(.titleAndIcon)
                }
                .primaryActionStyle()
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem {
                Button { showInspector.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                    .help("Show or hide settings")
            }
        }
        .inspector(isPresented: $showInspector) {
            Form {
                Section("Quality") {
                    Picker("Preset", selection: $model.settings.preset) {
                        ForEach(PDFPreset.allCases) { Text($0.title).tag($0) }
                    }
                    if model.settings.preset == .custom {
                        SliderRow(title: "Image Quality", value: $model.settings.customQuality, range: 0.05...1, scale: 100)
                        SliderRow(title: "Largest Image Side", value: $model.settings.customMaxPixels, range: 400...4000, unit: "px")
                    } else {
                        LabeledContent("Image Quality", value: "\(Int(model.settings.imageQuality * 100))%")
                        LabeledContent("Largest Image Side", value: "\(model.settings.maxImagePixels) px")
                    }
                    Text("Only the pictures inside the PDF are recompressed. A PDF that is mostly text has little to gain, and is skipped if it would not get smaller.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                OutputSection(destination: $model.destination, suffix: $model.suffix)
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 270, ideal: 300, max: 380)
        }
    }
}

struct PDFRow: View {
    let item: PDFModel.Item

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(image: item.thumbnail)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(verbatim: item.pages.map { "\($0) page\($0 == 1 ? "" : "s")" } ?? " ")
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
