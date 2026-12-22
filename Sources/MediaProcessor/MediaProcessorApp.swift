import SwiftUI

@main
struct MediaProcessorApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .frame(minWidth: 940, minHeight: 600)
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

struct RootView: View {
    @StateObject private var app = AppState()

    var body: some View {
        NavigationSplitView {
            List(selection: $app.tool) {
                ForEach(Tool.sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.tools) { tool in
                            Label(tool.title, systemImage: tool.symbol).tag(tool)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 270)
        } detail: {
            switch app.tool ?? .images {
            case .images: CompressView(model: app.images)
            case .video: VideoView(model: app.video)
            case .pdf: CompressPDFView(model: app.pdf)
            case .imagesPDF: ImagesToPDFView(model: app.imagesPDF)
            case .pdfImages: PDFImagesView(model: app.pdfImages)
            case .pdfUnlock: UnlockPDFView(model: app.pdfUnlock)
            case .json: JSONView(model: app.json)
            case .convert: ConvertView(model: app.convert)
            case .background: RemoveBackgroundView(model: app.cutout)
            case .watermark: WatermarkView(model: app.watermark)
            case .annotate: AnnotateView(model: app.annotate)
            }
        }
        .environmentObject(app)
        .task {
            await UISmokeTest.runIfRequested(app: app)
            await ScreenshotTour.runIfRequested(app: app)
        }
    }
}
