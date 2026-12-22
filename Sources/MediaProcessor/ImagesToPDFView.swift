import MediaCore
import SwiftUI

struct ImagesToPDFView: View {
    @ObservedObject var model: ImagesToPDFModel
    @EnvironmentObject private var app: AppState
    @Local private var showInspector = true

    var body: some View {
        Group {
            if model.items.isEmpty {
                EmptyDropView(symbol: Tool.imagesPDF.symbol, title: "Drop Images to Make a PDF",
                              message: "Each picture becomes a page. Put them in order, then save one PDF, or one PDF per image. JPEG, PNG, HEIC, WebP and more.",
                              buttonTitle: "Choose Images…") { model.add(Files.open(.image)) }
            } else {
                List(selection: $model.selection) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        ImagesToPDFRow(item: item, page: model.combine ? index + 1 : nil)
                            .tag(item.id)
                            .contextMenu {
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.outputURL ?? item.url]) }
                                Button("Move Up") { model.shift(item.id, by: -1) }.disabled(index == 0 || model.isRunning)
                                Button("Move Down") { model.shift(item.id, by: 1) }.disabled(index == model.items.count - 1 || model.isRunning)
                                if let output = item.outputURL { SendToMenu(from: .imagesPDF, urls: [output]) }
                                Button("Remove") { model.remove(item.id) }.disabled(model.isRunning)
                            }
                    }
                    .onMove { source, destination in
                        if !model.isRunning { model.move(from: source, to: destination) }
                    }
                }
                .listStyle(.inset)
                .onDeleteCommand {
                    if let id = model.selection, !model.isRunning { model.remove(id) }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { resultBar }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in app.drop(urls, on: .imagesPDF) }
        .navigationTitle("Image to PDF")
        .navigationSubtitle(model.summary)
        .toolbar {
            ToolbarItemGroup {
                Button { model.add(Files.open(.image)) } label: { Label("Add Images", systemImage: "plus") }
                    .help("Add images")
                Button { app.paste(into: .imagesPDF) } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .help("Paste a copied image (⌘V)")
                Button { model.sortByName() } label: { Label("Sort by Name", systemImage: "arrow.up.arrow.down") }
                    .help("Put the images in name order")
                    .disabled(model.items.count < 2 || model.isRunning)
                Button { model.clear() } label: { Label("Clear", systemImage: "trash") }
                    .help("Remove all images from the list")
                    .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem(placement: .primaryAction) {
                if model.isRunning {
                    Button(role: .cancel) { model.cancel() } label: {
                        Label("Stop", systemImage: "stop.fill").labelStyle(.titleAndIcon)
                    }
                } else {
                    Button { model.start() } label: {
                        Label(model.combine || model.items.count < 2 ? "Create PDF" : "Create PDFs", systemImage: "doc.badge.plus")
                            .labelStyle(.titleAndIcon)
                    }
                    .primaryActionStyle()
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.items.isEmpty)
                }
            }
            ToolbarItem {
                SendToMenu(from: .imagesPDF, urls: model.resultURLs).disabled(model.resultURLs.isEmpty)
            }
            ToolbarItem {
                Button { showInspector.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                    .help("Show or hide settings")
            }
        }
        .inspector(isPresented: $showInspector) {
            Form {
                Section("PDF") {
                    Picker("Create", selection: $model.combine) {
                        Text("One PDF").tag(true)
                        Text("One PDF per Image").tag(false)
                    }
                    if model.combine {
                        TextField("Name", text: $model.name, prompt: Text(model.defaultName))
                        Text("Drag the images into the order you want the pages.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Page") {
                    Picker("Size", selection: $model.settings.pageSize) {
                        ForEach(PDFPageSize.allCases) { Text($0.title).tag($0) }
                    }
                    if model.settings.pageSize != .fit {
                        Picker("Orientation", selection: $model.settings.orientation) {
                            ForEach(PDFPageOrientation.allCases) { Text($0.title).tag($0) }
                        }
                    }
                    Picker("Margins", selection: $model.settings.margin) {
                        Text("None").tag(0.0)
                        Text("Narrow").tag(18.0)
                        Text("Normal").tag(36.0)
                        Text("Wide").tag(72.0)
                    }
                }
                Section("Images") {
                    Picker("Quality", selection: $model.settings.lossless) {
                        Text("Compressed").tag(false)
                        Text("Original").tag(true)
                    }
                    if !model.settings.lossless {
                        SliderRow(title: "Compression Quality", value: $model.settings.quality, range: 0.1...1, scale: 100)
                    }
                    Text(model.settings.lossless
                        ? "Every pixel is kept. Photos that are not JPEGs can make a very large PDF."
                        : "Pictures are stored as JPEG, which keeps the PDF small. A JPEG is never made bigger than it was.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                OutputSection(destination: $model.destination, suffix: $model.suffix, showsSuffix: !model.combine)
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 270, ideal: 300, max: 380)
        }
    }

    /// Progress while working, then the finished PDF with ways to get to it.
    @ViewBuilder private var resultBar: some View {
        switch model.state {
        case .idle:
            EmptyView()
        case .running(let progress):
            bar {
                ProgressView(value: progress).frame(maxWidth: 260)
                Text("\(Int(progress * 100))%").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
            }
        case .done(let text):
            bar {
                Label(text, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                if let first = model.resultURLs.first {
                    if model.resultURLs.count == 1 { Button("Open") { NSWorkspace.shared.open(first) } }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(model.resultURLs.prefix(50))) }
                }
            }
        case .failed(let message):
            bar {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(2)
                Spacer()
            }
        }
    }

    private func bar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12, content: content)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .background(.bar)
    }
}

struct ImagesToPDFRow: View {
    let item: ImagesToPDFModel.Item
    /// Page number in the combined PDF; nil when every image gets its own PDF.
    let page: Int?

    var body: some View {
        HStack(spacing: 12) {
            if let page {
                Text(verbatim: "\(page)")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 26, alignment: .trailing)
            }
            Thumbnail(image: item.thumbnail)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(verbatim: [item.dimensions, formatBytes(item.bytes)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if let failure = item.failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if let output = item.outputURL {
                Label(output.lastPathComponent, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 4)
    }
}
