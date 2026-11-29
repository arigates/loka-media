import AppKit
import MediaCore
import SwiftUI
import UniformTypeIdentifiers

enum AnnotateTool: String, CaseIterable, Identifiable {
    case select, crop, arrow, line, rectangle, ellipse, text, badge, pen

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: return "Select and Move"
        case .crop: return "Crop"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .text: return "Text"
        case .badge: return "Numbered Step"
        case .pen: return "Freehand"
        }
    }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .crop: return "crop"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .text: return "textformat"
        case .badge: return "1.circle"
        case .pen: return "scribble"
        }
    }

    var kind: Annotation.Kind? {
        switch self {
        case .select, .crop: return nil
        case .arrow: return .arrow
        case .line: return .line
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .text: return .text
        case .badge: return .badge
        case .pen: return .pen
        }
    }
}

enum CropAspect: String, CaseIterable, Identifiable {
    case free, original, square, r4x3, r3x2, r16x9

    var id: String { rawValue }

    var title: String {
        switch self {
        case .free: return "Free"
        case .original: return "Original"
        case .square: return "Square (1:1)"
        case .r4x3: return "4:3"
        case .r3x2: return "3:2"
        case .r16x9: return "16:9"
        }
    }

    /// Long side over short side, or nil when unconstrained.
    var ratio: CGFloat? {
        switch self {
        case .free, .original: return nil
        case .square: return 1
        case .r4x3: return 4.0 / 3
        case .r3x2: return 3.0 / 2
        case .r16x9: return 16.0 / 9
        }
    }
}

@MainActor
final class AnnotateModel: ObservableObject {
    @Published private(set) var image: CGImage?
    @Published private(set) var sourceURL: URL?
    @Published private(set) var annotations: [Annotation] = []
    @Published var selection: UUID? {
        didSet { if selection != oldValue { loadStyleFromSelection() } }
    }
    @Published var tool: AnnotateTool = .arrow {
        didSet { if tool != .crop { cropRect = nil } }
    }
    /// Pending crop area in image pixels, while the Crop tool is active.
    @Published private(set) var cropRect: CGRect?
    @Published var cropAspect = CropAspect.free

    // Current style: applies to new annotations and to the selected one.
    @Published var color = Color(RGBAColor.red) { didSet { applyStyleToSelection() } }
    @Published var lineWidth: Double = 6 { didSet { applyStyleToSelection() } }
    @Published var fontSize: Double = 48 { didSet { applyStyleToSelection() } }
    @Published var textBackground = true { didSet { applyStyleToSelection() } }

    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// Bumped when the text field in the inspector should take focus.
    @Published private(set) var textFocusRequest = 0
    @Published var message: String?
    /// True while a slow operation (background removal) is running.
    @Published private(set) var isWorking = false

    /// Undo covers the picture itself too, so crop and rotate can be undone.
    private struct Snapshot {
        var image: CGImage?
        var annotations: [Annotation]
    }

    private var snapshot: Snapshot { Snapshot(image: image, annotations: annotations) }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var coalesceKey: String?
    private var syncingStyle = false

    private enum Drag {
        case idle, ignored
        case creating(UUID)
        case moving(UUID, last: CGPoint, checkpointed: Bool)
        case handle(UUID, isStart: Bool, checkpointed: Bool)
        case cropDraw(anchor: CGPoint)
        case cropMove(last: CGPoint)
    }

    private var drag = Drag.idle

    var selected: Annotation? { annotations.first { $0.id == selection } }
    private var selectedIndex: Int? { annotations.firstIndex { $0.id == selection } }

    var longEdge: Double { Double(max(image?.width ?? 1000, image?.height ?? 1000)) }

    // MARK: Loading

    func load(_ url: URL) {
        guard let loaded = ImageEngine.loadImage(url: url) else {
            message = "Could not open \(url.lastPathComponent)"
            return
        }
        setImage(loaded, url: url)
    }

