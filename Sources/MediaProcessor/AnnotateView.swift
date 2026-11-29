import MediaCore
import SwiftUI

struct AnnotateView: View {
    @ObservedObject var model: AnnotateModel
    @EnvironmentObject private var app: AppState
    @Local private var showInspector = true
    @FocusState private var canvasFocused: Bool
    @FocusState private var textFocused: Bool
    @Local private var keyMonitor: Any?

    private static let swatches: [RGBAColor] = [
        .red,
        RGBAColor(r: 1, g: 0.58, b: 0),
        RGBAColor(r: 1, g: 0.8, b: 0),
        RGBAColor(r: 0.2, g: 0.78, b: 0.35),
        RGBAColor(r: 0, g: 0.48, b: 1),
        RGBAColor(r: 0.69, g: 0.32, b: 0.87),
        .white,
        .black,
    ]

    /// Colours round-trip through NSColor, so compare with a small tolerance.
    private static func matches(_ a: RGBAColor, _ b: RGBAColor) -> Bool {
        abs(a.r - b.r) < 0.02 && abs(a.g - b.g) < 0.02 && abs(a.b - b.b) < 0.02
    }

    var body: some View {
        Group {
            if let image = model.image {
                canvas(image)
            } else {
                EmptyDropView(symbol: "pencil.and.outline", title: "Drop an Image to Edit",
                              message: "Crop and rotate, then add arrows, numbered steps, shapes and text to show directions or point things out.",
                              buttonTitle: "Choose Image…") {
                    if let url = Files.open(.image, multiple: false).first { model.load(url) }
                } extra: {
                    Button("Paste from Clipboard") { model.paste() }
                        .keyboardShortcut("v", modifiers: .command)
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in app.drop(urls, on: .annotate) }
        .navigationTitle("Edit Image")
        .navigationSubtitle(model.sourceURL?.lastPathComponent ?? "")
        .toolbar { toolbar }
        .inspector(isPresented: $showInspector) {
            inspector.inspectorColumnWidth(min: 250, ideal: 280, max: 360)
        }
        .onChange(of: model.textFocusRequest) { _, _ in textFocused = true }
        .alert("Edit Image", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
    }

    // MARK: Canvas

    private func canvas(_ image: CGImage) -> some View {
        GeometryReader { geometry in
            let imageWidth = CGFloat(image.width), imageHeight = CGFloat(image.height)
            let fit = max(0.001, min((geometry.size.width - 56) / imageWidth, (geometry.size.height - 56) / imageHeight, 3))
            let annotations = model.annotations
            let selected = model.selected
            let showHandles = model.tool == .select
            let crop = model.tool == .crop ? model.cropRect : nil

            ZStack {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .background(Checkerboard())
                Canvas { context, _ in
                    // Same renderer as export, so what you see is exactly what gets saved.
                    context.withCGContext { cg in
                        cg.scaleBy(x: fit, y: fit)
                        for annotation in annotations { AnnotationRenderer.draw(annotation, in: cg) }
                    }
                    if let crop {
                        // Dim everything outside the crop area and show a rule-of-thirds grid inside it.
                        let frame = CGRect(x: crop.minX * fit, y: crop.minY * fit, width: crop.width * fit, height: crop.height * fit)
                        var shade = Path(CGRect(x: 0, y: 0, width: imageWidth * fit, height: imageHeight * fit))
                        shade.addRect(frame)
                        context.fill(shade, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
                        var grid = Path()
                        for step in 1...2 {
                            let t = CGFloat(step) / 3
                            grid.move(to: CGPoint(x: frame.minX + frame.width * t, y: frame.minY))
                            grid.addLine(to: CGPoint(x: frame.minX + frame.width * t, y: frame.maxY))
                            grid.move(to: CGPoint(x: frame.minX, y: frame.minY + frame.height * t))
                            grid.addLine(to: CGPoint(x: frame.maxX, y: frame.minY + frame.height * t))
                        }
                        context.stroke(grid, with: .color(.white.opacity(0.4)), lineWidth: 1)
                        context.stroke(Path(frame), with: .color(.white), lineWidth: 1.5)
                        for corner in [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY),
                                       CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: frame.maxX, y: frame.maxY)] {
                            let handle = CGRect(x: corner.x - 5, y: corner.y - 5, width: 10, height: 10)
                            context.fill(Path(roundedRect: handle, cornerRadius: 2), with: .color(.white))
                            context.stroke(Path(roundedRect: handle, cornerRadius: 2), with: .color(.black.opacity(0.4)), lineWidth: 1)
                        }
                        return
                    }
                    guard let selected else { return }
                    if selected.isTwoPoint {
                        guard showHandles else { return }
                        for point in [selected.start, selected.end] {
                            let handle = CGRect(x: point.x * fit - 5.5, y: point.y * fit - 5.5, width: 11, height: 11)
                            context.fill(Path(ellipseIn: handle), with: .color(.white))
                            context.stroke(Path(ellipseIn: handle), with: .color(.accentColor), lineWidth: 2)
                        }
                    } else {
                        let bounds = AnnotationRenderer.bounds(of: selected)
                        let frame = CGRect(x: bounds.minX * fit, y: bounds.minY * fit,
                                           width: bounds.width * fit, height: bounds.height * fit).insetBy(dx: -4, dy: -4)
                        context.stroke(Path(roundedRect: frame, cornerRadius: 4), with: .color(.accentColor),
                                       style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                    }
                }
            }
            .frame(width: imageWidth * fit, height: imageHeight * fit)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .shadow(color: .black.opacity(0.28), radius: 16, y: 6)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        canvasFocused = true
                        model.dragChanged(to: CGPoint(x: value.location.x / fit, y: value.location.y / fit),
                                          start: CGPoint(x: value.startLocation.x / fit, y: value.startLocation.y / fit),
                                          tolerance: 9 / fit)
                    }
                    .onEnded { _ in model.dragEnded(tolerance: 9 / fit) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .overlay(alignment: .bottom) { cropBar }
        .focusable()
        .focused($canvasFocused)
        .focusEffectDisabled()
        .onAppear(perform: installKeyMonitor)
        .onDisappear(perform: removeKeyMonitor)
    }

    /// Floating crop controls over the canvas (Liquid Glass on macOS 26 and later).
    @ViewBuilder
    private var cropBar: some View {
        if model.tool == .crop {
            HStack(spacing: 10) {
                if let rect = model.cropRect {
                    Text(verbatim: "\(Int(rect.width)) × \(Int(rect.height))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.leading, 8)
                    Button("Cancel") { model.cancelCrop() }
                    Button("Apply Crop") { model.applyCrop() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Label("Drag on the image to choose the area to keep", systemImage: "crop")
                        .padding(.horizontal, 8)
                }
            }
            .controlSize(.large)
            .padding(8)
            .glassPanel(in: Capsule())
            .padding(.bottom, 18)
        }
    }

    /// Delete / Backspace removes the selected annotation and Escape deselects.
    /// A window-level monitor is used because the canvas does not reliably hold keyboard focus.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        let model = model
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Leave keys alone while a text field is being edited.
            if NSApp.keyWindow?.firstResponder is NSTextView { return event }
            if model.cropRect != nil {
                switch event.keyCode {
                case 36, 76: // Return, Enter
                    model.applyCrop()
                    return nil
                case 53: // Escape
                    model.cancelCrop()
                    return nil
                default:
                    return event
                }
            }
            guard model.selection != nil else { return event }
            switch event.keyCode {
            case 51, 117: // Backspace, Forward Delete
                model.deleteSelected()
                return nil
            case 53: // Escape
                model.selection = nil
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Tool", selection: $model.tool) {
                ForEach(AnnotateTool.allCases) { tool in
                    Image(systemName: tool.symbol)
                        .help(tool.title)
                        .accessibilityLabel(tool.title)
                        .tag(tool)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.image == nil)
        }
        ToolbarItemGroup {
            Button { model.rotate(clockwise: false) } label: { Label("Rotate Left", systemImage: "rotate.left") }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(model.image == nil)
                .help("Rotate 90° left")
            Button { model.rotate(clockwise: true) } label: { Label("Rotate Right", systemImage: "rotate.right") }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.image == nil)
                .help("Rotate 90° right")
        }
        ToolbarItemGroup {
            Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndo)
                .help("Undo")
            Button { model.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo)
                .help("Redo")
            Button { model.copyToClipboard() } label: { Label("Copy", systemImage: "doc.on.doc") }
                .disabled(model.image == nil)
                .help("Copy the annotated image")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { model.save() } label: {
                Label("Save", systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon)
            }
            .primaryActionStyle()
            .keyboardShortcut("s", modifiers: .command)
            .disabled(model.image == nil)
        }
        ToolbarItem {
            // The edited picture is written to a temporary file first, so the next tool gets the result.
            Menu {
                ForEach([Tool.images, .convert, .background, .watermark]) { tool in
                    Button {
                        if let url = model.exportTemporary() { app.send([url], to: tool) }
                    } label: { Label(tool.title, systemImage: tool.symbol) }
                }
            } label: {
                Label("Send To", systemImage: "arrowshape.turn.up.right")
            }
            .disabled(model.image == nil)
            .help("Continue with the edited image in another tool")
        }
        ToolbarItem {
            Button { showInspector.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                .help("Show or hide settings")
        }
    }

    // MARK: Inspector

    private var inspector: some View {
        Form {
            Section("Style") {
                HStack(spacing: 7) {
                    ForEach(Self.swatches, id: \.self) { swatch in
                        Button { model.color = Color(swatch) } label: {
                            Circle()
                                .fill(Color(swatch))
                                .frame(width: 20, height: 20)
                                .overlay(Circle().strokeBorder(.separator))
                                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2).padding(-3)
                                    .opacity(Self.matches(model.color.rgba, swatch) ? 1 : 0))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                    ColorPicker("Custom Color", selection: $model.color, supportsOpacity: false).labelsHidden()
                }
                .padding(.vertical, 3)
                SliderRow(title: "Line Width", value: $model.lineWidth, range: 1...max(24, model.longEdge / 50),
                          unit: "px")
                SliderRow(title: "Text Size", value: $model.fontSize, range: 8...max(96, model.longEdge / 6),
                          unit: "px")
                Toggle("Text Background", isOn: $model.textBackground)
            }

            if model.tool == .crop, model.image != nil {
                Section("Crop") {
                    Picker("Aspect Ratio", selection: $model.cropAspect) {
                        ForEach(CropAspect.allCases) { Text($0.title).tag($0) }
                    }
                    if let rect = model.cropRect {
                        LabeledContent("Selection", value: "\(Int(rect.width)) × \(Int(rect.height)) px")
                        HStack {
                            Button("Apply Crop") { model.applyCrop() }.buttonStyle(.borderedProminent)
                            Button("Cancel") { model.cancelCrop() }
                        }
                    }
                    Text("Drag on the image to choose the area to keep. Drag a corner to resize it or the inside to move it. Press Return to apply.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let selected = model.selected {
                Section("Selected \(selected.kind == .badge ? "Step" : selected.kind.rawValue.capitalized)") {
                    if selected.hasText {
                        TextField("Text", text: Binding(get: { model.selectedText }, set: { model.selectedText = $0 }),
                                  axis: .vertical)
                            .lineLimit(1...6)
                            .focused($textFocused)
                    }
                    Button("Delete", role: .destructive) { model.deleteSelected() }
                }
            }

            if let image = model.image {
                Section("Image") {
                    LabeledContent("Size", value: "\(image.width) × \(image.height)")
                    HStack {
                        Button { model.rotate(clockwise: false) } label: { Label("Rotate Left", systemImage: "rotate.left") }
                        Button { model.rotate(clockwise: true) } label: { Label("Rotate Right", systemImage: "rotate.right") }
                    }
                    Button { model.tool = .crop } label: { Label("Crop…", systemImage: "crop") }
                    Button { model.removeBackground() } label: {
                        Label(model.isWorking ? "Removing Background…" : "Remove Background", systemImage: Tool.background.symbol)
                    }
                    .disabled(model.isWorking)
                    Button("Remove All Annotations") { model.removeAll() }
                        .disabled(model.annotations.isEmpty)
                    Button("Close Image") { model.close() }
                }
            } else {
                Section {
                    Text("Open an image to start. Pick a tool in the toolbar, then drag on the image. Use the arrow cursor to move things or drag their end points.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
