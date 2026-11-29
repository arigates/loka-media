import AppKit
import MediaCore
import SwiftUI

/// Developer aid, inactive in normal use.
///
/// Launch the app binary with `MP_SNAPSHOT_DIR=<folder>` and `MP_SAMPLE_DIR=<folder
/// containing photo.jpg, graphic.png and clip.mov>` (the files `SelfTest` generates).
/// The app then drives every tool through its real models, saves a PNG of its own
/// window after each step, and quits. No screen-recording permission is needed
/// because the window draws itself into the bitmap.
@MainActor
enum UISmokeTest {
    static func runIfRequested(app: AppState) async {
        let images = app.images, watermark = app.watermark, video = app.video, convert = app.convert, annotate = app.annotate
        let setTool: (Tool) -> Void = { app.tool = $0 }
        let env = ProcessInfo.processInfo.environment
        guard let out = env["MP_SNAPSHOT_DIR"], let samples = env["MP_SAMPLE_DIR"] else { return }
        let outDir = URL(fileURLWithPath: out), sampleDir = URL(fileURLWithPath: samples)
        let results = outDir.appendingPathComponent("results")
        try? FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        let photo = sampleDir.appendingPathComponent("photo.jpg")
        let graphic = sampleDir.appendingPathComponent("graphic.png")
        let clip = sampleDir.appendingPathComponent("clip.mov")

        func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        func snap(_ name: String) async {
            await pause(0.6)
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
                  let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: outDir.appendingPathComponent(name + ".png"))
        }
        func wait(until done: () -> Bool) async {
            for _ in 0..<600 where !done() { await pause(0.1) }
        }

        await pause(1)
        await snap("1-compress-empty")
        let heicForPaste = outDir.appendingPathComponent("copied.heic")
        var pasteSettings = ImageSettings()
        pasteSettings.format = .heic
        try? ImageEngine.process(url: photo, settings: pasteSettings).data.write(to: heicForPaste)

        images.destination = .folder(results)
        images.add([photo, graphic])
        images.settings.resizeMode = .percent
        images.settings.resizePercent = 37
        await snap("2-compress-queued")
        images.settings.resizeMode = .none
        images.run(useWatermark: false)
        await wait { !images.isRunning }
        await snap("3-compress-done")

        // Paste: copied pixels and a copied file, via a private pasteboard (the real clipboard is not touched).
        if let pixels = ImageEngine.loadImage(url: photo, maxPixel: 800) {
            let board = NSPasteboard.withUniqueName()
            board.clearContents()
            board.writeObjects([NSImage(cgImage: pixels, size: .zero)])
            let count = images.items.count
            let pastedPixels = app.paste(into: .images, from: board) && images.items.count == count + 1
            board.clearContents()
            board.writeObjects([heicForPaste as NSURL])
            let pastedFile = app.paste(into: .images, from: board) && images.items.count == count + 2
            await pause(0.8)
            await snap("3b-compress-pasted")
            print("Paste — copied pixels: \(pastedPixels) (\(images.items.last(where: { $0.url.lastPathComponent.hasPrefix("Pasted") })?.url.lastPathComponent ?? "-")); copied file: \(pastedFile)")
            board.releaseGlobally()
        }

        setTool(.video)
        video.destination = .folder(results)
        video.add([clip])
        await pause(1)
        await snap("4-video-queued")
        video.start()
        await wait { !video.isRunning }
        await snap("5-video-done")

