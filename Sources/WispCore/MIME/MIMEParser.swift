import CoreFoundation
import Foundation

public struct ParsedAttachment: Sendable, Equatable, Hashable {
    public var partId: String
    public var filename: String
    public var mimeType: String
    public var sizeBytes: Int64
    public var contentId: String?
    public var data: Data?

    public init(
        partId: String,
        filename: String,
        mimeType: String,
        sizeBytes: Int64,
        contentId: String? = nil,
        data: Data? = nil
    ) {
        self.partId = partId
        self.filename = filename
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.contentId = contentId
        self.data = data
    }
}

public struct ParsedBody: Sendable, Equatable, Hashable {
    public var plain: String?
    public var html: String?
    public var attachments: [ParsedAttachment]

    public init(
        plain: String? = nil,
        html: String? = nil,
        attachments: [ParsedAttachment] = []
    ) {
        self.plain = plain
        self.html = html
        self.attachments = attachments
    }
}

public enum MIMEParser {
    public static func parse(_ rawMessage: Data) -> ParsedBody {
        var result = ParsedBody()
        parseEntity(rawMessage, partId: nil, into: &result)
        return result
    }

    public static func decodePartData(_ data: Data, transferEncoding: String?) -> Data {
        let encoding = transferEncoding?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "7bit"
        switch encoding {
        case "base64":
            return decodeBase64(data)
        case "quoted-printable":
            return decodeQuotedPrintable(data, isHeaderQEncoding: false)
        case "7bit", "8bit", "binary", "":
            return data
        default:
            return data
        }
    }

    public static func decodePartText(_ data: Data, transferEncoding: String?, charset: String?) -> String {
        let decoded = decodePartData(data, transferEncoding: transferEncoding)
        return decodeText(decoded, charset: charset)
    }

    public static func decodeText(_ data: Data, charset: String?) -> String {
        if let encoding = stringEncoding(for: charset), let str = String(data: data, encoding: encoding) {
            return str
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let win1252 = String(data: data, encoding: .windowsCP1252) {
            return win1252
        }
        if let latin1 = String(data: data, encoding: .isoLatin1) {
            return latin1
        }
        return String(decoding: data, as: UTF8.self)
    }

    public static func decodeHeaderValue(_ raw: String) -> String {
        let unfolded = unfoldHeaderValue(raw)
        return decodeRFC2047(unfolded)
    }

    public static func makeSnippet(plain: String?, html: String?, maxLength: Int = 140) -> String {
        guard maxLength > 0 else { return "" }
        let source: String
        if let plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            source = plain
        } else if let html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            source = stripHTML(html)
        } else {
            return ""
        }

        let collapsed = source
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        if collapsed.count <= maxLength {
            return collapsed
        }
        let endIndex = collapsed.index(collapsed.startIndex, offsetBy: maxLength)
        return String(collapsed[..<endIndex]).trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Entity Parsing

    private static func parseEntity(_ raw: Data, partId: String?, into result: inout ParsedBody) {
        let (headers, bodyData) = splitHeadersAndBody(raw)
        let contentType = parseParameterizedHeader(headers["content-type"] ?? "text/plain; charset=us-ascii")
        let mimeType = contentType.value.lowercased()
        let transferEncoding = headers["content-transfer-encoding"]

        if mimeType.hasPrefix("multipart/"), let boundary = contentType.parameters["boundary"], !boundary.isEmpty {
            let parts = splitMultipartBody(bodyData, boundary: boundary)
            for (index, partData) in parts.enumerated() {
                let childNumber = "\(index + 1)"
                let childPartId = partId.map { "\($0).\(childNumber)" } ?? childNumber
                parseEntity(partData, partId: childPartId, into: &result)
            }
            return
        }

        let effectivePartId = partId ?? "1"
        let dispositionHeader = headers["content-disposition"].map(parseParameterizedHeader)
        let disposition = dispositionHeader?.value.lowercased()
        let filename = extractFilename(disposition: dispositionHeader, contentType: contentType)
        let contentId = headers["content-id"].map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        }

