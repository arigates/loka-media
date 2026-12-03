import MediaCore
import SwiftUI

struct UnlockPDFView: View {
    @ObservedObject var model: UnlockPDFModel
    @EnvironmentObject private var app: AppState
    @Local private var showInspector = true
    /// The PDF currently being asked about, and what has been typed for it.
    @Local private var asking: UUID?
    @Local private var password = ""

    var body: some View {
        Group {
            if model.items.isEmpty {
                EmptyDropView(symbol: Tool.pdfUnlock.symbol, title: "Drop PDFs to Unlock",
                              message: "Enter the password once and save a copy that opens without it. You need the password: this removes protection, it does not break it. Originals are never modified.",
                              buttonTitle: "Choose PDFs…") { model.add(Files.open(.pdf)) }
            } else {
                List(selection: $model.selection) {
                    ForEach(model.items) { item in
                        UnlockPDFRow(item: item) { ask(for: item.id) }
                            .tag(item.id)
                            .contextMenu {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([item.outputURL ?? item.url])
                                }
                                if item.status == .needsPassword { Button("Enter Password…") { ask(for: item.id) } }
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
        .dropDestination(for: URL.self) { urls, _ in app.drop(urls, on: .pdfUnlock) }
        .navigationTitle("Unlock PDF")
        .navigationSubtitle(model.summary)
        .alert("Password Required", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })) {
            SecureField("Password", text: $password)
            Button("Unlock") {
                if let id = asking { model.tryPassword(password, for: id) }
                password = ""
                asking = nil
            }
            Button("Cancel", role: .cancel) {
                password = ""
                asking = nil
            }
        } message: {
            Text(prompt)
        }
        .toolbar {
            ToolbarItemGroup {
                Button { model.add(Files.open(.pdf)) } label: { Label("Add PDFs", systemImage: "plus") }
                    .help("Add PDFs")
                Button { app.paste(into: .pdfUnlock) } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .help("Paste PDF files copied in Finder (⌘V)")
                Button { model.clear() } label: { Label("Clear", systemImage: "trash") }
                    .help("Remove all PDFs from the list")
                    .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.start() } label: {
                    Label(model.isRunning ? "Saving…" : "Save Unlocked Copies", systemImage: "lock.open.fill")
                        .labelStyle(.titleAndIcon)
                }
                .primaryActionStyle()
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.readyCount == 0 || model.isRunning)
            }
            ToolbarItem {
                Button { showInspector.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                    .help("Show or hide settings")
            }
        }
        .inspector(isPresented: $showInspector) {
            Form {
                Section("How It Works") {
                    Label("Click Unlock… on each PDF and enter its password.", systemImage: "1.circle")
                    Label("Click Save Unlocked Copies.", systemImage: "2.circle")
                    Text("The pages are copied as they are, so quality, text and links are unchanged. Bookmarks are not carried over. Passwords are used only to open the files and are never saved.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                OutputSection(destination: $model.destination, suffix: $model.suffix)
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 270, ideal: 300, max: 380)
        }
    }

    private var prompt: String {
        let item = model.items.first { $0.id == asking }
        let name = item?.url.lastPathComponent ?? "this PDF"
        return item?.protection == .restricted
            ? "“\(name)” opens without a password but is restricted. Enter its permissions (owner) password to remove the restrictions. It is not saved."
            : "Enter the password for “\(name)”. It is used only to open the file and is not saved."
    }

    private func ask(for id: UUID) {
        password = ""
        asking = id
    }
}

struct UnlockPDFRow: View {
    let item: UnlockPDFModel.Item
    let unlock: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if item.thumbnail == nil {
                Image(systemName: item.status == .needsPassword ? "lock.fill" : "doc")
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
                    .foregroundStyle(item.wrongPassword && item.status == .needsPassword ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 12)
            switch item.status {
            case .checking, .processing:
                ProgressView().controlSize(.small)
            case .needsPassword:
                Button("Unlock…", action: unlock)
            case .ready:
                Label("Ready", systemImage: "lock.open")
                    .foregroundStyle(.tint)
            case .notProtected:
                Text("Not protected").foregroundStyle(.secondary)
            case .done:
                Label(item.outputURL?.lastPathComponent ?? "Saved", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .lineLimit(1)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }

    private var detail: String {
        switch item.status {
        case .needsPassword:
            if item.wrongPassword { return "Wrong password, try again" }
            return item.protection == .restricted ? "Restricted: permissions password required" : "Password required to open"
        case .ready: return "Password accepted"
        case .notProtected: return "Nothing to unlock"
        case .done: return "Unprotected copy saved"
        default: return " "
        }
    }
}
