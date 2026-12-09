import Foundation
import zlib

/// Writes a JSON table as an Excel workbook (.xlsx) without any third-party library.
/// An .xlsx file is a ZIP archive of a few XML files; both are produced here.
public extension JSONTools {
    static func xlsx(_ table: JSONTable, sheetName: String = "Sheet1") throws -> Data {
        guard table.rows.count + 1 <= 1_048_576 else {
            throw MediaError.failed("Too many rows for Excel: the limit is 1,048,575 plus the header")
        }
        guard table.headers.count <= 16_384 else { throw MediaError.failed("Too many columns for Excel: the limit is 16,384") }

        func xml(_ text: String) -> String {
            var out = ""
            // Excel cells hold at most 32,767 characters, and XML cannot carry most control characters.
            for scalar in text.unicodeScalars.prefix(32_767) {
                switch scalar {
                case "&": out += "&amp;"
                case "<": out += "&lt;"
                case ">": out += "&gt;"
                case "\"": out += "&quot;"
                default:
                    let v = scalar.value
                    if v >= 0x20 || v == 0x09 || v == 0x0A || v == 0x0D, v != 0xFFFE, v != 0xFFFF { out.unicodeScalars.append(scalar) }
                }
            }
            return out
        }
        func column(_ index: Int) -> String {
            var n = index + 1, name = ""
            while n > 0 {
                name = String(UnicodeScalar(UInt8(65 + (n - 1) % 26))) + name
                n = (n - 1) / 26
            }
            return name
        }
        /// Excel keeps 15 significant digits, so longer numbers (IDs, card numbers) are stored as text to stay exact.
        func fitsExcelNumber(_ raw: String) -> Bool {
            let mantissa = raw.split(whereSeparator: { $0 == "e" || $0 == "E" }).first.map(String.init) ?? raw
            let digits = mantissa.filter(\.isNumber).drop { $0 == "0" }
            guard digits.count <= 15, let value = Double(raw), value.isFinite, abs(value) < 1e300 else { return false }
            return true
        }
        func text(_ value: String, at ref: String, style: Int = 0) -> String {
            "<c r=\"\(ref)\" t=\"inlineStr\"\(style > 0 ? " s=\"\(style)\"" : "")><is><t xml:space=\"preserve\">\(xml(value))</t></is></c>"
        }

        var sheet = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        sheet += "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        // Header row stays in view while scrolling.
        sheet += "<sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews>"
        if !table.headers.isEmpty {
            sheet += "<cols>"
            for (index, header) in table.headers.enumerated() {
                let longest = table.rows.prefix(200).reduce(header.count) { max($0, index < $1.count ? $1[index].string.count : 0) }
                sheet += "<col min=\"\(index + 1)\" max=\"\(index + 1)\" width=\"\(min(60, max(8, longest + 2)))\" customWidth=\"1\"/>"
            }
            sheet += "</cols>"
        }
        sheet += "<sheetData><row r=\"1\">"
        for (index, header) in table.headers.enumerated() { sheet += text(header, at: column(index) + "1", style: 1) }
        sheet += "</row>"
        for (rowIndex, row) in table.rows.enumerated() {
            let number = rowIndex + 2
            sheet += "<row r=\"\(number)\">"
            for (index, cell) in row.enumerated() {
                let ref = column(index) + String(number)
                switch cell {
                case .empty: break
                case .text(let value):
                    if !value.isEmpty { sheet += text(value, at: ref) }
                case .number(let raw): sheet += fitsExcelNumber(raw) ? "<c r=\"\(ref)\"><v>\(raw)</v></c>" : text(raw, at: ref)
                // Written as the words, not Excel's boolean type: Apple's spreadsheet reader shows boolean cells as blank.
                case .bool(let flag): sheet += text(flag ? "true" : "false", at: ref)
                }
            }
            sheet += "</row>"
        }
        sheet += "</sheetData></worksheet>"

        // Sheet names: at most 31 characters, none of : \ / ? * [ ]
        var name = String(sheetName.filter { !":\\/?*[]".contains($0) }.prefix(31)).trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "Sheet1" }

        let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        let ns = "http://schemas.openxmlformats.org"
        let contentTypes = header + "<Types xmlns=\"\(ns)/package/2006/content-types\">"
            + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
            + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            + "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
            + "<Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
            + "<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
            + "</Types>"
        let rootRels = header + "<Relationships xmlns=\"\(ns)/package/2006/relationships\">"
            + "<Relationship Id=\"rId1\" Type=\"\(ns)/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/>"
            + "</Relationships>"
        let workbook = header + "<workbook xmlns=\"\(ns)/spreadsheetml/2006/main\" xmlns:r=\"\(ns)/officeDocument/2006/relationships\">"
            + "<sheets><sheet name=\"\(xml(name))\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"
        let workbookRels = header + "<Relationships xmlns=\"\(ns)/package/2006/relationships\">"
            + "<Relationship Id=\"rId1\" Type=\"\(ns)/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/>"
            + "<Relationship Id=\"rId2\" Type=\"\(ns)/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
            + "</Relationships>"
        // Style 0 is plain, style 1 is the bold header.
        let styles = header + "<styleSheet xmlns=\"\(ns)/spreadsheetml/2006/main\">"
            + "<fonts count=\"2\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font><font><b/><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
            + "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills>"
            + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"
            + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
            + "<cellXfs count=\"2\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/>"
            + "<xf numFmtId=\"0\" fontId=\"1\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyFont=\"1\"/></cellXfs>"
            + "</styleSheet>"

        return ZipWriter.archive([
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rootRels.utf8)),
            ("xl/workbook.xml", Data(workbook.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(workbookRels.utf8)),
            ("xl/styles.xml", Data(styles.utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheet.utf8)),
        ])
    }
}

/// A minimal ZIP writer: deflate-compressed entries, no encryption, no ZIP64.
enum ZipWriter {
    static func archive(_ files: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var directory = Data()
        func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)] }
        func le32(_ value: Int) -> [UInt8] { le16(value & 0xFFFF) + le16((value >> 16) & 0xFFFF) }
        let date = le16(((2026 - 1980) << 9) | (1 << 5) | 1), time = le16(0)

        for file in files {
            let raw = [UInt8](file.data)
            let checksum = Int(crc32(0, raw, uInt(raw.count)))
            // zlib wraps the compressed stream in a 2-byte header and 4-byte trailer; ZIP wants it bare.
            var body = raw, method = 0
            var length = compressBound(uLong(raw.count))
            var packed = [UInt8](repeating: 0, count: Int(length))
            if !raw.isEmpty, compress2(&packed, &length, raw, uLong(raw.count), 6) == Z_OK, length > 6, Int(length) - 6 < raw.count {
                body = Array(packed[2..<(Int(length) - 4)])
                method = 8
            }
            let name = Array(file.name.utf8)
            let common = le16(20) + le16(0x0800) + le16(method) + time + date + le32(checksum) + le32(body.count) + le32(raw.count)
                + le16(name.count) + le16(0)
            let offset = out.count
            out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04] + common + name)
            out.append(contentsOf: body)
            directory.append(contentsOf: [0x50, 0x4B, 0x01, 0x02] + le16(20) + common + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + name)
        }
        let start = out.count
        out.append(directory)
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06] + le16(0) + le16(0) + le16(files.count) + le16(files.count)
            + le32(directory.count) + le32(start) + le16(0))
        return out
    }
}
