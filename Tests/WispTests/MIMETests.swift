import Foundation
import Testing
@testable import WispCore

@Suite("MIMEParser and MIMEBuilder")
struct MIMETests {
    @Test("Parses plain-text single-part message with quoted-printable and UTF-8")
    func parsesPlainTextQuotedPrintable() {
        let raw = """
        From: Alice <alice@example.com>\r
        To: Bob <bob@example.com>\r
        Subject: Hello\r
        MIME-Version: 1.0\r
        Content-Type: text/plain; charset="utf-8"\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        Caf=C3=A9 time!=\r
         Line stays joined.\r
        Second line.
        """

        let body = MIMEParser.parse(Data(raw.utf8))
        #expect(body.plain == "Caf\u{00E9} time! Line stays joined.\r\nSecond line.")
        #expect(body.html == nil)
        #expect(body.attachments.isEmpty)
    }

    @Test("Parses ISO-8859-1 and Windows-1252 charsets")
    func parsesLegacyCharsets() {
        let latinBytes = Data([0x43, 0x61, 0x66, 0xE9]) // "Cafe" with e-acute in ISO-8859-1
        let decodedLatin = MIMEParser.decodePartText(latinBytes, transferEncoding: "8bit", charset: "ISO-8859-1")
        #expect(decodedLatin == "Caf\u{00E9}")

        let winBytes = Data([0x80, 0x20, 0x93, 0x68, 0x69, 0x94]) // Euro sign + smart quotes in Windows-1252
        let decodedWin = MIMEParser.decodePartText(winBytes, transferEncoding: "8bit", charset: "windows-1252")
        #expect(decodedWin == "\u{20AC} \u{201C}hi\u{201D}")
    }

    @Test("Parses HTML-only message and builds clean snippet")
    func parsesHTMLAndMakesSnippet() {
        let raw = """
        Content-Type: text/html; charset=utf-8\r
        \r
        <html><head><style>body { color: red; }</style></head><body><p>Hello &amp; <b>welcome</b>   to Wisp!</p></body></html>
        """

        let body = MIMEParser.parse(Data(raw.utf8))
        #expect(body.plain == nil)
        #expect(body.html?.contains("<b>welcome</b>") == true)
        #expect(body.attachments.isEmpty)

        let snippet = MIMEParser.makeSnippet(plain: body.plain, html: body.html, maxLength: 100)
        #expect(snippet == "Hello & welcome to Wisp!")
    }

    @Test("Parses multipart/alternative extracting plain and HTML")
    func parsesMultipartAlternative() {
        let raw = """
        MIME-Version: 1.0\r
        Content-Type: multipart/alternative; boundary="alt-bound"\r
        \r
        --alt-bound\r
        Content-Type: text/plain; charset=utf-8\r
        \r
        Plain hello\r
        --alt-bound\r
        Content-Type: text/html; charset=utf-8\r
        \r
        <p>HTML hello</p>\r
        --alt-bound--\r
        """

        let body = MIMEParser.parse(Data(raw.utf8))
        #expect(body.plain == "Plain hello")
        #expect(body.html == "<p>HTML hello</p>")
        #expect(body.attachments.isEmpty)
    }