    func paste() {
        let pasteboard = NSPasteboard.general
        if let url = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first(where: { Files.conforms($0, to: .image) }) {
            load(url)
        } else if let nsImage = NSImage(pasteboard: pasteboard),
                  let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            setImage(cgImage, url: nil)
        } else {
            message = "There is no image on the clipboard"
        }
    }

    func close() {
        image = nil
        sourceURL = nil
        annotations = []
        selection = nil
        resetHistory()
    }

    private func setImage(_ newImage: CGImage, url: URL?) {
        image = newImage
        sourceURL = url
        annotations = []
        selection = nil
        resetHistory()
        // Start with sizes that look right for this image's resolution.
        lineWidth = max(3, (longEdge / 220).rounded())
        fontSize = max(14, (longEdge / 28).rounded())
        tool = .arrow
    }

    // MARK: Undo

    private func resetHistory() {
        undoStack = []
        redoStack = []
        coalesceKey = nil
        canUndo = false
        canRedo = false
    }

    /// Saves the current state for undo. Calls sharing a key (typing, dragging a slider) collapse into one step.
    private func checkpoint(key: String? = nil) {
        if let key, key == coalesceKey { return }
        coalesceKey = key
        undoStack.append(snapshot)
        redoStack = []
        canUndo = true
        canRedo = false
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(snapshot)
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(snapshot)
        restore(next)
    }

    private func restore(_ state: Snapshot) {
        image = state.image
        annotations = state.annotations
        cropRect = nil
        coalesceKey = nil
        if selected == nil { selection = nil }
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    // MARK: Background removal

    func removeBackground() {
        guard let current = image, !isWorking else { return }
        isWorking = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try BackgroundRemover.cutout(current) }
            }.value
            isWorking = false
            guard image === current else { return } // the picture changed while we were working
            switch result {
            case .success(let cutout):
                checkpoint()
                image = cutout
            case .failure(let error):
                message = error.localizedDescription
            }
        }
    }

    // MARK: Crop and rotate

    func rotate(clockwise: Bool) {
        guard let current = image, let turned = ImageEngine.rotated(current, clockwise: clockwise) else { return }
        checkpoint()
        let size = CGSize(width: current.width, height: current.height)
        annotations = annotations.map { AnnotationRenderer.rotated($0, clockwise: clockwise, imageSize: size) }
        image = turned
        cropRect = nil
    }

    func applyCrop() {
        guard let current = image, let rect = cropRect else { return }
        let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: current.width, height: current.height))
        guard let result = ImageEngine.cropped(current, to: area) else { return }
        checkpoint()
        for index in annotations.indices { annotations[index].translate(dx: -area.minX, dy: -area.minY) }
        image = result
        cropRect = nil
        selection = nil
        tool = .select
    }

    func cancelCrop() {
        cropRect = nil
    }

    private var imageBounds: CGRect {
        CGRect(x: 0, y: 0, width: image?.width ?? 0, height: image?.height ?? 0)
    }

    private func clamped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), imageBounds.width), y: min(max(p.y, 0), imageBounds.height))
    }

    /// Rectangle from a fixed corner to the pointer, honouring the chosen aspect ratio.
    private func cropRect(from anchor: CGPoint, to point: CGPoint) -> CGRect {
        let dx = point.x - anchor.x, dy = point.y - anchor.y
        var w = abs(dx), h = abs(dy)
        var ratio: CGFloat?
        if cropAspect == .original, imageBounds.height > 0 {
            ratio = imageBounds.width / imageBounds.height
        } else if let r = cropAspect.ratio {
            ratio = w >= h ? r : 1 / r // follow the direction of the drag: landscape or portrait
        }
        if let ratio, h > 0 {
            if w / h > ratio { w = h * ratio } else { h = w / ratio }
        }
        return CGRect(x: dx >= 0 ? anchor.x : anchor.x - w, y: dy >= 0 ? anchor.y : anchor.y - h, width: w, height: h)
    }

    private func beginCrop(at point: CGPoint, tolerance: CGFloat) {
        if let rect = cropRect {
            // Drag a corner to resize (the opposite corner stays put), or the inside to move.
            let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                           CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
            for (index, corner) in corners.enumerated() where hypot(point.x - corner.x, point.y - corner.y) <= tolerance * 1.5 {
                drag = .cropDraw(anchor: corners[3 - index])
                return
            }
            if rect.contains(point) {
                drag = .cropMove(last: point)
                return
            }
        }
        cropRect = nil
        drag = .cropDraw(anchor: clamped(point))
    }

    // MARK: Editing

    func deleteSelected() {
        guard let index = selectedIndex else { return }
        checkpoint()
        annotations.remove(at: index)
        selection = nil
    }

    func removeAll() {
        guard !annotations.isEmpty else { return }
        checkpoint()
        annotations = []
        selection = nil
    }

    var selectedText: String {
        get { selected?.text ?? "" }
        set {
            guard let index = selectedIndex, annotations[index].text != newValue else { return }
            checkpoint(key: "text-\(annotations[index].id)")
            annotations[index].text = newValue
        }
    }

    private func applyStyleToSelection() {
        guard !syncingStyle, let index = selectedIndex else { return }
        var updated = annotations[index]
        updated.color = color.rgba
        updated.lineWidth = lineWidth
        updated.fontSize = fontSize
        if updated.kind == .text { updated.textBackground = textBackground }
        guard updated != annotations[index] else { return }
        checkpoint(key: "style-\(updated.id)")
        annotations[index] = updated
    }

    private func loadStyleFromSelection() {
        guard let annotation = selected else { return }
        syncingStyle = true
        defer { syncingStyle = false }
        color = Color(annotation.color)
        lineWidth = annotation.lineWidth
        fontSize = annotation.fontSize
        if annotation.kind == .text { textBackground = annotation.textBackground }
    }

    private func make(_ kind: Annotation.Kind, at point: CGPoint) -> Annotation {
        var annotation = Annotation(kind: kind, start: point)
        annotation.color = color.rgba
        annotation.lineWidth = lineWidth
        annotation.fontSize = fontSize
        annotation.textBackground = textBackground
        return annotation
    }

    // MARK: Pointer handling (all points in image pixels)

    func dragChanged(to point: CGPoint, start: CGPoint, tolerance: CGFloat) {
        if case .idle = drag {
            begin(at: start, tolerance: tolerance)
            if case .idle = drag { drag = .ignored }
        }
        switch drag {
        case .creating(let id):
            guard let index = annotations.firstIndex(where: { $0.id == id }) else { return }
            if annotations[index].kind == .pen {
                if let last = annotations[index].points.last, hypot(last.x - point.x, last.y - point.y) > tolerance / 8 {
                    annotations[index].points.append(point)
                }
            } else {
                annotations[index].end = point
            }

        case .moving(let id, let last, let checkpointed):
            guard let index = annotations.firstIndex(where: { $0.id == id }), point != last else { return }
            if !checkpointed { checkpoint() }
            annotations[index].translate(dx: point.x - last.x, dy: point.y - last.y)
            drag = .moving(id, last: point, checkpointed: true)

        case .handle(let id, let isStart, let checkpointed):
            guard let index = annotations.firstIndex(where: { $0.id == id }) else { return }
            if !checkpointed {
                checkpoint()
                drag = .handle(id, isStart: isStart, checkpointed: true)
            }
            if isStart { annotations[index].start = point } else { annotations[index].end = point }

        case .cropDraw(let anchor):
            cropRect = cropRect(from: anchor, to: clamped(point))

        case .cropMove(let last):
            guard var rect = cropRect else { return }
            rect.origin.x = min(max(rect.minX + point.x - last.x, 0), imageBounds.width - rect.width)
            rect.origin.y = min(max(rect.minY + point.y - last.y, 0), imageBounds.height - rect.height)
            cropRect = rect
            drag = .cropMove(last: point)

        case .idle, .ignored:
            break
        }
    }

    func dragEnded(tolerance: CGFloat) {
        if case .creating(let id) = drag, let index = annotations.firstIndex(where: { $0.id == id }) {
            let annotation = annotations[index]
            // A click without a drag would leave an invisible zero-size shape behind.
            if annotation.isTwoPoint,
               hypot(annotation.end.x - annotation.start.x, annotation.end.y - annotation.start.y) < tolerance / 2 {
                annotations.remove(at: index)
                undoStack.removeLast()
                canUndo = !undoStack.isEmpty
                // Treat the click as "select what is under the pointer", whatever tool is active.
                selection = annotations.last {
                    AnnotationRenderer.hitTest($0, at: annotation.start, tolerance: tolerance)
                }?.id
            }
        }
        if case .cropDraw = drag, let rect = cropRect, rect.width < 2 || rect.height < 2 {
            cropRect = nil // a click without a drag clears the selection
        }
        coalesceKey = nil
        drag = .idle
    }

    private func begin(at point: CGPoint, tolerance: CGFloat) {
        if tool == .crop {
            beginCrop(at: point, tolerance: tolerance)
            return
        }
        guard let kind = tool.kind else {
            beginSelect(at: point, tolerance: tolerance)
            return
        }
        checkpoint()
        var annotation = make(kind, at: point)
        switch kind {
        case .text:
            annotation.text = "Text"
            annotations.append(annotation)
            selection = annotation.id
            tool = .select
            textFocusRequest += 1
            drag = .moving(annotation.id, last: point, checkpointed: true)
        case .badge:
            annotation.text = "\(annotations.filter { $0.kind == .badge }.count + 1)"
            annotations.append(annotation)
            selection = annotation.id
            drag = .moving(annotation.id, last: point, checkpointed: true)
        default:
            annotations.append(annotation)
            selection = annotation.id
            drag = .creating(annotation.id)
        }
    }

    private func beginSelect(at point: CGPoint, tolerance: CGFloat) {
        // Endpoint handles of the current selection win over everything else.
        if let current = selected, current.isTwoPoint {
            if hypot(point.x - current.end.x, point.y - current.end.y) <= tolerance * 1.2 {
                drag = .handle(current.id, isStart: false, checkpointed: false)
                return
            }
            if hypot(point.x - current.start.x, point.y - current.start.y) <= tolerance * 1.2 {
                drag = .handle(current.id, isStart: true, checkpointed: false)
                return
            }
        }
        if let hit = annotations.last(where: { AnnotationRenderer.hitTest($0, at: point, tolerance: tolerance) }) {
            selection = hit.id
            drag = .moving(hit.id, last: point, checkpointed: false)
        } else {
            selection = nil
        }
    }

    // MARK: Export

    private func rendered() -> CGImage? {
        guard let image else { return nil }
        return AnnotationRenderer.render(image: image, annotations: annotations)
    }

    /// Writes the current result to a temporary PNG so it can be handed to another tool.
    func exportTemporary() -> URL? {
        guard let result = rendered() else { return nil }
        let folder = Files.scratchFolder
        let name = (sourceURL?.deletingPathExtension().lastPathComponent ?? "Image") + "-edited.png"
        let url = folder.appendingPathComponent(name)
        var settings = ImageSettings()
        settings.pngLossy = false
        guard let data = try? ImageEngine.encode(result, format: .png, settings: settings),
              (try? data.write(to: url, options: .atomic)) != nil
        else { return nil }
        return url
    }

    func copyToClipboard() {
        guard let result = rendered() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: result, size: .zero)])
        message = "Copied to clipboard"
    }

    func save() {
        guard let result = rendered() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.nameFieldStringValue = (sourceURL?.deletingPathExtension().lastPathComponent ?? "Image") + "-annotated.png"
        panel.directoryURL = sourceURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var settings = ImageSettings()
        settings.pngLossy = false
        settings.quality = 0.92
        let isJPEG = ["jpg", "jpeg"].contains(url.pathExtension.lowercased())
        do {
            try ImageEngine.encode(result, format: isJPEG ? .jpeg : .png, settings: settings).write(to: url, options: .atomic)
            message = "Saved \(url.lastPathComponent)"
        } catch {
            message = error.localizedDescription
        }
    }
}
