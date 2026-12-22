import AppKit
import MediaCore
import SwiftUI
import UniformTypeIdentifiers

func formatBytes(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

func formatDuration(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
}

enum Destination: Equatable {
    case sameFolder
    case folder(URL)
}

enum Files {
    @MainActor
    static func open(_ type: UTType, multiple: Bool = true) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [type]
        panel.allowsMultipleSelection = multiple
        panel.canChooseDirectories = multiple
        return panel.runModal() == .OK ? panel.urls : []
    }

    @MainActor
    static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Holds images that have no file of their own yet (pasted from the clipboard, or
    /// edited and passed on to another tool).
    static var scratchFolder: URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LokaMedia", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func size(of url: URL) -> Int {
        (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    static func conforms(_ url: URL, to type: UTType) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: type) ?? false
    }

    /// Flattens dropped folders into the files of the given type they contain.
    static func expand(_ urls: [URL], conformingTo type: UTType) -> [URL] {
        var result: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                                                                options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let file = enumerator?.nextObject() as? URL {
                    if conforms(file, to: type) { result.append(file) }
                }
            } else if conforms(url, to: type) {
                result.append(url)
            }
        }
        return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Where "Next to Original" puts results for a file.
    static func outputFolder(for source: URL) -> URL {
        // Pasted and passed-on images live in a scratch folder: save their results to Downloads instead.
        let parent = source.deletingLastPathComponent()
        let isScratch = parent.standardizedFileURL.path == scratchFolder.standardizedFileURL.path
        return isScratch ? (FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? parent) : parent
    }

    /// A folder path that does not exist yet: "Report", then "Report 2", "Report 3", …
    static func uniqueFolder(named name: String, in parent: URL) -> URL {
        var candidate = parent.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(name) \(n)", isDirectory: true)
            n += 1
        }
        return candidate
    }

    /// Picks a name that never overwrites a file we did not write ourselves.
    /// `previous` is this item's earlier output, which is safe to replace.
    static func outputURL(for source: URL, destination: Destination, suffix: String, ext: String, previous: URL?) -> URL {
        let folder: URL
        switch destination {
        case .sameFolder: folder = outputFolder(for: source)
        case .folder(let url): folder = url
        }
        let base = source.deletingPathExtension().lastPathComponent + suffix
        var candidate = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path), candidate.path != previous?.path {
            candidate = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return candidate
    }
}

extension Color {
    init(_ c: RGBAColor) {
        self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a)
    }

    var rgba: RGBAColor {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return .white }
        return RGBAColor(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent), a: Double(c.alphaComponent))
    }
}

/// Drop-in replacement for `@State`.
///
/// On the macOS 27 SDK `@State` is a compiler macro whose plugin only ships with
/// the full Xcode app. This wrapper stores a plain `State` value instead, so the
/// project also builds with just the Command Line Tools. Behaviour is identical.
@propertyWrapper
struct Local<Value>: DynamicProperty {
    private var state: State<Value>

    init(wrappedValue: Value) {
        state = State(initialValue: wrappedValue)
    }

    var wrappedValue: Value {
        get { state.wrappedValue }
        nonmutating set { state.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> { state.projectedValue }
}

// MARK: - Liquid Glass

extension View {
    /// Floating panel for controls that sit on top of content: Liquid Glass on
    /// macOS 26 and later, a regular material on older systems.
    @ViewBuilder
    func glassPanel<S: Shape>(in shape: S) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.separator))
                .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
        }
    }

    /// The main action of a screen: tinted glass on macOS 26 and later.
    @ViewBuilder
    func primaryActionStyle() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }
}

// MARK: - Shared views

/// Empty state that doubles as the drop target hint.
struct EmptyDropView<Extra: View>: View {
    let symbol: String
    let title: String
    let message: String
    let buttonTitle: String
    let action: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 54, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
            Text(title).font(.title2.weight(.semibold))
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            HStack(spacing: 10) {
                Button(buttonTitle, action: action)
                    .primaryActionStyle()
                extra
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
                .foregroundStyle(.quaternary)
                .padding(24)
        }
    }
}