    @Test("Parses nested multipart/mixed + multipart/related + multipart/alternative with IMAP partIds")
    func parsesNestedMultipartWithPartIds() {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let pdfBytes = Data("%PDF-1.7 test content".utf8)

        let raw = """
        MIME-Version: 1.0\r
        Content-Type: multipart/mixed; boundary="outer"\r
        \r
        --outer\r
        Content-Type: multipart/related; boundary="rel"\r
        \r
        --rel\r
        Content-Type: multipart/alternative; boundary="alt"\r
        \r
        --alt\r
        Content-Type: text/plain; charset=utf-8\r
        \r
        Body text\r
        --alt\r
        Content-Type: text/html; charset=utf-8\r
        \r
        <p>Body <img src="cid:logo123"></p>\r
        --alt--\r
        --rel\r
        Content-Type: image/png; name="logo.png"\r
        Content-Disposition: inline; filename="logo.png"\r
        Content-ID: <logo123>\r
        Content-Transfer-Encoding: base64\r
        \r
        \(pngBytes.base64EncodedString())\r
        --rel--\r
        --outer\r
        Content-Type: application/pdf\r
        Content-Disposition: attachment; filename*=UTF-8''quarterly%20report%20%C3%A9.pdf\r
        Content-Transfer-Encoding: base64\r
        \r
        \(pdfBytes.base64EncodedString())\r
        --outer--\r
        """

        let body = MIMEParser.parse(Data(raw.utf8))
        #expect(body.plain == "Body text")
        #expect(body.html == "<p>Body <img src=\"cid:logo123\"></p>")
        #expect(body.attachments.count == 2)

        let inlineImage = body.attachments[0]
        #expect(inlineImage.partId == "1.2")
        #expect(inlineImage.filename == "logo.png")
        #expect(inlineImage.mimeType == "image/png")
        #expect(inlineImage.contentId == "logo123")
        #expect(inlineImage.data == pngBytes)

        let pdf = body.attachments[1]
        #expect(pdf.partId == "2")
        #expect(pdf.filename == "quarterly report \u{00E9}.pdf")
        #expect(pdf.mimeType == "application/pdf")
        #expect(pdf.contentId == nil)
        #expect(pdf.data == pdfBytes)
        #expect(pdf.sizeBytes == Int64(pdfBytes.count))
    }

    @Test("Decodes RFC 2047 B and Q encoded-words and unfolded headers")
    func decodesRFC2047Headers() {
        let bEncoded = "=?UTF-8?B?Q2Fmw6k=?= =?UTF-8?B?IG1lZXRpbmc=?="
        #expect(MIMEParser.decodeHeaderValue(bEncoded) == "Caf\u{00E9} meeting")

        let qEncoded = "Re: =?ISO-8859-1?Q?Fran=E7ois_&_Co?="
        #expect(MIMEParser.decodeHeaderValue(qEncoded) == "Re: Fran\u{00E7}ois & Co")

        let folded = "=?UTF-8?Q?Hello_?=\r\n =?UTF-8?Q?World?="
        #expect(MIMEParser.decodeHeaderValue(folded) == "Hello World")
    }

    @Test("Parses RFC 2231 continuation filenames")
    func parsesRFC2231Continuation() {
        let raw = """
        MIME-Version: 1.0\r
        Content-Type: multipart/mixed; boundary="b"\r
        \r
        --b\r
        Content-Type: text/plain\r
        \r
        Hi\r
        --b\r
        Content-Type: application/octet-stream\r
        Content-Disposition: attachment;\r
         filename*0*=UTF-8''very%20long%20;\r
         filename*1*=file%20name.txt\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        hello=20world\r
        --b--\r
        """

        let body = MIMEParser.parse(Data(raw.utf8))
        #expect(body.attachments.count == 1)
        #expect(body.attachments[0].filename == "very long file name.txt")
        #expect(body.attachments[0].data == Data("hello world".utf8))
    }