        // Convert Format: a real HEIC, a PNG, a JPEG (skipped) and MOV → MP4, then MP4 → MOV.
        setTool(.convert)
        await snap("5a-convert-empty")
        let heic = outDir.appendingPathComponent("sample.heic")
        var heicSettings = ImageSettings()
        heicSettings.format = .heic
        try? ImageEngine.process(url: photo, settings: heicSettings).data.write(to: heic)
        convert.destination = .folder(results.appendingPathComponent("converted"))
        try? FileManager.default.createDirectory(at: results.appendingPathComponent("converted"), withIntermediateDirectories: true)
        convert.add([heic, graphic, photo, clip, results.appendingPathComponent("clip-compressed.mp4")])
        await pause(1)
        await snap("5b-convert-queued")
        convert.start()
        await wait { !convert.isRunning }
        await snap("5c-convert-to-jpeg-mp4")
        func describe() -> String {
            convert.items.map { "\($0.url.lastPathComponent)=\($0.status)→\($0.outputURL?.lastPathComponent ?? "-")" }.joined(separator: "\n  ")
        }
        print("Convert (JPEG, MP4):\n  " + describe())
        convert.imageFormat = .png
        convert.container = .mov
        convert.start()
        await wait { !convert.isRunning }
        await snap("5d-convert-to-png-mov")
        print("Convert (PNG, MOV):\n  " + describe())
        convert.imageFormat = .webp
        convert.start()
        await wait { !convert.isRunning }
        await snap("5e-convert-to-webp")
        print("Convert (WebP):\n  " + describe())

        // Remove Background, using a system sample photo with a clear subject.
        let subject = URL(fileURLWithPath: "/Library/User Pictures/Animals/Parrot.heic")
        if FileManager.default.fileExists(atPath: subject.path) {
            setTool(.background)
            await snap("5f-background-empty")
            app.cutout.destination = .folder(results)
            app.cutout.add([subject])
            await pause(3)
            await snap("5g-background-preview")
            app.cutout.background.fill = RGBAColor(r: 0.1, g: 0.45, b: 0.9)
            await pause(1.5)
            await snap("5h-background-colour")
            app.cutout.background.fill = nil
            app.cutout.run(useWatermark: false, removeBackground: true)
            await wait { !app.cutout.isRunning }
            await snap("5i-background-exported")
            print("Remove background: \(app.cutout.items.map { "\($0.status) → \($0.outputURL?.lastPathComponent ?? "-")" })")

            // Linking: pass the result on to Watermark; a video dropped on an image tool goes to Compress Video.
            app.send(app.cutout.resultURLs, to: .watermark)
            await pause(0.5)
            let linked = app.tool == .watermark && watermark.items.contains { $0.url.lastPathComponent == "Parrot-no-bg.png" }
            await snap("5j-sent-to-watermark")
            watermark.clear()
            let routed = app.drop([clip], on: .images) && app.tool == .video
            print("Linking — result sent to Watermark: \(linked); video dropped on Compress Images opens Compress Video: \(routed)")
        }

        setTool(.watermark)
        watermark.destination = .folder(results)
        watermark.add([photo, graphic])
        await pause(1.5)
        await snap("6-watermark-preview")
        watermark.watermark.tiled = true
        watermark.watermark.rotation = 30
        watermark.watermark.size = 0.22
        watermark.watermark.opacity = 0.4
        await pause(1)
        await snap("7-watermark-tiled")
        watermark.run(useWatermark: true)
        await wait { !watermark.isRunning }
        await snap("8-watermark-exported")

        setTool(.annotate)
        await snap("9-annotate-empty")
        annotate.load(photo)
        let tolerance: CGFloat = 20
        func drag(_ tool: AnnotateTool, from: CGPoint, to: CGPoint) {
            annotate.tool = tool
            annotate.dragChanged(to: from, start: from, tolerance: tolerance)
            annotate.dragChanged(to: to, start: from, tolerance: tolerance)
            annotate.dragEnded(tolerance: tolerance)
        }
        drag(.arrow, from: CGPoint(x: 500, y: 1500), to: CGPoint(x: 1300, y: 800))
        drag(.rectangle, from: CGPoint(x: 1400, y: 400), to: CGPoint(x: 2300, y: 1000))
        drag(.badge, from: CGPoint(x: 400, y: 400), to: CGPoint(x: 400, y: 400))
        drag(.badge, from: CGPoint(x: 2600, y: 1500), to: CGPoint(x: 2600, y: 1500))
        drag(.text, from: CGPoint(x: 300, y: 1600), to: CGPoint(x: 300, y: 1600))
        annotate.selectedText = "Turn left here"
        await snap("10-annotate-text-selected")
        annotate.tool = .select
        annotate.dragChanged(to: CGPoint(x: 900, y: 1150), start: CGPoint(x: 900, y: 1150), tolerance: tolerance)
        annotate.dragEnded(tolerance: tolerance)
        await snap("11-annotate-arrow-selected")
        annotate.undo()
        annotate.redo()

