import MediaCore
import SwiftUI

struct VideoView: View {
    @ObservedObject var model: VideoModel
    @EnvironmentObject private var app: AppState
    @Local private var showInspector = true

    var body: some View {
        Group {
            if model.items.isEmpty {
                EmptyDropView(symbol: "film.stack", title: "Drop Videos to Compress",
                              message: "MP4, MOV, M4V and more. Choose the resolution, codec and quality you need. Encoding uses your Mac's hardware encoder.",
                              buttonTitle: "Choose Videos…") { model.add(Files.open(.movie)) }
            } else {
                List(selection: $model.selection) {
                    ForEach(model.items) { item in
                        VideoRow(item: item, plan: model.plan(for: item))
                            .tag(item.id)
                            .contextMenu {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([item.outputURL ?? item.url])
                                }
                                SendToMenu(from: .video, urls: [item.outputURL ?? item.url])
                                Button("Remove") { model.remove(item.id) }.disabled(model.isRunning)
                            }
                    }
                }
                .listStyle(.inset)
                .onDeleteCommand {
                    if let id = model.selection, !model.isRunning { model.remove(id) }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in app.drop(urls, on: .video) }
        .navigationTitle("Compress Video")
        .navigationSubtitle(model.summary)
        .toolbar {
            ToolbarItemGroup {
                Button { model.add(Files.open(.movie)) } label: { Label("Add Videos", systemImage: "plus") }
                    .help("Add videos")
                Button { model.clear() } label: { Label("Clear", systemImage: "trash") }
                    .help("Remove all videos from the list")
                    .disabled(model.items.isEmpty || model.isRunning)
            }
            ToolbarItem(placement: .primaryAction) {
                if model.isRunning {
                    Button(role: .cancel) { model.cancel() } label: {
                        Label("Stop", systemImage: "stop.fill").labelStyle(.titleAndIcon)
                    }
                } else {
                    Button { model.start() } label: {
                        Label("Compress", systemImage: "bolt.fill").labelStyle(.titleAndIcon)
                    }
                    .primaryActionStyle()
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.items.isEmpty)
                }
            }
            ToolbarItem {
                SendToMenu(from: .video, urls: model.resultURLs).disabled(model.items.isEmpty)
            }
            ToolbarItem {
                Button { showInspector.toggle() } label: { Label("Settings", systemImage: "sidebar.trailing") }
                    .help("Show or hide settings")
            }
        }
        .inspector(isPresented: $showInspector) {
            Form {
                Section("Video") {
                    Picker("Codec", selection: $model.settings.codec) {
                        ForEach(VideoCodec.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Resolution", selection: $model.settings.resolution) {
                        ForEach(VideoResolution.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Frame Rate", selection: $model.settings.maxFrameRate) {
                        Text("Original").tag(0.0)
                        Text("60 fps").tag(60.0)
                        Text("30 fps").tag(30.0)
                        Text("24 fps").tag(24.0)
                    }
                    Text("Videos are only ever scaled down, never up.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Quality") {
                    Picker("Quality", selection: $model.settings.quality) {
                        ForEach(VideoQuality.allCases) { Text($0.title).tag($0) }
                    }
                    if model.settings.quality == .custom {
                        LabeledContent("Bitrate") {
                            HStack(spacing: 4) {
                                TextField("Bitrate", value: $model.settings.customBitrate, format: .number.grouping(.never))
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 70)
                                Text("kbit/s").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Audio") {
                    Toggle("Remove Audio", isOn: $model.settings.removeAudio)
                }
                OutputSection(destination: $model.destination, suffix: $model.suffix)
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 270, ideal: 300, max: 380)
        }
    }
}

struct VideoRow: View {
    let item: VideoModel.Item
    let plan: VideoPlan?

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(image: item.thumbnail, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(details).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            switch item.status {
            case .pending:
                VStack(alignment: .trailing, spacing: 2) {
                    Text(formatBytes(item.originalBytes)).monospacedDigit()
                    if let plan {
                        Text(verbatim: "→ about \(formatBytes(plan.estimatedBytes)) · \(plan.displayWidth)×\(plan.displayHeight)")
                            .font(.caption)
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(.secondary)
            case .processing(let progress):
                ProgressView(value: progress).frame(width: 140)
                Text("\(Int(progress * 100))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
            case .done:
                Text("\(formatBytes(item.originalBytes)) → \(formatBytes(item.outputBytes ?? 0))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                SavingsBadge(original: item.originalBytes, output: item.outputBytes ?? 0)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    private var details: String {
        guard let info = item.info else { return " " }
        return "\(info.width)×\(info.height) · \(formatDuration(info.duration)) · \(Int(info.frameRate.rounded())) fps"
    }
}