    @Test("MIMEBuilder builds plain-text message without Bcc and strips header injection")
    func buildsPlainTextMessageSecurely() {
        let fixedDate = Date(timeIntervalSince1970: 1_734_649_414)
        let msg = OutgoingMIMEMessage(
            from: EmailAddress(displayName: "Jane\r\nBcc: evil@attacker.com", address: "jane@example.com"),
            to: [EmailAddress(displayName: "Bob", address: "bob@example.com")],
            cc: [EmailAddress(address: "carol@example.com")],
            bcc: [EmailAddress(address: "secret@example.com")],
            subject: "Caf\u{00E9} notes\r\nX-Injected: bad",
            plainBody: "First line\nSecond line with caf\u{00E9}.",
            inReplyTo: "<orig@example.com>",
            references: ["<root@example.com>", "<orig@example.com>"],
            messageId: "<msg-1@example.com>",
            date: fixedDate
        )

        let raw = MIMEBuilder.build(msg)
        let rawStr = String(decoding: raw, as: UTF8.self)

        #expect(rawStr.contains("MIME-Version: 1.0\r\n"))
        #expect(rawStr.contains("From: \"JaneBcc: evil@attacker.com\" <jane@example.com>\r\n"))
        #expect(rawStr.contains("To: \"Bob\" <bob@example.com>\r\n"))
        #expect(rawStr.contains("Cc: carol@example.com\r\n"))
        #expect(!rawStr.contains("secret@example.com"))
        #expect(!rawStr.contains("\r\nBcc:"))
        #expect(!rawStr.contains("\r\nX-Injected:"))
        #expect(rawStr.contains("Message-ID: <msg-1@example.com>\r\n"))
        #expect(rawStr.contains("In-Reply-To: <orig@example.com>\r\n"))
        #expect(rawStr.contains("References: <root@example.com> <orig@example.com>\r\n"))
        #expect(rawStr.contains("Content-Type: text/plain; charset=utf-8\r\n"))

        // Round-trip parse
        let parsed = MIMEParser.parse(raw)
        #expect(parsed.plain == "First line\r\nSecond line with caf\u{00E9}.")
        #expect(parsed.html == nil)
        #expect(parsed.attachments.isEmpty)

        // Verify Subject header decodes back to sanitized subject
        let headerBlock = rawStr.components(separatedBy: "\r\n\r\n").first ?? ""
        let headers = MIMEParser.parseHeaders(headerBlock)
        #expect(MIMEParser.decodeHeaderValue(headers["subject"] ?? "") == "Caf\u{00E9} notesX-Injected: bad")
    }

    @Test("MIMEBuilder builds multipart/mixed with multiple attachments and round-trips through MIMEParser")
    func buildsMultipartWithAttachmentsRoundTrip() {
        let fileA = Data((0..<200).map { UInt8($0 % 256) })
        let fileB = Data("Notes in UTF-8: \u{2603}".utf8)

        let msg = OutgoingMIMEMessage(
            from: EmailAddress(displayName: "S\u{00F8}ren", address: "soren@example.com"),
            to: [EmailAddress(address: "team@example.com")],
            subject: "Quarterly files",
            plainBody: "Please see attached files.",
            attachments: [
                OutgoingAttachment(filename: "report.bin", mimeType: "application/octet-stream", data: fileA),
                OutgoingAttachment(filename: "noter \u{00E6}\u{00F8}\u{00E5}.txt", mimeType: "text/plain", data: fileB),
            ]
        )

        let raw = MIMEBuilder.build(msg)
        let parsed = MIMEParser.parse(raw)

        #expect(parsed.plain == "Please see attached files.")
        #expect(parsed.attachments.count == 2)
        #expect(parsed.attachments[0].partId == "2")
        #expect(parsed.attachments[0].filename == "report.bin")
        #expect(parsed.attachments[0].mimeType == "application/octet-stream")
        #expect(parsed.attachments[0].data == fileA)

        #expect(parsed.attachments[1].partId == "3")
        #expect(parsed.attachments[1].filename == "noter \u{00E6}\u{00F8}\u{00E5}.txt")
        #expect(parsed.attachments[1].mimeType == "text/plain")
        #expect(parsed.attachments[1].data == fileB)

        // Verify base64 attachment lines (> 57 raw bytes) use CRLF and never emit bare CR.
        let rawBytes = Array(raw)
        for index in rawBytes.indices where rawBytes[index] == 0x0D {
            let nextIsLF = index + 1 < rawBytes.count && rawBytes[index + 1] == 0x0A
            #expect(nextIsLF, "Found bare CR at byte offset \(index)")
        }
    }

    @Test("Preserves first paragraph of headerless part starting with leading blank line")
    func parsesHeaderlessPartWithParagraphs() {
        let raw = "\r\nFirst paragraph.\r\n\r\nSecond paragraph."
        let body = MIMEParser.parse(Data(raw.utf8))
        #expect(body.plain == "First paragraph.\r\n\r\nSecond paragraph.")
    }
}