        // Removal paths: click-select with a drawing tool active, the real Delete key, remove all, undo, close.
        func pressDelete() {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, characters: "\u{7F}",
                                               charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51)
            else { return }
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(nil)
            NSApp.sendEvent(event)
        }
        var report: [String] = []
        let before = annotate.annotations.count
        annotate.tool = .arrow
        annotate.dragChanged(to: CGPoint(x: 400, y: 400), start: CGPoint(x: 400, y: 400), tolerance: tolerance)
        annotate.dragEnded(tolerance: tolerance)
        report.append("click with arrow tool selects badge: \(annotate.selected?.kind == .badge && annotate.annotations.count == before)")
        pressDelete()
        await pause(0.3)
        report.append("Delete key removes it: \(annotate.annotations.count == before - 1 && annotate.selection == nil)")
        await snap("12-annotate-after-delete-key")
        annotate.removeAll()
        report.append("remove all: \(annotate.annotations.isEmpty)")
        annotate.undo()
        report.append("undo restores: \(annotate.annotations.count == before - 1)")
        annotate.close()
        await snap("13-annotate-closed")
        report.append("close image: \(annotate.image == nil)")
        print("Remove checks — " + report.joined(separator: "; "))
        annotate.load(photo)
        drag(.arrow, from: CGPoint(x: 500, y: 1500), to: CGPoint(x: 1300, y: 800))

        // Rotate, crop with a square constraint, then undo both.
        func size() -> String { "\(annotate.image?.width ?? 0)×\(annotate.image?.height ?? 0)" }
        var edits: [String] = ["start \(size())"]
        annotate.rotate(clockwise: true)
        edits.append("rotated right \(size()), arrow now \(annotate.annotations.first.map { "\(Int($0.start.x)),\(Int($0.start.y))→\(Int($0.end.x)),\(Int($0.end.y))" } ?? "-")")
        await snap("14-rotated")
        annotate.tool = .crop
        await snap("15-crop-tool-empty")
        annotate.cropAspect = .square
        annotate.dragChanged(to: CGPoint(x: 300, y: 400), start: CGPoint(x: 300, y: 400), tolerance: tolerance)
        annotate.dragChanged(to: CGPoint(x: 1500, y: 2400), start: CGPoint(x: 300, y: 400), tolerance: tolerance)
        annotate.dragEnded(tolerance: tolerance)
        edits.append("crop selection \(annotate.cropRect.map { "\(Int($0.width))×\(Int($0.height)) at \(Int($0.minX)),\(Int($0.minY))" } ?? "none")")
        await snap("16-crop-selection")
        annotate.applyCrop()
        edits.append("cropped \(size())")
        await snap("17-cropped")
        annotate.undo()
        edits.append("undo \(size())")
        annotate.undo()
        edits.append("undo \(size())")
        print("Crop/rotate — " + edits.joined(separator: "; "))

        // Editor: remove background (undoable), then send the edited result to Compress Images.
        if FileManager.default.fileExists(atPath: subject.path) {
            annotate.load(subject)
            let original = annotate.image
            annotate.removeBackground()
            await wait { !annotate.isWorking }
            let changed = annotate.image !== original && annotate.canUndo
            await snap("18-editor-background-removed")
            let before = images.items.count
            if let url = annotate.exportTemporary() { app.send([url], to: .images) }
            print("Editor — background removed: \(changed); edited image sent to Compress Images: \(app.tool == .images && images.items.count == before + 1)")
            setTool(.annotate)
        }
        print("UI smoke test: \(annotate.annotations.count) annotations, undo \(annotate.canUndo), "
            + "images done \(images.items.filter { $0.status == .done }.count)/\(images.items.count), "
            + "videos done \(video.items.filter { $0.status == .done }.count)/\(video.items.count), "
            + "watermarks done \(watermark.items.filter { $0.status == .done }.count)/\(watermark.items.count)")
        NSApp.terminate(nil)
    }
}
