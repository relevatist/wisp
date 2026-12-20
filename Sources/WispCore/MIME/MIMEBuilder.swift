import Foundation

public struct EmailAddress: Codable, Sendable, Equatable, Hashable {
    public var displayName: String?
    public var address: String

    public init(displayName: String? = nil, address: String) {
        self.displayName = displayName
        self.address = address
    }
}

public struct OutgoingAttachment: Sendable, Equatable, Hashable {
    public var filename: String
    public var mimeType: String
    public var data: Data

    public init(filename: String, mimeType: String = "application/octet-stream", data: Data) {
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
    }
}

public struct OutgoingMIMEMessage: Sendable, Equatable, Hashable {
    public var from: EmailAddress
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var bcc: [EmailAddress]
    public var subject: String
    public var plainBody: String
    public var attachments: [OutgoingAttachment]
    public var inReplyTo: String?
    public var references: [String]
    public var messageId: String?
    public var date: Date

    public init(
        from: EmailAddress,
        to: [EmailAddress],
        cc: [EmailAddress] = [],
        bcc: [EmailAddress] = [],
        subject: String,
        plainBody: String,
        attachments: [OutgoingAttachment] = [],
        inReplyTo: String? = nil,
        references: [String] = [],
        messageId: String? = nil,
        date: Date = Date()
    ) {
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.plainBody = plainBody
        self.attachments = attachments
        self.inReplyTo = inReplyTo
        self.references = references
        self.messageId = messageId
        self.date = date
    }

    public var allEnvelopeRecipients: [EmailAddress] {
        to + cc + bcc
    }
}

public enum MIMEBuilder {
    public static func build(_ message: OutgoingMIMEMessage) -> Data {
        var headers: [String] = []

        headers.append("Date: \(formatRFC5322Date(message.date))")
        headers.append("From: \(formatAddress(message.from))")

        if !message.to.isEmpty {
            headers.append("To: \(message.to.map(formatAddress).joined(separator: ", "))")
        }
        if !message.cc.isEmpty {
            headers.append("Cc: \(message.cc.map(formatAddress).joined(separator: ", "))")
        }
        // Bcc is intentionally never written to message headers.

        headers.append("Subject: \(encodeHeaderText(message.subject))")

        let messageId = resolvedMessageId(for: message)
        headers.append("Message-ID: \(messageId)")

        if let inReplyTo = message.inReplyTo.map(sanitizeHeaderValue), !inReplyTo.isEmpty {
            headers.append("In-Reply-To: \(inReplyTo)")
        }
        let cleanedRefs = message.references.map(sanitizeHeaderValue).filter { !$0.isEmpty }
        if !cleanedRefs.isEmpty {
            headers.append("References: \(cleanedRefs.joined(separator: " "))")
        }

        headers.append("MIME-Version: 1.0")

        let normalizedBody = normalizeCRLF(message.plainBody)

        if message.attachments.isEmpty {
            headers.append("Content-Type: text/plain; charset=utf-8")
            headers.append("Content-Transfer-Encoding: quoted-printable")
            let encodedBody = encodeQuotedPrintable(Data(normalizedBody.utf8))
            let full = headers.joined(separator: "\r\n") + "\r\n\r\n" + encodedBody
            return Data(full.utf8)
        }

        let boundary = "wisp-\(UUID().uuidString.lowercased())"
        headers.append("Content-Type: multipart/mixed; boundary=\"\(boundary)\"")

        var output = headers.joined(separator: "\r\n") + "\r\n\r\n"

        // First part: plain-text body
        output += "--\(boundary)\r\n"
        output += "Content-Type: text/plain; charset=utf-8\r\n"
        output += "Content-Transfer-Encoding: quoted-printable\r\n"
        output += "\r\n"
        output += encodeQuotedPrintable(Data(normalizedBody.utf8))
        output += "\r\n"

        // Attachment parts
        for attachment in message.attachments {
            let safeMime = sanitizeHeaderValue(attachment.mimeType)
            let mimeType = safeMime.isEmpty ? "application/octet-stream" : safeMime
            let safeName = sanitizeHeaderValue(attachment.filename)
            let filename = safeName.isEmpty ? "attachment.bin" : safeName

            output += "--\(boundary)\r\n"
            output += "Content-Type: \(mimeType); \(formatFilenameParameter(key: "name", filename: filename))\r\n"
            output += "Content-Disposition: attachment; \(formatFilenameParameter(key: "filename", filename: filename))\r\n"
            output += "Content-Transfer-Encoding: base64\r\n"
            output += "\r\n"
            output += attachment.data.base64EncodedString(
                options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]
            )
            output += "\r\n"
        }

