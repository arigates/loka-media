import MediaCore
import SwiftUI

struct RemoveBackgroundView: View {
    @ObservedObject var model: BatchImageModel
    @EnvironmentObject private var app: AppState
    @Local private var showInspector = true
    @Local private var preview: CGImage?
    @Local private var problem: String?

    private static let formats: [ImageFormat] = [.png, .webp, .heic, .jpeg]

    private struct PreviewKey: Hashable {
        var url: URL?
        var settings: BackgroundRemovalSettings
    }

    var body: some View {
        Group {
            if model.items.isEmpty {
                EmptyDropView(symbol: Tool.background.symbol, title: "Drop Images to Remove Their Background",
                              message: "The subject is found automatically on your Mac. Works best with a clear subject such as a person, pet, product or object.",
                              buttonTitle: "Choose Images…") { model.add(Files.open(.image)) } extra: {
                    Button("Paste from Clipboard") { app.paste(into: .background) }
                }
            } else {
                VStack(spacing: 0) {
                    ZStack {
                        if let preview {
                            Image(decorative: preview, scale: 1)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .background(Checkerboard())
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                                .padding(28)
                        } else if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    ImageFilmstrip(model: model, tool: .background)
                }
                .background(Color(nsColor: .underPageBackgroundColor))
            }
        }
        .task(id: PreviewKey(url: model.selectedItem?.url, settings: model.background)) {
            guard let url = model.selectedItem?.url else {
                preview = nil
                return
            }
            let settings = model.background
            let result = await Task.detached(priority: .userInitiated) {
                Result { try CutoutCache.shared.image(for: url, settings: settings) }
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let image):
                preview = image
                problem = nil
            case .failure(let error):
                preview = nil
                problem = error.localizedDescription
            }
        }
        .dropDestination(for: URL.self) { urls, _ in app.drop(urls, on: .background) }
        .navigationTitle("Remove Background")
        .navigationSubtitle(model.summary)
        .toolbar {
            ToolbarItemGroup {
                Button { model.add(Files.open(.image)) } label: { Label("Add Images", systemImage: "plus") }
                    .help("Add images")
                Button { app.paste(into: .background) } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .help("Paste a copied image (⌘V)")
                Button { model.clear() } label: { Label("Clear", systemImage: "trash") }
                    .help("Remove all images from the list")
                    .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.run(useWatermark: false, removeBackground: true) } label: {
                    Label(model.isRunning ? "Exporting…" : "Export All", systemImage: "square.and.arrow.up")
                        .labelStyle(.titleAndIcon)
                }
                .primaryActionStyle()
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem {
                SendToMenu(from: .background, urls: model.resultURLs).disabled(model.items.isEmpty)
            }
            ToolbarItem {
                Button { showInspector.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                    .help("Show or hide settings")
            }
        }
        .inspector(isPresented: $showInspector) {
            Form {
                Section("Background") {
                    Picker("Replace With", selection: Binding(
                        get: { model.background.fill == nil ? 0 : 1 },
                        set: { model.background.fill = $0 == 0 ? nil : .white }
                    )) {
                        Text("Transparent").tag(0)
                        Text("Solid Color").tag(1)
                    }
                    if model.background.fill != nil {
                        ColorPicker("Color", selection: Binding(
                            get: { Color(model.background.fill ?? .white) },
                            set: { model.background.fill = $0.rgba }
                        ), supportsOpacity: false)
                    }
                    Toggle("Trim to Subject", isOn: $model.background.trimToSubject)
                }
                Section("Format") {
                    Picker("Format", selection: $model.settings.format) {
                        ForEach(Self.formats) { Text($0.title).tag($0) }
                    }
                    if model.settings.format != .png {
                        SliderRow(title: "Quality", value: $model.settings.quality, range: 0.1...1, scale: 100)
                    }
                    if model.settings.format == .jpeg, model.background.fill == nil {
                        Text("JPEG has no transparency, so the background becomes white. Choose PNG, WebP or HEIC to keep it transparent.")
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
}

/// Subject detection takes a moment, so the preview keeps the last cut-out and
/// only redoes the cheap colour fill when the background colour changes.
final class CutoutCache: @unchecked Sendable {
    static let shared = CutoutCache()
    private let lock = NSLock()
    private var url: URL?
    private var trimmed = false
    private var cutout: CGImage?

    func image(for url: URL, settings: BackgroundRemovalSettings) throws -> CGImage {
        lock.lock()
        defer { lock.unlock() }
        if self.url != url || trimmed != settings.trimToSubject || cutout == nil {
            cutout = nil
            guard let base = PreviewCache.shared.image(for: url) else { throw MediaError.cannotRead(url.lastPathComponent) }
            cutout = try BackgroundRemover.cutout(base, trimToSubject: settings.trimToSubject)
            self.url = url
            trimmed = settings.trimToSubject
        }
        guard let cutout else { throw MediaError.failed("No clear subject found") }
        return settings.fill.map { BackgroundRemover.filled(cutout, with: $0) } ?? cutout
    }
}
