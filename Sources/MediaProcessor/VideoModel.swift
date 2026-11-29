import AppKit
import AVFoundation
import MediaCore
import SwiftUI

@MainActor
final class VideoModel: ObservableObject {
    struct Item: Identifiable {
        enum Status: Equatable {
            case pending, done
            case processing(Double)
            case failed(String)
        }

        let id = UUID()
        let url: URL
        var thumbnail: NSImage?
        var info: VideoInfo?
        var originalBytes: Int
        var outputBytes: Int?
        var outputURL: URL?
        var status: Status = .pending
    }

    @Published var items: [Item] = []
    @Published var settings = VideoSettings()
    @Published var destination = Destination.sameFolder
    @Published var suffix = "-compressed"
    @Published var selection: UUID?
    @Published private(set) var isRunning = false
    private var task: Task<Void, Never>?

    var summary: String {
        guard !items.isEmpty else { return "" }
        let count = "\(items.count) video\(items.count == 1 ? "" : "s")"
        let done = items.filter { $0.outputBytes != nil }
        guard !done.isEmpty else { return "\(count) · \(formatBytes(items.reduce(0) { $0 + $1.originalBytes }))" }
        let before = done.reduce(0) { $0 + $1.originalBytes }
        let after = done.reduce(0) { $0 + ($1.outputBytes ?? 0) }
        let percent = before > 0 ? Int((1 - Double(after) / Double(before)) * 100) : 0
        return "\(count) · \(formatBytes(before)) → \(formatBytes(after)) · saved \(max(0, percent))%"
    }

    func add(_ urls: [URL]) {
        let known = Set(items.map(\.url))
        for url in Files.expand(urls, conformingTo: .movie) where !known.contains(url) {
            let item = Item(url: url, originalBytes: Files.size(of: url))
            items.append(item)
            let id = item.id
            Task {
                let info = try? await VideoCompressor.info(url: url)
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 160, height: 160)
                let frame = try? await generator.image(at: .zero).image
                guard let index = items.firstIndex(where: { $0.id == id }) else { return }
                items[index].info = info
                if let frame { items[index].thumbnail = NSImage(cgImage: frame, size: .zero) }
                if info == nil { items[index].status = .failed("Unsupported video") }
            }
        }
    }

    /// What to pass on to another tool: the processed file where there is one, otherwise the original.
    var resultURLs: [URL] { items.map { $0.outputURL ?? $0.url } }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    func clear() {
        items.removeAll()
    }

    func plan(for item: Item) -> VideoPlan? {
        item.info.map { VideoCompressor.plan(for: $0, settings: settings) }
    }

    /// Videos are encoded one at a time: the hardware encoder is already saturated by a single job.
    func start() {
        guard !isRunning, !items.isEmpty else { return }
        isRunning = true
        let settings = settings, destination = destination, suffix = suffix
        let ids = items.filter { $0.info != nil }.map(\.id)

        task = Task {
            for id in ids {
                guard !Task.isCancelled, let index = items.firstIndex(where: { $0.id == id }) else { break }
                let item = items[index]
                let output = Files.outputURL(for: item.url, destination: destination, suffix: suffix,
                                             ext: "mp4", previous: item.outputURL)
                items[index].status = .processing(0)
                var result: Item.Status = .done
                do {
                    try await VideoCompressor.compress(input: item.url, output: output, settings: settings) { progress in
                        Task { @MainActor [weak self] in self?.setProgress(id, progress) }
                    }
                } catch is CancellationError {
                    result = .pending
                } catch {
                    result = .failed(error.localizedDescription)
                }
                guard let index = items.firstIndex(where: { $0.id == id }) else { continue }
                items[index].status = result
                if result == .done {
                    items[index].outputURL = output
                    items[index].outputBytes = Files.size(of: output)
                }
            }
            isRunning = false
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func setProgress(_ id: UUID, _ progress: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              case .processing(let current) = items[index].status, progress > current
        else { return }
        items[index].status = .processing(progress)
    }
}
