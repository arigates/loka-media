import AppKit
import AVFoundation
import MediaCore
import SwiftUI

/// Queue for the Convert Format tool: images and videos in one list.
@MainActor
final class ConvertModel: ObservableObject {
    struct Item: Identifiable {
        enum Status: Equatable {
            case pending
            /// `nil` progress means indeterminate (images).
            case processing(Double?)
            case done(String)
            case skipped(String)
            case failed(String)
        }

        let id = UUID()
        let url: URL
        let isVideo: Bool
        var thumbnail: NSImage?
        var originalBytes: Int
        var outputBytes: Int?
        var outputURL: URL?
        var status: Status = .pending
    }

    @Published var items: [Item] = []
    @Published var imageFormat: ImageFormat = .jpeg
    @Published var quality: Double = 0.9
    @Published var keepMetadata = true
    @Published var container: VideoContainer = .mp4
    @Published var destination = Destination.sameFolder
    @Published var suffix = ""
    @Published var selection: UUID?
    @Published private(set) var isRunning = false
    private var task: Task<Void, Never>?

    static let imageFormats: [ImageFormat] = [.jpeg, .png, .heic, .webp]

    var summary: String {
        guard !items.isEmpty else { return "" }
        let images = items.filter { !$0.isVideo }.count, videos = items.count - images
        var parts: [String] = []
        if images > 0 { parts.append("\(images) image\(images == 1 ? "" : "s")") }
        if videos > 0 { parts.append("\(videos) video\(videos == 1 ? "" : "s")") }
        let converted = items.filter { if case .done = $0.status { return true } else { return false } }.count
        if converted > 0 { parts.append("\(converted) converted") }
        return parts.joined(separator: " · ")
    }

    func targetExtension(for item: Item) -> String {
        item.isVideo ? container.fileExtension : imageFormat.fileExtension
    }

    /// Converting a file to the format it already has would only cost quality, so those are skipped.
    func isAlreadyTarget(_ item: Item) -> Bool {
        item.isVideo
            ? item.url.pathExtension.lowercased() == container.fileExtension
            : Files.conforms(item.url, to: imageFormat.utType)
    }

    func add(_ urls: [URL]) {
        let known = Set(items.map(\.url))
        let images = Files.expand(urls, conformingTo: .image).map { ($0, false) }
        let videos = Files.expand(urls, conformingTo: .movie).map { ($0, true) }
        for (url, isVideo) in images + videos where !known.contains(url) {
            let item = Item(url: url, isVideo: isVideo, originalBytes: Files.size(of: url))
            items.append(item)
            let id = item.id
            Task {
                let frame: CGImage?
                if isVideo {
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 160, height: 160)
                    frame = try? await generator.image(at: .zero).image
                } else {
                    frame = await Task.detached(priority: .utility) { ImageEngine.loadImage(url: url, maxPixel: 128) }.value
                }
                guard let frame, let index = items.firstIndex(where: { $0.id == id }) else { return }
                items[index].thumbnail = NSImage(cgImage: frame, size: .zero)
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

    func cancel() {
        task?.cancel()
    }

    func start() {
        guard !isRunning, !items.isEmpty else { return }
        isRunning = true
        let destination = destination, suffix = suffix, container = container
        var settings = ImageSettings()
        settings.format = imageFormat
        settings.quality = quality
        settings.pngLossy = false // conversion should not reduce colours
        settings.keepMetadata = keepMetadata

        typealias Job = (id: UUID, url: URL, previous: URL?)
        var imageJobs: [Job] = [], videoJobs: [Job] = []
        for index in items.indices {
            let item = items[index]
            if isAlreadyTarget(item) {
                items[index].status = .skipped("Already \(targetExtension(for: item).uppercased())")
                continue
            }
            items[index].status = .processing(item.isVideo ? 0 : nil)
            if item.isVideo { videoJobs.append((item.id, item.url, item.outputURL)) } else { imageJobs.append((item.id, item.url, item.outputURL)) }
        }

        task = Task {
            // Images: several at once.
            let limit = max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
            await withTaskGroup(of: (UUID, Result<(URL, Int), Error>).self) { group in
                var iterator = imageJobs.makeIterator()
                func enqueue() {
                    guard !Task.isCancelled, let job = iterator.next() else { return }
                    group.addTask {
                        (job.id, Result {
                            let output = try ImageEngine.process(url: job.url, settings: settings)
                            let target = Files.outputURL(for: job.url, destination: destination, suffix: suffix,
                                                         ext: output.fileExtension, previous: job.previous)
                            try output.data.write(to: target, options: .atomic)
                            return (target, output.data.count)
                        })
                    }
                }
                for _ in 0..<limit { enqueue() }
                for await (id, result) in group {
                    if let index = items.firstIndex(where: { $0.id == id }) {
                        switch result {
                        case .success(let (url, bytes)):
                            items[index].outputURL = url
                            items[index].outputBytes = bytes
                            items[index].status = .done("Converted")
                        case .failure(let error):
                            items[index].status = .failed(error.localizedDescription)
                        }
                    }
                    enqueue()
                }
            }

            // Videos: one at a time.
            for job in videoJobs {
                guard !Task.isCancelled, items.contains(where: { $0.id == job.id }) else { break }
                let output = Files.outputURL(for: job.url, destination: destination, suffix: suffix,
                                             ext: container.fileExtension, previous: job.previous)
                var status: Item.Status
                do {
                    let copied = try await VideoCompressor.convert(input: job.url, output: output, container: container) { progress in
                        Task { @MainActor [weak self] in self?.setProgress(job.id, progress) }
                    }
                    status = .done(copied ? "Copied without re-encoding" : "Re-encoded")
                } catch is CancellationError {
                    status = .pending
                } catch {
                    status = .failed(error.localizedDescription)
                }
                guard let index = items.firstIndex(where: { $0.id == job.id }) else { continue }
                items[index].status = status
                if case .done = status {
                    items[index].outputURL = output
                    items[index].outputBytes = Files.size(of: output)
                }
            }

            // Anything still marked as in progress was cancelled before it started.
            for index in items.indices {
                if case .processing = items[index].status { items[index].status = .pending }
            }
            isRunning = false
        }
    }

    private func setProgress(_ id: UUID, _ progress: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              case .processing(let current) = items[index].status, progress > (current ?? 0)
        else { return }
        items[index].status = .processing(progress)
    }
}