        let isAttachment = disposition == "attachment"
            || (mimeType != "text/plain" && mimeType != "text/html")
            || (filename != nil && disposition != "inline")

        if isAttachment {
            let decoded = decodePartData(bodyData, transferEncoding: transferEncoding)
            let resolvedFilename = filename ?? defaultFilename(for: mimeType, partId: effectivePartId)
            result.attachments.append(
                ParsedAttachment(
                    partId: effectivePartId,
                    filename: resolvedFilename,
                    mimeType: mimeType,
                    sizeBytes: Int64(decoded.count),
                    contentId: contentId?.isEmpty == true ? nil : contentId,
                    data: decoded
                )
            )
            return
        }

        let charset = contentType.parameters["charset"]
        let text = decodePartText(bodyData, transferEncoding: transferEncoding, charset: charset)

        if mimeType == "text/plain" {
            if let existing = result.plain, !existing.isEmpty {
                result.plain = existing + "\n" + text
            } else {
                result.plain = text
            }
        } else if mimeType == "text/html" {
            if let existing = result.html, !existing.isEmpty {
                result.html = existing + "\n" + text
            } else {
                result.html = text
            }
        }
    }

    // MARK: - Header & Body Splitting

    private static func splitHeadersAndBody(_ data: Data) -> ([String: String], Data) {
        // A leading empty line means the entity has no headers; keep the full body intact.
        if data.starts(with: [0x0D, 0x0A]) {
            return ([:], Data(data.dropFirst(2)))
        }
        if data.starts(with: [0x0A]) {
            return ([:], Data(data.dropFirst(1)))
        }

        let crlfcrlf = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let lflf = Data([0x0A, 0x0A])

        let headerData: Data
        let bodyData: Data

        if let crlfRange = data.range(of: crlfcrlf),
           let lfRange = data.range(of: lflf) {
            if crlfRange.lowerBound <= lfRange.lowerBound {
                headerData = data[..<crlfRange.lowerBound]
                bodyData = data[crlfRange.upperBound...]
            } else {
                headerData = data[..<lfRange.lowerBound]
                bodyData = data[lfRange.upperBound...]
            }
        } else if let crlfRange = data.range(of: crlfcrlf) {
            headerData = data[..<crlfRange.lowerBound]
            bodyData = data[crlfRange.upperBound...]
        } else if let lfRange = data.range(of: lflf) {
            headerData = data[..<lfRange.lowerBound]
            bodyData = data[lfRange.upperBound...]
        } else {
            headerData = Data()
            bodyData = data
        }

        let headerString = String(data: headerData, encoding: .utf8)
            ?? String(data: headerData, encoding: .isoLatin1)
            ?? ""
        let headers = parseHeaders(headerString)
        return (headers, Data(bodyData))
    }

    static func parseHeaders(_ rawHeaders: String) -> [String: String] {
        var unfoldedLines: [String] = []
        let normalized = rawHeaders.replacingOccurrences(of: "\r\n", with: "\n")
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            if let first = line.first, first == " " || first == "\t" {
                if !unfoldedLines.isEmpty {
                    let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
                    unfoldedLines[unfoldedLines.count - 1] += " " + trimmed
                }
            } else {
                unfoldedLines.append(String(line))
            }
        }

        var result: [String: String] = [:]
        for line in unfoldedLines {
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let name = line[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, result[name] == nil {
                result[name] = value
            }
        }
        return result
    }

    private static func unfoldHeaderValue(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var result = ""
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        for (idx, line) in lines.enumerated() {
            if idx == 0 {
                result.append(String(line))
            } else {
                let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
                result.append(" ")
                result.append(contentsOf: trimmed)
            }
        }
        return result
    }

    // MARK: - Multipart Splitting

    private static func splitMultipartBody(_ body: Data, boundary: String) -> [Data] {
        let delimiter = Data("--\(boundary)".utf8)
        var parts: [Data] = []
        var searchStart = body.startIndex

        guard let firstBoundary = findBoundary(in: body, delimiter: delimiter, from: searchStart) else {
            return parts
        }

        if isClosingBoundary(body, after: firstBoundary.upperBound) {
            return parts
        }
        searchStart = skipBoundaryLineEnding(body, after: firstBoundary.upperBound)

        while searchStart < body.endIndex {
            guard let nextBoundary = findBoundary(in: body, delimiter: delimiter, from: searchStart) else {
                break
            }

            // Strip the preceding CRLF or LF that belongs to the boundary delimiter per RFC 2046
            var partEnd = nextBoundary.lowerBound
            if partEnd >= body.index(searchStart, offsetBy: 2, limitedBy: body.endIndex) ?? body.endIndex,
               body[body.index(partEnd, offsetBy: -2)] == 0x0D,
               body[body.index(partEnd, offsetBy: -1)] == 0x0A {
                partEnd = body.index(partEnd, offsetBy: -2)
            } else if partEnd > searchStart, body[body.index(before: partEnd)] == 0x0A {
                partEnd = body.index(before: partEnd)
            }

            parts.append(Data(body[searchStart..<partEnd]))

            if isClosingBoundary(body, after: nextBoundary.upperBound) {
                break
            }
            searchStart = skipBoundaryLineEnding(body, after: nextBoundary.upperBound)
        }

        return parts
    }

    private static func findBoundary(in data: Data, delimiter: Data, from start: Data.Index) -> Range<Data.Index>? {
        var cursor = start
        while cursor < data.endIndex, let range = data.range(of: delimiter, in: cursor..<data.endIndex) {
            let atLineStart = range.lowerBound == data.startIndex
                || data[data.index(before: range.lowerBound)] == 0x0A
            if atLineStart {
                // Ensure the boundary token is followed by "--", optional whitespace + line break, or EOF
                let after = range.upperBound
                if after == data.endIndex
                    || isClosingBoundary(data, after: after)
                    || isBoundaryLineTail(data, from: after) {
                    return range
                }
            }
            cursor = range.upperBound
        }
        return nil
    }

    private static func isClosingBoundary(_ data: Data, after index: Data.Index) -> Bool {
        guard index < data.endIndex else { return false }
        let second = data.index(after: index)
        guard second < data.endIndex else { return false }
        return data[index] == 0x2D && data[second] == 0x2D // "--"
    }

    private static func isBoundaryLineTail(_ data: Data, from index: Data.Index) -> Bool {
        var cursor = index
        while cursor < data.endIndex {
            let byte = data[cursor]
            if byte == 0x20 || byte == 0x09 {
                cursor = data.index(after: cursor)
            } else if byte == 0x0D || byte == 0x0A {
                return true
            } else {
                return false
            }
        }
        return true
    }

    private static func skipBoundaryLineEnding(_ data: Data, after index: Data.Index) -> Data.Index {
        var cursor = index
        while cursor < data.endIndex {
            let byte = data[cursor]
            if byte == 0x0A {
                return data.index(after: cursor)
            }
            cursor = data.index(after: cursor)
        }
        return data.endIndex
    }

    // MARK: - Parameterized Headers (Content-Type / Content-Disposition / RFC 2231)

    private struct ParameterizedHeader {
        let value: String
        let parameters: [String: String]
    }

    private static func parseParameterizedHeader(_ raw: String) -> ParameterizedHeader {
        let segments = splitHeaderParameters(raw)
        let mainValue = (segments.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var rawParams: [String: String] = [:]
        for segment in segments.dropFirst() {
            guard let eqIndex = segment.firstIndex(of: "=") else { continue }
            let key = segment[..<eqIndex].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rawVal = segment[segment.index(after: eqIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            rawParams[key] = unquote(rawVal)
        }

        let resolved = resolveRFC2231Parameters(rawParams)
        return ParameterizedHeader(value: mainValue, parameters: resolved)
    }

    private static func splitHeaderParameters(_ input: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false

        for ch in input {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" && inQuotes {
                current.append(ch)
                escaped = true
            } else if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == ";" && !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        parts.append(current)
        return parts
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, value.first == "\"", value.last == "\"" else {
            return value
        }
        let inner = value.dropFirst().dropLast()
        var out = ""
        var escaped = false
        for ch in inner {
            if escaped {
                out.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private static func resolveRFC2231Parameters(_ rawParams: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        var continuations: [String: [(index: Int, value: String, encoded: Bool)]] = [:]

        for (key, value) in rawParams {
            if let starIndex = key.firstIndex(of: "*") {
                let baseName = String(key[..<starIndex])
                let suffix = String(key[key.index(after: starIndex)...])
                if suffix.isEmpty {
                    // Single RFC 2231 extended parameter: e.g., filename*=UTF-8''foo%20bar.pdf
                    result[baseName] = decodeRFC2231Value(value)
                } else {
                    let isEncoded = suffix.hasSuffix("*")
                    let indexStr = isEncoded ? String(suffix.dropLast()) : suffix
                    if let idx = Int(indexStr) {
                        continuations[baseName, default: []].append((idx, value, isEncoded))
                    }
                }
            } else if result[key] == nil {
                result[key] = decodeRFC2047(value)
            }
        }

        for (baseName, pieces) in continuations {
            let sorted = pieces.sorted { $0.index < $1.index }
            let combined = sorted.map(\.value).joined()
            if sorted.first?.encoded == true {
                result[baseName] = decodeRFC2231Value(combined)
            } else {
                result[baseName] = decodeRFC2047(combined)
            }
        }

        return result
    }

    private static func decodeRFC2231Value(_ value: String) -> String {
        // Format: charset'language'percent-encoded-bytes
        guard let firstQuote = value.firstIndex(of: "'") else {
            return decodePercentEncoded(value, charset: "utf-8")
        }
        let charset = String(value[..<firstQuote])
        let afterFirst = value.index(after: firstQuote)
        guard let secondQuote = value[afterFirst...].firstIndex(of: "'") else {
            return decodePercentEncoded(value, charset: charset)
        }
        let encodedPart = String(value[value.index(after: secondQuote)...])
        return decodePercentEncoded(encodedPart, charset: charset.isEmpty ? "utf-8" : charset)
    }

    private static func decodePercentEncoded(_ input: String, charset: String) -> String {
        var bytes: [UInt8] = []
        let utf8 = Array(input.utf8)
        var i = 0
        while i < utf8.count {
            if utf8[i] == 0x25, i + 2 < utf8.count,
               let hi = hexValue(utf8[i + 1]),
               let lo = hexValue(utf8[i + 2]) {
                bytes.append((hi << 4) | lo)
                i += 3
            } else {
                bytes.append(utf8[i])
                i += 1
            }
        }
        return decodeText(Data(bytes), charset: charset)
    }

    private static func extractFilename(
        disposition: ParameterizedHeader?,
        contentType: ParameterizedHeader
    ) -> String? {
        if let name = disposition?.parameters["filename"], !name.isEmpty {
            return name
        }
        if let name = contentType.parameters["name"], !name.isEmpty {
            return name
        }
        return nil
    }

    private static func defaultFilename(for mimeType: String, partId: String) -> String {
        let ext: String
        switch mimeType {
        case "image/png": ext = "png"
        case "image/jpeg": ext = "jpg"
        case "image/gif": ext = "gif"
        case "application/pdf": ext = "pdf"
        case "text/plain": ext = "txt"
        case "text/html": ext = "html"
        default: ext = "bin"
        }
        return "attachment-\(partId).\(ext)"
    }

    // MARK: - RFC 2047 Encoded-Words

    private static let rfc2047Regex = try! NSRegularExpression(pattern: #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#)

    static func decodeRFC2047(_ input: String) -> String {
        guard input.contains("=?") else { return input }

        let nsInput = input as NSString
        let matches = rfc2047Regex.matches(in: input, range: NSRange(location: 0, length: nsInput.length))
        guard !matches.isEmpty else { return input }

        var output = ""
        var lastEnd = 0
        var previousWasEncodedWord = false

        for match in matches {
            let betweenRange = NSRange(location: lastEnd, length: match.range.location - lastEnd)
            let between = nsInput.substring(with: betweenRange)

            // RFC 2047 Section 6.2: linear whitespace between adjacent encoded-words is ignored.
            if !(previousWasEncodedWord && between.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" })) {
                output.append(between)
            }

            let charset = nsInput.substring(with: match.range(at: 1))
            let encoding = nsInput.substring(with: match.range(at: 2)).uppercased()
            let payload = nsInput.substring(with: match.range(at: 3))

            let decodedBytes: Data
            if encoding == "B" {
                decodedBytes = decodeBase64(Data(payload.utf8))
            } else {
                decodedBytes = decodeQuotedPrintable(Data(payload.utf8), isHeaderQEncoding: true)
            }
            output.append(decodeText(decodedBytes, charset: charset))

            lastEnd = match.range.location + match.range.length
            previousWasEncodedWord = true
        }

        if lastEnd < nsInput.length {
            output.append(nsInput.substring(from: lastEnd))
        }

        return output
    }

    // MARK: - Transfer Encodings

    private static func decodeBase64(_ data: Data) -> Data {
        var cleaned = Data()
        cleaned.reserveCapacity(data.count)
        for byte in data {
            if byte != 0x0D && byte != 0x0A && byte != 0x20 && byte != 0x09 {
                cleaned.append(byte)
            }
        }
        // Pad if server/client omitted trailing '='
        let remainder = cleaned.count % 4
        if remainder > 0 {
            cleaned.append(contentsOf: Array(repeating: UInt8(0x3D), count: 4 - remainder))
        }
        return Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) ?? Data()
    }

    private static func decodeQuotedPrintable(_ data: Data, isHeaderQEncoding: Bool) -> Data {
        let bytes = Array(data)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)

        var i = 0
        while i < bytes.count {
            let byte = bytes[i]
            if isHeaderQEncoding && byte == 0x5F { // '_'
                out.append(0x20)
                i += 1
            } else if byte == 0x3D { // '='
                if i + 2 < bytes.count, bytes[i + 1] == 0x0D, bytes[i + 2] == 0x0A {
                    // Soft line break CRLF
                    i += 3
                } else if i + 1 < bytes.count, bytes[i + 1] == 0x0A {
                    // Soft line break LF
                    i += 2
                } else if i + 2 < bytes.count,
                          let hi = hexValue(bytes[i + 1]),
                          let lo = hexValue(bytes[i + 2]) {
                    out.append((hi << 4) | lo)
                    i += 3
                } else {
                    out.append(byte)
                    i += 1
                }
            } else {
                out.append(byte)
                i += 1
            }
        }
        return Data(out)
    }

    private static func hexValue(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 0x30...0x39: return ascii - 0x30
        case 0x41...0x46: return ascii - 0x41 + 10
        case 0x61...0x66: return ascii - 0x61 + 10
        default: return nil
        }
    }

    // MARK: - Charset Resolution

    private static func stringEncoding(for charset: String?) -> String.Encoding? {
        guard let raw = charset?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .utf8
        }
        let lower = raw.lowercased()
        switch lower {
        case "utf-8", "utf8":
            return .utf8
        case "us-ascii", "ascii":
            return .ascii
        case "iso-8859-1", "latin1", "latin-1":
            return .isoLatin1
        case "windows-1252", "cp1252":
            return .windowsCP1252
        case "utf-16", "utf16":
            return .utf16
        default:
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(raw as CFString)
            guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
            let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
            return String.Encoding(rawValue: nsEncoding)
        }
    }

    // MARK: - HTML Stripping for Snippets

    private static let styleTagRegex = try! NSRegularExpression(
        pattern: #"<style[^>]*>[\s\S]*?</style>"#,
        options: [.caseInsensitive]
    )
    private static let scriptTagRegex = try! NSRegularExpression(
        pattern: #"<script[^>]*>[\s\S]*?</script>"#,
        options: [.caseInsensitive]
    )
    private static let htmlTagRegex = try! NSRegularExpression(pattern: #"<[^>]+>"#)

    private static func stripHTML(_ html: String) -> String {
        var text = html
        for regex in [styleTagRegex, scriptTagRegex, htmlTagRegex] {
            text = regex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: " "
            )
        }
        // Decode common HTML entities
        let entities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text
    }
}