        output += "--\(boundary)--\r\n"
        return Data(output.utf8)
    }

    // MARK: - Formatting Helpers

    static func sanitizeHeaderValue(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    static func formatAddress(_ email: EmailAddress) -> String {
        let addr = sanitizeHeaderValue(email.address)
        guard let rawName = email.displayName else {
            return addr
        }
        let name = sanitizeHeaderValue(rawName)
        guard !name.isEmpty else {
            return addr
        }
        if isPurePrintableASCII(name) {
            let escaped = name
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\" <\(addr)>"
        }
        return "\(encodeRFC2047Base64(name)) <\(addr)>"
    }

    static func encodeHeaderText(_ text: String) -> String {
        let clean = sanitizeHeaderValue(text)
        if clean.isEmpty || isPurePrintableASCII(clean) {
            return clean
        }
        return encodeRFC2047Base64(clean)
    }

    private static func encodeRFC2047Base64(_ text: String) -> String {
        // Split into chunks so each encoded-word stays within 75 octets (RFC 2047 Section 2).
        // "=?UTF-8?B?" (10) + base64 (<= 60, which is <= 45 UTF-8 bytes) + "?=" (2) = 72 octets.
        let maxRawBytes = 42
        var chunks: [String] = []
        var currentBytes: [UInt8] = []

        for scalar in text.unicodeScalars {
            let scalarBytes = Array(String(scalar).utf8)
            if !currentBytes.isEmpty && currentBytes.count + scalarBytes.count > maxRawBytes {
                let encoded = Data(currentBytes).base64EncodedString()
                chunks.append("=?UTF-8?B?\(encoded)?=")
                currentBytes = scalarBytes
            } else {
                currentBytes.append(contentsOf: scalarBytes)
            }
        }
        if !currentBytes.isEmpty {
            let encoded = Data(currentBytes).base64EncodedString()
            chunks.append("=?UTF-8?B?\(encoded)?=")
        }
        return chunks.joined(separator: "\r\n ")
    }

    private static func formatFilenameParameter(key: String, filename: String) -> String {
        if isPurePrintableASCII(filename) {
            let escaped = filename
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\(key)=\"\(escaped)\""
        }
        let encoded = percentEncodeRFC2231(filename)
        return "\(key)*=UTF-8''\(encoded)"
    }

    private static func percentEncodeRFC2231(_ input: String) -> String {
        let hex = Array("0123456789ABCDEF".utf8)
        var out = ""
        for byte in input.utf8 {
            let isUnreserved = (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x2E || byte == 0x5F
            if isUnreserved {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out.append("%")
                out.append(Character(UnicodeScalar(hex[Int(byte >> 4)])))
                out.append(Character(UnicodeScalar(hex[Int(byte & 0x0F)])))
            }
        }
        return out
    }

    private static func resolvedMessageId(for message: OutgoingMIMEMessage) -> String {
        if let provided = message.messageId.map(sanitizeHeaderValue), !provided.isEmpty {
            if provided.hasPrefix("<") && provided.hasSuffix(">") {
                return provided
            }
            return "<\(provided)>"
        }
        let addr = sanitizeHeaderValue(message.from.address)
        let domain = addr.split(separator: "@").last.map(String.init) ?? "wisp.local"
        return "<\(UUID().uuidString.lowercased())@\(domain)>"
    }

    private static let rfc5322DateFormatter = LockedRFC5322DateFormatter()

    private static func formatRFC5322Date(_ date: Date) -> String {
        rfc5322DateFormatter.string(from: date)
    }

    private static func isPurePrintableASCII(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value <= 0x7E }
    }

    private static func normalizeCRLF(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")
    }

    private static func encodeQuotedPrintable(_ data: Data) -> String {
        let hex = Array("0123456789ABCDEF".utf8)
        let bytes = Array(data)
        var out = ""
        out.reserveCapacity(bytes.count)
        var lineLength = 0

        func appendHex(_ byte: UInt8) {
            if lineLength + 3 > 75 {
                out += "=\r\n"
                lineLength = 0
            }
            out.append("=")
            out.append(Character(UnicodeScalar(hex[Int(byte >> 4)])))
            out.append(Character(UnicodeScalar(hex[Int(byte & 0x0F)])))
            lineLength += 3
        }

        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x0D, i + 1 < bytes.count, bytes[i + 1] == 0x0A {
                out += "\r\n"
                lineLength = 0
                i += 2
                continue
            }

            let isTrailingWhitespace = (b == 0x20 || b == 0x09)
                && (i + 1 == bytes.count || (i + 2 < bytes.count && bytes[i + 1] == 0x0D && bytes[i + 2] == 0x0A))

            let isPrintable = (b >= 0x21 && b <= 0x7E && b != 0x3D) || ((b == 0x20 || b == 0x09) && !isTrailingWhitespace)

            if isPrintable {
                if lineLength + 1 > 75 {
                    out += "=\r\n"
                    lineLength = 0
                }
                out.append(Character(UnicodeScalar(b)))
                lineLength += 1
            } else {
                appendHex(b)
            }
            i += 1
        }
        return out
    }
}

private final class LockedRFC5322DateFormatter: @unchecked Sendable {
    private let lock = NSLock()
    private let formatter: DateFormatter

    init() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        self.formatter = formatter
    }

    func string(from date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return formatter.string(from: date)
    }
}
