import AppKit
import MediaCore
import SwiftUI

struct JSONView: View {
    @ObservedObject var model: JSONModel
    @EnvironmentObject private var app: AppState
    @Local private var showInspector = true

    var body: some View {
        HSplitView {
            pane(title: model.mode.expectsJSON ? "JSON" : model.mode == .encode ? "Text" : "Encoded String", status: inputStatus) {
                if let file = model.largeFile {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.text").font(.largeTitle).foregroundStyle(.secondary)
                        Text(file.name).font(.headline)
                        Text("\(formatBytes(file.text.utf8.count)) is too large to show here, but it is loaded and ready to convert.")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    CodeEditor(text: $model.input)
                        .overlay {
                            if model.input.isEmpty {
                                VStack(spacing: 12) {
                                    Text("Paste or type here, drop a file, or open one.")
                                        .foregroundStyle(.secondary)
                                    Button("Load a Sample") { model.input = JSONModel.sample }
                                }
                            }
                        }
                }
            }
            .frame(minWidth: 260)

            pane(title: resultTitle, status: resultStatus) {
                if let problem = model.problem {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                        Text(problem).multilineTextAlignment(.center).textSelection(.enabled)
                    }
                    .padding(30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.mode.isTable {
                    if let table = model.table {
                        TablePreview(table: table)
                    } else {
                        Color.clear
                    }
                } else {
                    CodeEditor(text: .constant(model.output), isEditable: false)
                }
            }
            .frame(minWidth: 260)
        }
        .dropDestination(for: URL.self) { urls, _ in app.drop(urls, on: .json) }
        .navigationTitle("JSON Tools")
        .navigationSubtitle(model.sourceURL?.lastPathComponent ?? model.largeFile?.name ?? "")
        .alert("JSON Tools", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Mode", selection: $model.mode) {
                    ForEach(JSONMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            ToolbarItemGroup {
                Button {
                    if let url = Files.open(.json, multiple: false).first { model.open(url) }
                } label: { Label("Open", systemImage: "folder") }
                    .help("Open a JSON file")
                Button { model.paste() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .help("Replace the input with the clipboard")
                Button { model.clear() } label: { Label("Clear", systemImage: "trash") }
                    .help("Clear the input")
                    .disabled(!model.hasInput)
            }
            ToolbarItemGroup {
                Button { model.useResultAsInput() } label: { Label("Use as Input", systemImage: "arrow.left.arrow.right") }
                    .help("Move the result into the input, to continue with another mode")
                    .disabled(model.mode.isTable || !model.hasResult)
                Button { model.copyResult() } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .help(model.mode.isTable ? "Copy the table" : "Copy the result")
                    .disabled(!model.hasResult)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.save() } label: {
                    Label(model.mode == .csv ? "Save CSV" : model.mode == .xlsx ? "Save Excel" : "Save", systemImage: "square.and.arrow.down")
                        .labelStyle(.titleAndIcon)
                }
                .primaryActionStyle()
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!model.hasResult)
            }
            ToolbarItem {
                Button { showInspector.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                    .help("Show or hide settings")
            }
        }
        .inspector(isPresented: $showInspector) {
            Form { options }
                .formStyle(.grouped)
                .inspectorColumnWidth(min: 250, ideal: 280, max: 360)
        }
    }

    // MARK: Pieces

    private func pane<Content: View>(title: String, status: Text?, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if let status { status.font(.caption).lineLimit(1) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            Divider()
            content()
        }
    }

    private var inputStatus: Text? {
        guard model.hasInput, model.mode.expectsJSON, !model.isWorking else { return nil }
        return model.problem == nil
            ? Text("\(Image(systemName: "checkmark.circle.fill")) Valid JSON").foregroundColor(.green)
            : Text("\(Image(systemName: "xmark.circle.fill")) Not valid JSON").foregroundColor(.red)
    }

    private var resultTitle: String {
        switch model.mode {
        case .beautify: return "Beautified"
        case .minify: return "Minified"
        case .encode: return "JSON String"
        case .decode: return "Decoded Text"
        case .csv: return "CSV Preview"
        case .xlsx: return "Excel Preview"
        }
    }

    private var resultStatus: Text? {
        guard model.problem == nil else { return nil }
        if model.mode.isTable, let table = model.table {
            let size = "\(table.rows.count) row\(table.rows.count == 1 ? "" : "s") × \(table.headers.count) column\(table.headers.count == 1 ? "" : "s")"
            let origin = table.source.map { " · from “\($0)”" } ?? (table.keyColumn.map { " · keys in “\($0)”" } ?? "")
            return Text(verbatim: size + origin).foregroundColor(.secondary)
        }
        guard !model.output.isEmpty else { return nil }
        return Text(verbatim: formatBytes(model.output.utf8.count)).foregroundColor(.secondary)
    }

    @ViewBuilder
    private var options: some View {
        switch model.mode {
        case .beautify, .minify:
            Section(model.mode.title) {
                if model.mode == .beautify {
                    Picker("Indent", selection: $model.indent) {
                        ForEach(JSONIndent.allCases) { Text($0.title).tag($0) }
                    }
                }
                Toggle("Sort Keys A to Z", isOn: $model.sortKeys)
                Toggle("Escape Non-ASCII", isOn: $model.escapeNonASCII)
                Text("Key order and numbers are kept exactly as written, so long IDs are never rounded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .encode:
            Section("Encode") {
                Toggle("Escape Non-ASCII", isOn: $model.escapeNonASCII)
                Text("Turns any text, including a whole JSON document, into one JSON string: wrapped in quotes, with quotes, backslashes and line breaks escaped. Useful for putting JSON inside JSON, a config value or code.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .decode:
            Section("Decode") {
                Text("Turns an escaped JSON string back into plain text. The surrounding quotes are optional. If the result is JSON, click Use as Input and switch to Beautify.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .csv, .xlsx:
            Section(model.mode == .csv ? "CSV" : "Excel") {
                if model.mode == .csv {
                    Picker("Separator", selection: $model.delimiter) {
                        ForEach(CSVDelimiter.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Excel-Friendly Text", isOn: $model.excelFriendly)
                } else {
                    TextField("Sheet Name", text: $model.sheetName)
                }
                Toggle("Flatten Nested Objects", isOn: $model.flatten)
            }
            Section("How Rows Are Found") {
                Text("A list at the top level becomes the rows. An object of records keyed by ID, such as {\"a1\": {...}, \"b2\": {...}}, becomes one row per key, with the key in an id column. If the JSON wraps its list in an object, such as {\"data\": [...]}, the longest list of objects is used. Nested objects become columns like customer.name.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if model.mode == .xlsx {
                    Text("Numbers longer than 15 digits are stored as text, because Excel would otherwise round them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The first rows and columns of a table. The saved file always contains everything.
struct TablePreview: View {
    let table: JSONTable
    private static let maxRows = 200, maxColumns = 40
    private static let cellWidth: CGFloat = 150

    var body: some View {
        let columns = min(table.headers.count, Self.maxColumns)
        let rows = Array(table.rows.prefix(Self.maxRows))
        VStack(spacing: 0) {
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(rows.indices, id: \.self) { index in
                            HStack(spacing: 0) {
                                ForEach(0..<columns, id: \.self) { column in
                                    cell(index < rows.count && column < rows[index].count ? rows[index][column].string : "", header: false)
                                }
                            }
                            .background(index % 2 == 1 ? Color.primary.opacity(0.035) : .clear)
                        }
                    } header: {
                        HStack(spacing: 0) {
                            ForEach(0..<columns, id: \.self) { cell(table.headers[$0], header: true) }
                        }
                        .background(.bar)
                    }
                }
            }
            if table.rows.count > rows.count || table.headers.count > columns {
                Divider()
                Text("Showing the first \(rows.count) rows and \(columns) columns. The saved file contains all of them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
        }
    }

    private func cell(_ text: String, header: Bool) -> some View {
        Text(verbatim: text.replacingOccurrences(of: "\n", with: " ⏎ "))
            .font(.system(size: 12, weight: header ? .semibold : .regular))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: Self.cellWidth - 16, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .overlay(alignment: .trailing) { Divider() }
    }
}

/// A plain monospaced text view. SwiftUI's own editor "corrects" straight quotes
/// into curly ones, which would silently break JSON, so this wraps AppKit's.
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    var isEditable = true

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        view.isRichText = false
        view.isEditable = isEditable
        view.isSelectable = true
        view.allowsUndo = true
        view.usesFindBar = true
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 6, height: 8)
        // Every "smart" substitution would corrupt data.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text { view.string = text }
        view.isEditable = isEditable
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor
        init(_ parent: CodeEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, parent.isEditable else { return }
            parent.text = view.string
        }
    }
}