extension EmptyDropView where Extra == EmptyView {
    init(symbol: String, title: String, message: String, buttonTitle: String, action: @escaping () -> Void) {
        self.init(symbol: symbol, title: title, message: message, buttonTitle: buttonTitle, action: action) { EmptyView() }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// Multiplier from the stored value to the number shown (100 for 0...1 fractions shown as percent).
    var scale: Double = 1
    var unit = "%"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title)
                Spacer()
                // Type an exact value; it is clamped to the slider's range on commit.
                TextField(title, value: Binding(
                    get: { (value * scale).rounded() },
                    set: { value = min(range.upperBound, max(range.lowerBound, $0 / scale)) }
                ), format: .number.precision(.fractionLength(0)).grouping(.never))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 56)
                Text(unit).foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range).labelsHidden()
        }
    }
}

struct SavingsBadge: View {
    let original: Int
    let output: Int

    var body: some View {
        let percent = original > 0 ? Int((1 - Double(output) / Double(original)) * 100) : 0
        Text(percent > 0 ? "−\(percent)%" : percent == 0 ? "0%" : "+\(-percent)%")
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(percent > 0 ? Color.green : Color.secondary)
            .background((percent > 0 ? Color.green : Color.secondary).opacity(0.15), in: Capsule())
    }
}

/// "Save To" form section shared by every batch tool.
struct OutputSection: View {
    @Binding var destination: Destination
    @Binding var suffix: String
    /// Off for tools that name their result themselves.
    var showsSuffix = true

    var body: some View {
        Section("Save To") {
            Picker("Location", selection: Binding(
                get: { destination == .sameFolder ? 0 : 1 },
                set: { choice in
                    if choice == 0 {
                        destination = .sameFolder
                    } else if let folder = Files.chooseFolder() {
                        destination = .folder(folder)
                    }
                }
            )) {
                Text("Next to Original").tag(0)
                Text(folderTitle).tag(1)
            }
            if case .folder = destination {
                Button("Choose Different Folder…") {
                    if let folder = Files.chooseFolder() { destination = .folder(folder) }
                }
            }
            if showsSuffix { TextField("Name Suffix", text: $suffix) }
        }
    }

    private var folderTitle: String {
        if case .folder(let url) = destination { return url.lastPathComponent }
        return "Choose Folder…"
    }
}

struct Thumbnail: View {
    let image: NSImage?
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous).strokeBorder(.separator))
    }
}

/// Grey and white squares shown behind images with transparency.
struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 10
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            var squares = Path()
            for row in 0..<Int((size.height / cell).rounded(.up)) {
                for column in 0..<Int((size.width / cell).rounded(.up)) where (row + column) % 2 == 1 {
                    squares.addRect(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
                }
            }
            context.fill(squares, with: .color(Color(white: 0.86)))
        }
    }
}

/// Floating strip of thumbnails for tools that preview one image at a time.
struct ImageFilmstrip: View {
    @ObservedObject var model: BatchImageModel
    let tool: Tool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(model.items) { item in
                    let selected = item.id == model.selectedItem?.id
                    Button { model.selection = item.id } label: {
                        Thumbnail(image: item.thumbnail, size: 56)
                            .overlay(alignment: .bottomTrailing) { badge(item.status) }
                            .padding(3)
                            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                    }
                    .buttonStyle(.plain)
                    .help(item.url.lastPathComponent)
                    .contextMenu {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([item.outputURL ?? item.url])
                        }
                        SendToMenu(from: tool, urls: [item.outputURL ?? item.url])
                        Button("Remove") { model.remove(item.id) }.disabled(model.isRunning)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .glassPanel(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private func badge(_ status: BatchImageModel.Item.Status) -> some View {
        switch status {
        case .pending:
            EmptyView()
        case .processing:
            ProgressView().controlSize(.mini).padding(3).background(.regularMaterial, in: Circle()).padding(2)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .green)
                .padding(2)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .red)
                .padding(2)
        }
    }
}
