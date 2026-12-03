import Foundation
import Quartz

/// How a PDF is protected.
public enum PDFProtection: Equatable, Sendable {
    /// Not protected at all. (Not called `none`: that would be confused with "no value" in an optional.)
    case unprotected
    /// Needs a password before it can even be opened.
    case locked
    /// Opens freely, but a permissions (owner) password restricts printing, copying or editing.
    case restricted
}

/// Saves an unprotected copy of a password-protected PDF. A password the PDF
/// accepts is always required: this removes protection for someone who has the
/// password, it does not break it.
public enum PDFUnlocker {
    public static func protection(of url: URL) -> PDFProtection? {
        guard let document = PDFDocument(url: url) else { return nil }
        if document.isLocked { return .locked }
        return document.isEncrypted ? .restricted : .unprotected
    }

    /// Opens the document with rights to remove its protection, or throws.
    static func authorised(_ url: URL, password: String) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else { throw MediaError.cannotRead(url.lastPathComponent) }
        guard document.isEncrypted else { throw MediaError.failed("This PDF is not protected") }
        guard !password.isEmpty else { throw MediaError.failed("Password required") }
        if document.isLocked {
            // Either the open password or the permissions password opens a locked PDF.
            guard document.unlock(withPassword: password) else { throw MediaError.failed("Wrong password") }
        } else {
            // Already readable: only the permissions password may lift the restrictions.
            // `unlock` reports success here even for a wrong password, so check the rights it granted.
            _ = document.unlock(withPassword: password)
            guard document.permissionsStatus == .owner else { throw MediaError.failed("Wrong permissions password") }
        }
        return document
    }

    /// Whether this password is enough to unlock the PDF.
    public static func accepts(url: URL, password: String) -> Bool {
        (try? authorised(url, password: password)) != nil
    }

    /// Writes an unprotected copy. Pages are copied as they are (nothing is recompressed),
    /// so text, links and quality are unchanged. Returns the page count.
    @discardableResult
    public static func unlock(input: URL, output: URL, password: String) throws -> Int {
        let document = try authorised(input, password: password)
        // Saving the opened document again would keep its encryption, so the pages
        // are moved into a new, unprotected document instead.
        let copy = PDFDocument()
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index)?.copy() as? PDFPage else {
                throw MediaError.failed("Could not copy page \(index + 1)")
            }
            copy.insert(page, at: copy.pageCount)
        }
        guard copy.pageCount > 0 else { throw MediaError.failed("This PDF has no pages") }
        copy.documentAttributes = document.documentAttributes

        let draft = FileManager.default.temporaryDirectory.appendingPathComponent("loka-unlock-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: draft) }
        guard copy.write(to: draft) else { throw MediaError.cannotEncode("PDF") }
        // Make sure the result really is unprotected before handing it over.
        guard let check = PDFDocument(url: draft), !check.isEncrypted, check.pageCount == document.pageCount else {
            throw MediaError.failed("Could not remove the protection from this PDF")
        }
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: draft, to: output)
        return check.pageCount
    }
}
