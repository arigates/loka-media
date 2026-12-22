# Loka Media

**A unified, native media workspace built for macOS.**

Compress, convert, cut out, watermark and mark up images and video in one app. Written in Swift and SwiftUI; everything runs locally on your Mac and originals are never modified.

![Loka Media compressing a batch of images](docs/screenshots/compress-images.png)

## Download

Get the latest **Loka-Media-x.y.dmg** from the [Releases page](https://github.com/arigates/loka-media/releases/latest), open it, and drag Loka Media into Applications.

Requirements: a Mac with Apple silicon and macOS 14 or later.

The app is not notarised by Apple yet, so macOS blocks the first launch. To allow it: try to open the app once, then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. This is only needed the first time.

## Tools

| Tool | What it does |
|---|---|
| **Compress Images** | Batch resize and compress JPEG, PNG, HEIC, WebP and more. PNGs are reduced to an optimised colour palette with transparency kept. |
| **Compress Video** | Re-encode with the hardware encoder: H.264 or HEVC, 4K down to 360p, quality presets or a custom bitrate, frame-rate cap, optional audio removal. Shows the estimated size before you start. |
| **Compress PDF** | Shrinks the images inside a PDF with three presets or custom settings. Text and vector graphics are left untouched, so they stay sharp and selectable. |
| **Image to PDF** | Puts pictures into a PDF, one per page, in the order you arrange them: one PDF for all, or one per image. Pages match each picture or use A4 or US Letter with margins. JPEGs are never made bigger; an original-quality option keeps every pixel. |
| **PDF to Image** | Turns every page (or a page range) into a PNG, JPEG, WebP or HEIC at 72 to 600 dpi. Opens password-protected PDFs when you enter the password, which is never saved. |
| **Unlock PDF** | Saves a copy of a password-protected PDF that opens without the password. You must enter a password the PDF accepts; pages are copied unchanged, so quality, text and links are kept. |
| **JSON Tools** | Beautify and minify JSON (key order and long numbers kept exactly), encode text as a JSON string and decode it back, and turn JSON into CSV or an Excel workbook with a preview first. |
| **Convert Format** | Change images between JPEG, PNG, HEIC and WebP, and MOV videos to MP4 or back. Video and audio are copied without re-encoding when the target format allows it. |
| **Remove Background** | Cuts the subject out with on-device subject detection (works offline). Transparent or solid-colour background, optional trim to the subject. |
| **Watermark** | Text or logo watermark on a whole batch, with live preview: size, opacity, rotation, 9 positions or tiled. |
| **Edit Image** | Crop (free or fixed aspect ratio) and rotate, then add arrows, lines, rectangles, ellipses, numbered steps, text labels and freehand. Move things, drag end points, undo/redo, copy or save. |

## Screenshots

| Remove Background | Edit Image |
|---|---|
| ![Remove Background](docs/screenshots/remove-background.png) | ![Edit Image](docs/screenshots/edit-image.png) |
| **Watermark** | **Convert Format** |
| ![Watermark](docs/screenshots/watermark.png) | ![Convert Format](docs/screenshots/convert-format.png) |

### PDF tools

| Compress PDF | Image to PDF |
| --- | --- |
| ![Compress PDF](docs/screenshots/compress-pdf.png) | ![Image to PDF](docs/screenshots/image-to-pdf.png) |
| **PDF to Image** | **Unlock PDF** |
| ![PDF to Image](docs/screenshots/pdf-to-image.png) | ![Unlock PDF](docs/screenshots/unlock-pdf.png) |

## Working across tools

- **Send To** (toolbar and right-click on any file) passes results straight to another tool, for example Remove Background → Watermark → Compress Images.
- Dropping a file on a tool that cannot use it opens the tool that can.
- **Paste** (⌘V or the Paste button) adds a copied image file or copied image data. Results for pasted images are saved to Downloads.

## Build and run

Requires macOS 14 or later, the Swift toolchain (Xcode or just the Command Line Tools) and libwebp for WebP output:

```bash
brew install webp
```

libwebp is linked statically, so the finished app does not need Homebrew.

```bash
./build.sh run
```

This produces `build/Loka Media.app`. Drag it into `/Applications` to keep it.

To package a DMG for other people:

```bash
./build.sh dist
```

## Project layout

- `Sources/MediaCore` — the processing engine, no UI (image pipeline, PNG quantizer, watermark, annotation renderer, video compressor).
- `Sources/MediaProcessor` — the SwiftUI app.
- `Sources/SelfTest` — command-line smoke test for the engine.

## Tests

```bash
swift run -c release SelfTest /tmp
```

Generates sample images and a clip, runs every engine on them, and checks the results.

The screenshots above are taken by the app itself: launch the binary with `MP_SCREENSHOT_DIR` (output folder) and `MP_DEMO_DIR` (a folder of demo images and a video) and it steps through the tools and photographs its own window.

For the UI, launch the app binary with `MP_SNAPSHOT_DIR` (output folder) and `MP_SAMPLE_DIR` (the `selftest` folder produced above): it drives each tool with the samples, saves a picture of its window after every step, and quits.

## Notes

- On macOS 26 and later the app uses Liquid Glass: the system toolbar, sidebar and inspector, plus glass for the main action buttons and the floating panels (`glassPanel` and `primaryActionStyle` in `Shared.swift`). Older systems get standard materials.
- `build.sh` re-stamps the binary with the SDK it was really built with (`vtool`). SwiftPM records the deployment target (macOS 14) as the SDK, and macOS then runs the app in its legacy appearance, with the header overhanging the sidebar by 2 points.

- The app is ad-hoc signed and not sandboxed. Until it is signed with a Developer ID and notarised, people who download it have to approve the first launch by hand (see Download).
- WebP encoding uses [libwebp](https://chromium.googlesource.com/webm/libwebp) (BSD licence); its licence text is included in the app bundle.
- `@Local` in `Shared.swift` stands in for SwiftUI's `@State`, whose compiler plugin ships only with the full Xcode app. With Xcode installed you can swap it back.

## Contributing

Contributions are welcome. Changes reach `main` only through pull requests; see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Loka Media is released under the [MIT License](LICENSE).
