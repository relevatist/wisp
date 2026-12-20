import Foundation

public enum HTMLSanitizer {
    public static let blockedRemoteCSP =
        "default-src 'none'; style-src 'unsafe-inline'; img-src data: cid:; font-src data:; media-src 'none'; connect-src 'none'; script-src 'none'; frame-src 'none'; object-src 'none'; form-action 'none';"

    public static let allowedRemoteCSP =
        "default-src 'none'; style-src 'unsafe-inline' https: http:; img-src data: cid: https: http:; font-src data: https: http:; media-src https: http:; connect-src 'none'; script-src 'none'; frame-src 'none'; object-src 'none'; form-action 'none';"

    private static let pairedDangerousTagRegex = try! NSRegularExpression(
        pattern: #"<(script|iframe|object|applet)\b[^>]*>[\s\S]*?</\1\s*>"#,
        options: [.caseInsensitive]
    )
    private static let singleDangerousTagRegex = try! NSRegularExpression(
        pattern: #"<(script|iframe|object|applet|embed|base)\b[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let allLinkTagRegex = try! NSRegularExpression(
        pattern: #"<link\b[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let resourceHintLinkTagRegex = try! NSRegularExpression(
        pattern: #"<link\b[^>]*\brel\s*=\s*(?:"[^"]*\b(?:dns-prefetch|preconnect|prefetch|preload)\b[^"]*"|'[^']*\b(?:dns-prefetch|preconnect|prefetch|preload)\b[^']*'|[^\s"'=<>`>]*\b(?:dns-prefetch|preconnect|prefetch|preload)\b[^\s"'=<>`>]*)[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let dangerousMetaTagRegex = try! NSRegularExpression(
        pattern: #"<meta\b[^>]*http-equiv\s*=\s*(?:"[^"]*(?:refresh|content-security-policy)[^"]*"|'[^']*(?:refresh|content-security-policy)[^']*'|[^\s"'=<>`>]*(?:refresh|content-security-policy)[^\s"'=<>`>]*)[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let doctypeRegex = try! NSRegularExpression(
        pattern: #"<!DOCTYPE\b[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let wrapperTagRegex = try! NSRegularExpression(
        pattern: #"</?(?:html|head|body)\b[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let titleTagRegex = try! NSRegularExpression(
        pattern: #"<title\b[^>]*>[\s\S]*?</title\s*>"#,
        options: [.caseInsensitive]
    )
    private static let htmlTagRegex = try! NSRegularExpression(
        pattern: #"<[a-zA-Z][^>]*>"#,
        options: []
    )
    private static let inlineEventHandlerRegex = try! NSRegularExpression(
        pattern: #"\s+on[a-zA-Z]+\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`/]+)"#,
        options: [.caseInsensitive]
    )
    private static let urlAttributeRegex = try! NSRegularExpression(
        pattern: #"\b(href|src|action|formaction|xlink:href|poster|background)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#,
        options: [.caseInsensitive]
    )
    private static let remoteResourceAttrRegex = try! NSRegularExpression(
        pattern: #"\b(?:src|poster|background)\s*=\s*(?:"\s*(?:https?:|//)[^"]*"|'\s*(?:https?:|//)[^']*'|(?:\s*(?:https?:|//))[^\s"'=<>`]+)"#,
        options: [.caseInsensitive]
    )
    private static let srcsetAttrRegex = try! NSRegularExpression(
        pattern: #"\bsrcset\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#,
        options: [.caseInsensitive]
    )
    private static let srcsetRemoteURLRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s,])(?:https?:)?//"#,
        options: [.caseInsensitive]
    )
    private static let remoteLinkHrefRegex = try! NSRegularExpression(
        pattern: #"<link\b[^>]*\bhref\s*=\s*(?:"\s*(?:https?:|//)[^"]*"|'\s*(?:https?:|//)[^']*'|(?:\s*(?:https?:|//))[^\s"'=<>`]+)"#,
        options: [.caseInsensitive]
    )
    private static let cssRemoteURLRegex = try! NSRegularExpression(
        pattern: #"url\(\s*(?:"\s*(?:https?:|//)[^"]*"|'\s*(?:https?:|//)[^']*'|(?:https?:|//)[^)]*)\s*\)"#,
        options: [.caseInsensitive]
    )
    private static let cssRemoteImportRegex = try! NSRegularExpression(
        pattern: #"@import\s+(?:"\s*(?:https?:|//)[^"]*"|'\s*(?:https?:|//)[^']*')"#,
        options: [.caseInsensitive]
    )

    public static func sanitize(_ html: String, allowRemoteContent: Bool) -> String {
        var cleaned = html

        // Remove dangerous paired elements and their contents.
        cleaned = replacingMatches(of: pairedDangerousTagRegex, in: cleaned, with: "")

        // Remove unclosed or self-closing dangerous elements.
        cleaned = replacingMatches(of: singleDangerousTagRegex, in: cleaned, with: "")

        // Strip all <link> tags when remote content is blocked; always strip resource hints.
        if allowRemoteContent {
            cleaned = replacingMatches(of: resourceHintLinkTagRegex, in: cleaned, with: "")
        } else {
            cleaned = replacingMatches(of: allLinkTagRegex, in: cleaned, with: "")
        }

        // Remove meta refresh and any embedded CSP headers.
        cleaned = replacingMatches(of: dangerousMetaTagRegex, in: cleaned, with: "")

        // Strip outer document wrapper tags so we can embed cleanly in our HTML5 shell.
        cleaned = replacingMatches(of: doctypeRegex, in: cleaned, with: "")
        cleaned = replacingMatches(of: wrapperTagRegex, in: cleaned, with: "")
        cleaned = replacingMatches(of: titleTagRegex, in: cleaned, with: "")

        // Sanitize attributes inside remaining HTML tags.
        cleaned = sanitizeTagAttributes(in: cleaned)

        let csp = allowRemoteContent ? allowedRemoteCSP : blockedRemoteCSP

        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <style>
        :root { color-scheme: light dark; }
        html, body {
          margin: 0;
          padding: 0;
          background: transparent;
          font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", Helvetica, Arial, sans-serif;
          font-size: 14px;
          line-height: 1.55;
          word-wrap: break-word;
          overflow-wrap: break-word;
        }
        img, video, svg { max-width: 100%; height: auto; }
        pre, code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }
        pre { overflow-x: auto; }
        blockquote {
          margin: 0.75em 0;
          padding-left: 12px;
          border-left: 2px solid rgba(128, 128, 128, 0.35);
        }
        </style>
        </head>
        <body>
        \(cleaned)
        </body>
        </html>
        """
    }

    public static func containsRemoteResources(_ html: String) -> Bool {
        guard !html.isEmpty else { return false }

        if hasMatch(of: remoteResourceAttrRegex, in: html) {
            return true
        }

        let nsHTML = html as NSString
        let range = NSRange(location: 0, length: nsHTML.length)
        for match in srcsetAttrRegex.matches(in: html, range: range) {
            for group in 1...3 {
                let groupRange = match.range(at: group)
                if groupRange.location != NSNotFound {
                    let value = nsHTML.substring(with: groupRange)
                    if hasMatch(of: srcsetRemoteURLRegex, in: value) {
                        return true
                    }
                }
            }
        }

        if hasMatch(of: remoteLinkHrefRegex, in: html) {
            return true
        }

        if hasMatch(of: cssRemoteURLRegex, in: html) {
            return true
        }

        if hasMatch(of: cssRemoteImportRegex, in: html) {
            return true
        }

        return false
    }

    // MARK: - Private Helpers

    private static func sanitizeTagAttributes(in html: String) -> String {
        let nsHTML = html as NSString
        let matches = htmlTagRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        guard !matches.isEmpty else { return html }

        let result = NSMutableString(string: html)
        for match in matches.reversed() {
            let tag = nsHTML.substring(with: match.range)
            let sanitizedTag = sanitizeSingleTag(tag)
            result.replaceCharacters(in: match.range, with: sanitizedTag)
        }
        return result as String
    }

    private static func sanitizeSingleTag(_ tag: String) -> String {
        let updated = replacingMatches(of: inlineEventHandlerRegex, in: tag, with: "")

        let nsTag = updated as NSString
        let matches = urlAttributeRegex.matches(in: updated, range: NSRange(location: 0, length: nsTag.length))
        guard !matches.isEmpty else { return updated }

        let result = NSMutableString(string: updated)
        for match in matches.reversed() {
            let attrName = nsTag.substring(with: match.range(at: 1)).lowercased()
            let rawValue: String
            if match.range(at: 2).location != NSNotFound {
                rawValue = nsTag.substring(with: match.range(at: 2))
            } else if match.range(at: 3).location != NSNotFound {
                rawValue = nsTag.substring(with: match.range(at: 3))
            } else if match.range(at: 4).location != NSNotFound {
                rawValue = nsTag.substring(with: match.range(at: 4))
            } else {
                continue
            }

            if isJavaScriptURL(rawValue) {
                let replacement = attrName == "href" ? "href=\"#\"" : ""
                result.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return result as String
    }

    private static func isJavaScriptURL(_ value: String) -> Bool {
        // Strip ASCII whitespace and control characters that browsers ignore in scheme parsing.
        let stripped = value.unicodeScalars.filter { scalar in
            scalar.value > 0x20 && scalar.value != 0x7F
        }
        let normalized = String(String.UnicodeScalarView(stripped)).lowercased()
        return normalized.hasPrefix("javascript:") || normalized.hasPrefix("vbscript:")
    }

    private static func replacingMatches(
        of regex: NSRegularExpression,
        in text: String,
        with replacement: String
    ) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
    }

    private static func hasMatch(of regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, range: range) != nil
    }
}
