import AppKit
import MediaCore
import SwiftUI

@MainActor
final class PDFImagesModel: ObservableObject {
    struct Item: Identifiable {
        enum Status: Equatable {
            case pending, locked
            case processing(Double)
            case done(Int)
            case failed(String)
        }

        let id = UUID()
        let url: URL
        var thumbnail: NSImage?
        var pages: Int?
        /// Kept in memory for this session only; never written to disk or settings.
        var password: String?
        var wrongPassword = false
        var outputURLs: [URL] = []
        var status: Status = .pending
    }

    @Published var items: [Item] = []
    @Published var settings = PDFImageSettings()
    @Published var groupInFolder = true
    @Published var destination = Destination.sameFolder
    @Published var suffix = ""
    @Published var selection: UUID?
    @Published private(set) var isRunning = false
    private var worker: Task<Void, Never>?

    var summary: String {
        guard !items.isEmpty else { return "" }
        var parts = ["\(items.count) PDF\(items.count == 1 ? "" : "s")"]
        let locked = items.filter { $0.status == .locked }.count
        if locked > 0 { parts.append("\(locked) locked") }
        let images = items.reduce(0) { $0 + $1.outputURLs.count }
        if images > 0 { parts.append("\(images) image\(images == 1 ? "" : "s") exported") }
        return parts.joined(separator: " · ")
    }

    /// Every exported picture, for passing on to another tool.
    var resultURLs: [URL] { items.flatMap(\.outputURLs) }

    var hasLockedItems: Bool { items.contains { $0.status == .locked } }

    func add(_ urls: [URL]) {
        let known = Set(items.map(\.url))
        for url in Files.expand(urls, conformingTo: .pdf) where !known.contains(url) {
            let item = Item(url: url)
            items.append(item)
            inspect(item.id, url: url, password: nil)
        }
    }

    /// Reads page count and thumbnail, or marks the item as locked.
    private func inspect(_ id: UUID, url: URL, password: String?) {
        Task {
            let (info, page) = await Task.detached(priority: .utility) {
                (PDFImages.info(url: url, password: password), PDFImages.thumbnail(url: url, password: password, maxPixel: 128))
            }.value
            guard let index = items.firstIndex(where: { $0.id == id }) else { return }
            guard let info else {
                items[index].status = .failed("Could not open this PDF")
                return
            }
            if info.isLocked {
                items[index].status = .locked
                items[index].wrongPassword = password != nil
            } else {
                items[index].pages = info.pageCount
                items[index].password = password
                items[index].wrongPassword = false
                if let page { items[index].thumbnail = NSImage(cgImage: page, size: .zero) }
                if items[index].status == .locked { items[index].status = .pending }
            }
        }
    }

    /// Tries a password on one locked PDF, and on any other locked ones too,
    /// since a batch often shares a password.
    func unlock(_ id: UUID, password: String) {
        guard !password.isEmpty else { return }
        for item in items where item.status == .locked {
            if item.id == id {
                inspect(item.id, url: item.url, password: password)
            } else if PDFImages.info(url: item.url, password: password)?.isLocked == false {
                inspect(item.id, url: item.url, password: password)
            }
        }
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    func clear() {
        items.removeAll()
    }

    func cancel() {
        worker?.cancel()
    }

    func start() {
        guard !isRunning, !items.isEmpty else { return }
        isRunning = true
        let settings = settings, destination = destination, suffix = suffix, groupInFolder = groupInFolder
        let jobs = items.filter { $0.status != .locked && $0.pages != nil }
            .map { (id: $0.id, url: $0.url, password: $0.password, pages: $0.pages ?? 1) }
        for job in jobs {
            if let index = items.firstIndex(where: { $0.id == job.id }) { items[index].status = .processing(0) }
        }

        worker = Task {
            for job in jobs {
                guard !Task.isCancelled, items.contains(where: { $0.id == job.id }) else { break }
                let base = job.url.deletingPathExtension().lastPathComponent + suffix
                var folder: URL
                switch destination {
                case .sameFolder: folder = Files.outputFolder(for: job.url)
                case .folder(let chosen): folder = chosen
                }
                // Many pages make many files: keep them together unless asked not to.
                if groupInFolder, job.pages > 1 { folder = Files.uniqueFolder(named: base, in: folder) }
                let target = folder
                let id = job.id
                let task = Task.detached(priority: .userInitiated) {
                    Result {
                        try PDFImages.export(input: job.url, to: target, baseName: base, settings: settings, password: job.password,
                                             progress: { value in Task { @MainActor [weak self] in self?.setProgress(id, value) } },
                                             isCancelled: { Task.isCancelled })
                    }
                }
                let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                guard let index = items.firstIndex(where: { $0.id == job.id }) else { continue }
                switch result {
                case .success(let files):
                    items[index].outputURLs = files
                    items[index].status = files.isEmpty ? .pending : .done(files.count)
                case .failure(let error):
                    items[index].status = .failed(error.localizedDescription)
                }
            }
            for index in items.indices {
                if case .processing = items[index].status { items[index].status = .pending }
            }
            isRunning = false
        }
    }

    private func setProgress(_ id: UUID, _ value: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }), case .processing(let current) = items[index].status, value > current
        else { return }
        items[index].status = .processing(value)
    }
}
