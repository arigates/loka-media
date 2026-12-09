import AppKit
import MediaCore
import SwiftUI
import UniformTypeIdentifiers

enum JSONMode: String, CaseIterable, Identifiable {
    case beautify, minify, encode, decode, csv, xlsx

    var id: String { rawValue }

    var title: String {
        switch self {
        case .beautify: return "Beautify"
        case .minify: return "Minify"
        case .encode: return "Encode"
        case .decode: return "Decode"
        case .csv: return "CSV"
        case .xlsx: return "Excel"
        }
    }

    /// CSV and Excel show a table; the others show text.
    var isTable: Bool { self == .csv || self == .xlsx }
    /// Encode accepts any text, so the input is not checked as JSON.
    var expectsJSON: Bool { self != .encode && self != .decode }
}

enum JSONIndent: String, CaseIterable, Identifiable {
    case two, four, tab
    var id: String { rawValue }
    var title: String { self == .two ? "2 Spaces" : self == .four ? "4 Spaces" : "Tab" }
    var text: String { self == .two ? "  " : self == .four ? "    " : "\t" }
}

enum CSVDelimiter: String, CaseIterable, Identifiable {
    case comma, semicolon, tab
    var id: String { rawValue }
    var title: String { self == .comma ? "Comma" : self == .semicolon ? "Semicolon" : "Tab" }
    var character: Character { self == .comma ? "," : self == .semicolon ? ";" : "\t" }
}

@MainActor
final class JSONModel: ObservableObject {
    @Published var input = "" { didSet { if input != oldValue { refresh() } } }
    @Published var mode = JSONMode.beautify { didSet { refresh() } }
    @Published var indent = JSONIndent.two { didSet { refresh() } }
    @Published var sortKeys = false { didSet { refresh() } }
    @Published var escapeNonASCII = false { didSet { refresh() } }
    @Published var flatten = true { didSet { refresh() } }
    @Published var delimiter = CSVDelimiter.comma
    @Published var excelFriendly = true
    @Published var sheetName = "Sheet1"

    @Published private(set) var output = ""
    @Published private(set) var table: JSONTable?
    @Published private(set) var problem: String?
    @Published private(set) var isWorking = false
    /// A file too big to edit comfortably is kept here instead of in the editor.
    @Published private(set) var largeFile: (name: String, text: String)?
    @Published var message: String?
    private(set) var sourceURL: URL?
    private var work: Task<Void, Never>?

    static let editorLimit = 1_500_000
    static let sample = #"{"orders":[{"id":1001,"customer":{"name":"Ana Li","city":"São Paulo"},"total":19.90,"paid":true,"tags":["new","vip"]},{"id":1002,"customer":{"name":"Budi Santoso","city":"Denpasar"},"total":5,"paid":false,"tags":[]}],"count":2}"#

    private var source: String { largeFile?.text ?? input }
    var hasInput: Bool { !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasResult: Bool { problem == nil && (mode.isTable ? table != nil : !output.isEmpty) }

    func open(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else {
            message = "Could not read \(url.lastPathComponent)"
            return
        }
        let text = String(decoding: data, as: UTF8.self)
        sourceURL = url
        if data.count > Self.editorLimit {
            largeFile = (url.lastPathComponent, text)
            input = ""
            refresh()
        } else {
            largeFile = nil
            input = text
        }
    }

    func paste() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        largeFile = nil
        sourceURL = nil
        input = text
    }

    func clear() {
        largeFile = nil
        sourceURL = nil
        input = ""
        refresh()
    }

    /// Feeds the result back in, to chain steps such as Decode then Beautify.
    func useResultAsInput() {
        guard !mode.isTable, !output.isEmpty else { return }
        largeFile = nil
        input = output
    }

    private struct Request: Sendable {
        var text: String
        var mode: JSONMode
        var indent: String
        var sortKeys: Bool
        var escapeNonASCII: Bool
        var flatten: Bool
    }

    private struct Outcome: Sendable {
        var output = ""
        var table: JSONTable?
        var problem: String?
    }

    /// Recomputes the result shortly after the last change, off the main thread.
    func refresh() {
        work?.cancel()
        let request = Request(text: source, mode: mode, indent: indent.text, sortKeys: sortKeys, escapeNonASCII: escapeNonASCII, flatten: flatten)
        guard !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            output = ""
            table = nil
            problem = nil
            isWorking = false
            return
        }
        isWorking = true
        work = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            let outcome = await Task.detached(priority: .userInitiated) { Self.compute(request) }.value
            guard !Task.isCancelled else { return }
            output = outcome.output
            table = outcome.table
            problem = outcome.problem
            isWorking = false
        }
    }

    private nonisolated static func compute(_ request: Request) -> Outcome {
        do {
            switch request.mode {
            case .encode:
                return Outcome(output: JSONTools.encodeString(request.text, escapeNonASCII: request.escapeNonASCII))
            case .decode:
                return Outcome(output: try JSONTools.decodeString(request.text))
            case .beautify, .minify:
                let value = try JSONTools.parse(request.text)
                return Outcome(output: JSONTools.format(value, indent: request.mode == .beautify ? request.indent : nil,
                                                        sortKeys: request.sortKeys, escapeNonASCII: request.escapeNonASCII))
            case .csv, .xlsx:
                return Outcome(table: JSONTools.table(from: try JSONTools.parse(request.text), flatten: request.flatten))
            }
        } catch {
            return Outcome(problem: error.localizedDescription)
        }
    }

    // MARK: Results out

    func copyResult() {
        let text: String
        if mode.isTable {
            guard let table else { return }
            text = JSONTools.csvText(table, delimiter: mode == .xlsx ? "\t" : delimiter.character)
        } else {
            text = output
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The bytes to save and the file extension for the current mode.
    func export() throws -> (data: Data, ext: String) {
        switch mode {
        case .csv:
            guard let table else { throw MediaError.failed("There is no table to save") }
            return (JSONTools.csv(table, delimiter: delimiter.character, bom: excelFriendly), delimiter == .tab ? "tsv" : "csv")
        case .xlsx:
            guard let table else { throw MediaError.failed("There is no table to save") }
            return (try JSONTools.xlsx(table, sheetName: sheetName), "xlsx")
        case .beautify, .minify:
            return (Data(output.utf8), "json")
        case .encode, .decode:
            return (Data(output.utf8), "txt")
        }
    }

    func save() {
        do {
            let (data, ext) = try export()
            let panel = NSSavePanel()
            if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
            let base = sourceURL?.deletingPathExtension().lastPathComponent ?? "data"
            panel.nameFieldStringValue = (mode == .beautify || mode == .minify ? base + "-" + mode.rawValue : base) + "." + ext
            panel.directoryURL = sourceURL?.deletingLastPathComponent()
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
        } catch {
            message = error.localizedDescription
        }
    }
}
