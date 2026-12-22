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

        // Compress PDF, and a PDF dropped on an image tool finding its way here.
        let samplePDF = sampleDir.appendingPathComponent("sample.pdf")
        if FileManager.default.fileExists(atPath: samplePDF.path) {
            setTool(.pdf)
            await snap("3c-pdf-empty")
            app.pdf.destination = .folder(results)
            app.pdf.add([samplePDF, sampleDir.appendingPathComponent("text-only.pdf")])
            await pause(1)
            app.pdf.start()
            await wait { !app.pdf.isRunning }
            await snap("3d-pdf-done")
            let before = app.pdf.items.count
            let routed = app.drop([samplePDF], on: .images) && app.tool == .pdf && app.pdf.items.count == before
            print("PDF: \(app.pdf.items.map { "\($0.url.lastPathComponent) \($0.status) \($0.originalBytes)→\($0.outputBytes ?? 0), \($0.pages ?? 0) pages" }); PDF dropped on Compress Images opens Compress PDF: \(routed)")
        }

        // PDF to Image, including a password-protected PDF: wrong password, right password, export.
        let lockedPDF = sampleDir.appendingPathComponent("locked.pdf")
        if FileManager.default.fileExists(atPath: lockedPDF.path) {
            let model = app.pdfImages
            setTool(.pdfImages)
            model.destination = .folder(results)
            model.add([samplePDF, lockedPDF])
            await pause(1.2)
            await snap("3e-pdf-images-locked")
            let lockedID = model.items.first { $0.status == .locked }?.id
            var report = ["detected as locked: \(lockedID != nil)"]
            if let lockedID {
                model.unlock(lockedID, password: "not-the-password")
                await pause(1)
                report.append("wrong password rejected: \(model.items.first { $0.id == lockedID }.map { $0.status == .locked && $0.wrongPassword } ?? false)")
                model.unlock(lockedID, password: "open-sesame")
                await pause(1)
                report.append("right password unlocks: \(model.items.first { $0.id == lockedID }.map { $0.status == .pending && $0.pages == 3 } ?? false)")
            }
            model.start()
            await wait { !model.isRunning }
            await snap("3f-pdf-images-done")
            report.append("exported: \(model.items.map { "\($0.url.lastPathComponent) \($0.status), first file \($0.outputURLs.first?.lastPathComponent ?? "-")" })")
            let before = images.items.count
            app.send(model.resultURLs, to: .images)
            report.append("pages sent on to Compress Images: \(app.tool == .images && images.items.count == before + model.resultURLs.count)")
            print("PDF to Image — " + report.joined(separator: "; "))
        }

        // Image to PDF: one PDF for all, then one per image; page order, paste, and passing the result on.
        do {
            let model = app.imagesPDF
            setTool(.imagesPDF)
            await snap("3i-image-pdf-empty")
            model.destination = .folder(results)
            model.add([photo, graphic])
            await pause(1)
            model.name = "Album v1.2"
            model.start()
            await wait { !model.isRunning }
            await snap("3j-image-pdf-done")
            let combined = model.resultURLs.first
            var report = ["one PDF: \(combined?.lastPathComponent ?? "-") with \(combined.flatMap { PDFImages.info(url: $0)?.pageCount } ?? 0) pages (\(model.state))"]
            model.shift(model.items[1].id, by: -1)
            model.start()
            await wait { !model.isRunning }
            let firstPage = model.resultURLs.first.flatMap { PDFImages.thumbnail(url: $0, maxPixel: 400) }
            report.append("moved up: list starts with \(model.items.first?.url.lastPathComponent ?? "-"), page 1 is \(firstPage.map { "\($0.width)×\($0.height)" } ?? "-"), same file replaced: \(model.resultURLs.first == combined)")
            if let pixels = ImageEngine.loadImage(url: photo, maxPixel: 600) {
                let board = NSPasteboard.withUniqueName()
                board.clearContents()
                board.writeObjects([NSImage(cgImage: pixels, size: .zero)])
                report.append("pasted image added: \(app.paste(into: .imagesPDF, from: board) && model.items.count == 3)")
                board.releaseGlobally()
            }
            model.combine = false
            model.start()
            await wait { !model.isRunning }
            await snap("3k-image-pdf-separate")
            report.append("one per image: \(model.resultURLs.map(\.lastPathComponent)) (\(model.state))")
            let before = app.pdf.items.count, made = model.resultURLs.count
            app.send(model.resultURLs, to: .pdf)
            report.append("sent on to Compress PDF: \(app.tool == .pdf && app.pdf.items.count == before + made)")
            let dropped = app.drop([graphic], on: .imagesPDF) && model.items.count == 3
            report.append("image dropped on it stays (no duplicate): \(dropped); a PDF dropped on it goes to Compress PDF: \(app.drop([samplePDF], on: .imagesPDF) && app.tool == .pdf)")
            print("Image to PDF — " + report.joined(separator: "; "))
        }

        // Unlock PDF: a PDF locked with an open password, one restricted by a permissions password, one unprotected.
        let restrictedPDF = sampleDir.appendingPathComponent("restricted.pdf")
        if FileManager.default.fileExists(atPath: lockedPDF.path), FileManager.default.fileExists(atPath: restrictedPDF.path) {
            let model = app.pdfUnlock
            setTool(.pdfUnlock)
            model.destination = .folder(results)
            model.add([lockedPDF, restrictedPDF, samplePDF])
            await pause(1.5)
            await snap("3g-unlock-waiting")
            func status(_ url: URL) -> UnlockPDFModel.Item.Status? { model.items.first { $0.url == url }?.status }
            var report = ["detected: locked \(status(lockedPDF) == .needsPassword), restricted \(status(restrictedPDF) == .needsPassword), plain \(status(samplePDF) == .notProtected)"]
            if let lockedID = model.items.first(where: { $0.url == lockedPDF })?.id, let restrictedID = model.items.first(where: { $0.url == restrictedPDF })?.id {
                model.tryPassword("not-the-password", for: lockedID)
                report.append("wrong password rejected: \(status(lockedPDF) == .needsPassword && model.items.first { $0.id == lockedID }?.wrongPassword == true)")
                model.tryPassword("open-sesame", for: lockedID)
                report.append("open password accepted: \(status(lockedPDF) == .ready); it does not lift the other PDF's restrictions: \(status(restrictedPDF) == .needsPassword)")
                model.tryPassword("owner-pass", for: restrictedID)
                report.append("permissions password accepted: \(status(restrictedPDF) == .ready)")
            }
            model.start()
            await wait { !model.isRunning }
            await snap("3h-unlock-done")
            let saved = model.items.compactMap(\.outputURL)
            report.append("saved \(saved.map(\.lastPathComponent)), all unprotected: \(saved.count == 2 && saved.allSatisfy { PDFUnlocker.protection(of: $0) == .unprotected })")
            report.append("originals still protected: \(PDFUnlocker.protection(of: lockedPDF) == .locked && PDFUnlocker.protection(of: restrictedPDF) == .restricted)")
            print("Unlock PDF — " + report.joined(separator: "; "))
        }

        // JSON Tools: every mode through the real model, then the files it would save.
        do {
            let model = app.json
            setTool(.json)
            func settle() async {
                await pause(0.5)
                await wait { !model.isWorking }
            }
            model.input = JSONModel.sample
            await settle()
            var report = ["beautify: \(model.output.hasPrefix("{\n  \"orders\": [") && model.problem == nil)"]
            await snap("3i-json-beautify")
            model.mode = .minify
            await settle()
            report.append("minify: \(model.output == JSONModel.sample)")
            model.mode = .encode
            await settle()
            let encoded = model.output
            report.append("encode: \(encoded.hasPrefix("\"{\\\"orders\\\":"))")
            model.useResultAsInput()
            model.mode = .decode
            await settle()
            report.append("decode restores the original: \(model.output == JSONModel.sample)")
            model.useResultAsInput()
            model.mode = .csv
            await settle()
            report.append("csv table: \(model.table?.rows.count ?? 0) rows × \(model.table?.headers.count ?? 0) columns from \(model.table?.source ?? "-")")
            await snap("3j-json-csv")
            let csv = try model.export()
            model.mode = .xlsx
            await settle()
            let xlsx = try model.export()
            try csv.data.write(to: results.appendingPathComponent("orders.\(csv.ext)"))
            try xlsx.data.write(to: results.appendingPathComponent("orders.\(xlsx.ext)"))
            report.append("exports: \(csv.ext) \(csv.data.count) bytes, \(xlsx.ext) \(xlsx.data.count) bytes")
            model.input = "{\"a\": 1,}"
            model.mode = .beautify
            await settle()
            report.append("bad JSON explained: \(model.problem ?? "-")")
            await snap("3k-json-error")
            let file = results.appendingPathComponent("dropped.json")
            try Data(JSONModel.sample.utf8).write(to: file)
            let routed = app.drop([file], on: .images) && app.tool == .json
            await settle()
            report.append("JSON file dropped on Compress Images opens here and loads: \(routed && model.input == JSONModel.sample)")
            print("JSON Tools — " + report.joined(separator: "; "))
        } catch {
            print("JSON Tools — FAILED: \(error)")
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

/// Developer aid, inactive in normal use: takes the README screenshots.
///
/// Launch the app binary with `MP_SCREENSHOT_DIR=<output folder>` and `MP_DEMO_DIR=<folder of
/// demo images and a video>`. The app steps through its tools with that content, photographs
/// its own window after each step, and quits. An app may capture its own window without
/// screen-recording permission, and unlike a self-drawn snapshot this includes the glass.
@MainActor
enum ScreenshotTour {
    static func runIfRequested(app: AppState) async {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["MP_SCREENSHOT_DIR"], let demo = env["MP_DEMO_DIR"] else { return }
        let outDir = URL(fileURLWithPath: out), results = outDir.appendingPathComponent("results")
        try? FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        func wait(until done: () -> Bool) async {
            for _ in 0..<600 where !done() { await pause(0.1) }
        }

        await pause(1)
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else {
            NSApp.terminate(nil)
            return
        }
        window.setFrame(NSRect(x: 0, y: 0, width: 1240, height: 800), display: true)
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // Always light, so the whole set matches whatever the Mac is set to.
        NSApp.appearance = NSAppearance(named: .aqua)

        func shot(_ name: String) async {
            // An inactive window is drawn greyed out, so take focus back before every picture.
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            await pause(1.1)
            guard let image = capture(window),
                  let destination = CGImageDestinationCreateWithURL(outDir.appendingPathComponent(name + ".png") as CFURL,
                                                                    "public.png" as CFString, 1, nil)
            else {
                print("capture failed: \(name)")
                return
            }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
            print("captured \(name): \(image.width)×\(image.height)")
        }

        if env["MP_TOUR_ONLY"] == "json" {
            app.tool = .json
            app.json.input = JSONModel.sample
            await pause(1)
            await shot("json-beautify")
            app.json.mode = .xlsx
            await pause(1)
            await shot("json-excel")
            NSApp.terminate(nil)
            return
        }

        let files = ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: demo), includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let images = files.filter { Files.conforms($0, to: .image) }
        let videos = files.filter { Files.conforms($0, to: .movie) }
        guard let subject = images.first(where: { $0.pathExtension.lowercased() == "jpg" }) ?? images.first else {
            print("no demo images in \(demo)")
            NSApp.terminate(nil)
            return
        }

        func imageToPDF() async {
            app.tool = .imagesPDF
            app.imagesPDF.destination = .folder(results)
            app.imagesPDF.add(images)
            await pause(1.5)
            app.imagesPDF.start()
            await wait { !app.imagesPDF.isRunning }
            await shot("image-to-pdf")
        }
        if env["MP_TOUR_ONLY"] == "image-pdf" {
            await imageToPDF()
            NSApp.terminate(nil)
            return
        }

        app.tool = .images
        app.images.destination = .folder(results)
        app.images.add(images)
        await pause(1.2)
        app.images.run(useWatermark: false)
        await wait { !app.images.isRunning }
        await shot("compress-images")

        app.tool = .convert
        app.convert.destination = .folder(results)
        app.convert.imageFormat = .webp
        app.convert.container = .mov
        app.convert.add(files)
        await pause(1.2)
        app.convert.start()
        await wait { !app.convert.isRunning }
        await shot("convert-format")

        app.tool = .background
        app.cutout.add([subject])
        await pause(3.5)
        await shot("remove-background")

        app.tool = .watermark
        app.watermark.watermark.text = "© Loka Media"
        app.watermark.add(images)
        await pause(2.5)
        await shot("watermark")

        app.tool = .annotate
        app.annotate.load(subject)
        await pause(0.5)
        let width = CGFloat(app.annotate.image?.width ?? 2400), height = CGFloat(app.annotate.image?.height ?? 1520)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: width * x, y: height * y) }
        func drag(_ tool: AnnotateTool, from: CGPoint, to: CGPoint) {
            app.annotate.tool = tool
            app.annotate.dragChanged(to: from, start: from, tolerance: 20)
            app.annotate.dragChanged(to: to, start: from, tolerance: 20)
            app.annotate.dragEnded(tolerance: 20)
        }
        drag(.arrow, from: point(0.66, 0.30), to: point(0.50, 0.37))
        drag(.badge, from: point(0.70, 0.25), to: point(0.70, 0.25))
        drag(.text, from: point(0.56, 0.62), to: point(0.56, 0.62))
        app.annotate.selectedText = "Lift-off at sunset"
        app.annotate.tool = .select
        app.annotate.selection = nil
        window.makeFirstResponder(nil)
        await shot("edit-image")

        app.tool = .video
        app.video.add(videos)
        await pause(2.5)
        await shot("compress-video")

        app.tool = .json
        app.json.input = JSONModel.sample
        await pause(1)
        await shot("json-beautify")
        app.json.mode = .xlsx
        await pause(1)
        await shot("json-excel")
        app.json.mode = .beautify

        await imageToPDF()

        // The PDF tools. `MP_DEMO_PASSWORD` opens one of the protected demo PDFs; any others stay locked on purpose.
        let pdfs = files.filter { Files.conforms($0, to: .pdf) }
        if !pdfs.isEmpty {
            let password = env["MP_DEMO_PASSWORD"] ?? ""
            app.tool = .pdf
            app.pdf.destination = .folder(results)
            app.pdf.add(pdfs.filter { PDFUnlocker.protection(of: $0) == .unprotected })
            await pause(1.5)
            app.pdf.start()
            await wait { !app.pdf.isRunning }
            await shot("compress-pdf")

            app.tool = .pdfImages
            app.pdfImages.destination = .folder(results)
            app.pdfImages.add(pdfs)
            await pause(1.8)
            if let locked = app.pdfImages.items.first(where: { $0.status == .locked }) {
                app.pdfImages.unlock(locked.id, password: password)
                await pause(1)
            }
            app.pdfImages.start()
            await wait { !app.pdfImages.isRunning }
            await shot("pdf-to-image")

            app.tool = .pdfUnlock
            app.pdfUnlock.destination = .folder(results)
            app.pdfUnlock.add(pdfs)
            await pause(1.8)
            if let waiting = app.pdfUnlock.items.first(where: { $0.status == .needsPassword }) {
                app.pdfUnlock.tryPassword(password, for: waiting.id)
            }
            app.pdfUnlock.start()
            await wait { !app.pdfUnlock.isRunning }
            await shot("unlock-pdf")
        }

        NSApp.terminate(nil)
    }

    /// Photographs this app's own window, including its shadow.
    private static func capture(_ window: NSWindow) -> CGImage? {
        // The function is unavailable to Swift on current SDKs, but still exported by CoreGraphics.
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let createImage = unsafeBitCast(symbol, to: CreateImage.self)
        let includingWindow: UInt32 = 1 << 3, bestResolution: UInt32 = 1 << 3
        return createImage(.null, includingWindow, UInt32(window.windowNumber), bestResolution)?.takeRetainedValue()
    }
}
