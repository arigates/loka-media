import MediaCore
import SwiftUI

struct PDFImagesView: View {
    @ObservedObject var model: PDFImagesModel
    @EnvironmentObject private var app: AppState
    @Local private var showInspector = true
    /// The locked PDF currently being asked about, and what has been typed for it.
    @Local private var unlocking: UUID?
    @Local private var password = ""

    var body: some View {
        Group {
            if model.items.isEmpty {
                EmptyDropView(symbol: Tool.pdfImages.symbol, title: "Drop PDFs to Turn Into Images",
                              message: "Every page becomes a picture: PNG, JPEG, WebP or HEIC, at the resolution you choose. Password-protected PDFs are supported.",
                              buttonTitle: "Choose PDFs…") { model.add(Files.open(.pdf)) }
            } else {
                List(selection: $model.selection) {
                    ForEach(model.items) { item in
                        PDFImagesRow(item: item) { ask(for: item.id) }
                            .tag(item.id)
                            .contextMenu {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting(item.outputURLs.isEmpty ? [item.url] : Array(item.outputURLs.prefix(50)))
                                }
                                if item.status == .locked { Button("Enter Password…") { ask(for: item.id) } }
                                if !item.outputURLs.isEmpty { SendToMenu(from: .pdfImages, urls: item.outputURLs) }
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
        .dropDestination(for: URL.self) { urls, _ in app.drop(urls, on: .pdfImages) }
        .navigationTitle("PDF to Image")
        .navigationSubtitle(model.summary)
        .alert("Password Required", isPresented: Binding(get: { unlocking != nil }, set: { if !$0 { unlocking = nil } })) {
            SecureField("Password", text: $password)
            Button("Unlock") {
                if let id = unlocking { model.unlock(id, password: password) }
                password = ""
                unlocking = nil
            }
            Button("Cancel", role: .cancel) {
                password = ""
                unlocking = nil
            }
        } message: {
            Text("Enter the password for “\(model.items.first { $0.id == unlocking }?.url.lastPathComponent ?? "this PDF")”. It is used only to open the file and is not saved.")
        }
        .toolbar {
            ToolbarItemGroup {
                Button { model.add(Files.open(.pdf)) } label: { Label("Add PDFs", systemImage: "plus") }
                    .help("Add PDFs")
                Button { app.paste(into: .pdfImages) } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .help("Paste PDF files copied in Finder (⌘V)")
                Button { model.clear() } label: { Label("Clear", systemImage: "trash") }
                    .help("Remove all PDFs from the list")
                    .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem(placement: .primaryAction) {
                if model.isRunning {
                    Button(role: .cancel) { model.cancel() } label: {
                        Label("Stop", systemImage: "stop.fill").labelStyle(.titleAndIcon)
                    }
                } else {
                    Button { model.start() } label: {
                        Label("Export Images", systemImage: "square.and.arrow.up").labelStyle(.titleAndIcon)
                    }
                    .primaryActionStyle()
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.items.isEmpty)
                }
            }
            ToolbarItem {
                SendToMenu(from: .pdfImages, urls: model.resultURLs).disabled(model.resultURLs.isEmpty)
            }
            ToolbarItem {
                Button { showInspector.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                    .help("Show or hide settings")
            }
        }
        .inspector(isPresented: $showInspector) {
            Form {
                Section("Images") {
                    Picker("Format", selection: $model.settings.format) {
                        ForEach(PDFImages.formats) { Text($0.title).tag($0) }
                    }
                    if model.settings.format != .png {
                        SliderRow(title: "Quality", value: $model.settings.quality, range: 0.1...1, scale: 100)
                    }
                    Picker("Resolution", selection: Binding(
                        get: { [72.0, 150.0, 300.0].contains(model.settings.dpi) ? model.settings.dpi : -1 },
                        set: { model.settings.dpi = $0 < 0 ? 200 : $0 }
                    )) {
                        Text("Screen (72 dpi)").tag(72.0)
                        Text("Standard (150 dpi)").tag(150.0)
                        Text("Print (300 dpi)").tag(300.0)
                        Text("Custom").tag(-1.0)
                    }
                    if ![72.0, 150.0, 300.0].contains(model.settings.dpi) {
                        SliderRow(title: "Custom Resolution", value: $model.settings.dpi, range: 36...600, unit: "dpi")
                    }
                }
                Section("Pages") {
                    TextField("Pages", text: $model.settings.pages, prompt: Text("All"))
                    Text("Leave empty for every page, or type numbers and ranges such as 1-3, 5.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Put Pages in a Folder", isOn: $model.groupInFolder)
                }
                if model.hasLockedItems {
                    Section("Locked PDFs") {
                        Text("Click a locked PDF's Unlock button to enter its password. The password is tried on the other locked PDFs too, and is never saved.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                OutputSection(destination: $model.destination, suffix: $model.suffix)
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 270, ideal: 300, max: 380)
        }
    }

    private func ask(for id: UUID) {
        password = ""
        unlocking = id
    }
}

struct PDFImagesRow: View {
    let item: PDFImagesModel.Item
    let unlock: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if item.status == .locked {
                Image(systemName: "lock.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                Thumbnail(image: item.thumbnail)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(item.wrongPassword ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 12)
            switch item.status {
            case .pending:
                EmptyView()
            case .locked:
                Button("Unlock…", action: unlock)
            case .processing(let progress):
                ProgressView(value: progress).frame(width: 140)
                Text("\(Int(progress * 100))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
            case .done(let count):
                Label("\(count) image\(count == 1 ? "" : "s")", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }

    private var detail: String {
        if item.status == .locked { return item.wrongPassword ? "Wrong password, try again" : "Password required" }
        guard let pages = item.pages else { return " " }
        return "\(pages) page\(pages == 1 ? "" : "s")" + (item.password == nil ? "" : " · unlocked")
    }
}
