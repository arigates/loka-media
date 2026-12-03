import AppKit
import MediaCore
import SwiftUI

@MainActor
final class UnlockPDFModel: ObservableObject {
    struct Item: Identifiable {
        enum Status: Equatable {
            case checking
            /// Waiting for a password the PDF accepts.
            case needsPassword
            /// Password accepted; an unprotected copy can be saved.
            case ready
            case notProtected
            case processing
            case done
            case failed(String)
        }

        let id = UUID()
        let url: URL
        var thumbnail: NSImage?
        var protection: PDFProtection?
        /// Kept in memory for this session only; never written to disk or settings.
        var password: String?
        var wrongPassword = false
        var outputURL: URL?
        var status: Status = .checking
    }

    @Published var items: [Item] = []
    @Published var destination = Destination.sameFolder
    @Published var suffix = "-unlocked"
    @Published var selection: UUID?
    @Published private(set) var isRunning = false

    var summary: String {
        guard !items.isEmpty else { return "" }
        var parts = ["\(items.count) PDF\(items.count == 1 ? "" : "s")"]
        let waiting = items.filter { $0.status == .needsPassword }.count
        let ready = items.filter { $0.status == .ready }.count
        let done = items.filter { $0.status == .done }.count
        if waiting > 0 { parts.append("\(waiting) need a password") }
        if ready > 0 { parts.append("\(ready) ready") }
        if done > 0 { parts.append("\(done) unlocked") }
        return parts.joined(separator: " · ")
    }

    var readyCount: Int { items.filter { $0.status == .ready }.count }

    func add(_ urls: [URL]) {
        let known = Set(items.map(\.url))
        for url in Files.expand(urls, conformingTo: .pdf) where !known.contains(url) {
            let item = Item(url: url)
            items.append(item)
            let id = item.id
            Task {
                let (protection, page) = await Task.detached(priority: .utility) {
                    (PDFUnlocker.protection(of: url), PDFImages.thumbnail(url: url, maxPixel: 128))
                }.value
                guard let index = items.firstIndex(where: { $0.id == id }) else { return }
                items[index].protection = protection
                if let page { items[index].thumbnail = NSImage(cgImage: page, size: .zero) }
                switch protection {
                case nil: items[index].status = .failed("Could not open this PDF")
                case .unprotected: items[index].status = .notProtected
                default: items[index].status = .needsPassword
                }
            }
        }
    }

    /// Tries a password on one PDF, and quietly on the others still waiting,
    /// since a batch often shares a password.
    func tryPassword(_ password: String, for id: UUID) {
        guard !password.isEmpty else { return }
        for index in items.indices where items[index].status == .needsPassword {
            let accepted = PDFUnlocker.accepts(url: items[index].url, password: password)
            if accepted {
                items[index].password = password
                items[index].wrongPassword = false
                items[index].status = .ready
                if items[index].thumbnail == nil,
                   let page = PDFImages.thumbnail(url: items[index].url, password: password, maxPixel: 128) {
                    items[index].thumbnail = NSImage(cgImage: page, size: .zero)
                }
            } else if items[index].id == id {
                items[index].wrongPassword = true
            }
        }
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    func clear() {
        items.removeAll()
    }

    func start() {
        guard !isRunning else { return }
        let jobs = items.filter { $0.status == .ready }
            .compactMap { item in item.password.map { (id: item.id, url: item.url, password: $0, previous: item.outputURL) } }
        guard !jobs.isEmpty else { return }
        isRunning = true
        let destination = destination, suffix = suffix
        for job in jobs {
            if let index = items.firstIndex(where: { $0.id == job.id }) { items[index].status = .processing }
        }

        Task {
            for job in jobs {
                guard items.contains(where: { $0.id == job.id }) else { continue }
                let target = Files.outputURL(for: job.url, destination: destination, suffix: suffix, ext: "pdf", previous: job.previous)
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try PDFUnlocker.unlock(input: job.url, output: target, password: job.password) }
                }.value
                guard let index = items.firstIndex(where: { $0.id == job.id }) else { continue }
                switch result {
                case .success:
                    items[index].outputURL = target
                    items[index].status = .done
                case .failure(let error):
                    items[index].status = .failed(error.localizedDescription)
                }
            }
            isRunning = false
        }
    }
}
