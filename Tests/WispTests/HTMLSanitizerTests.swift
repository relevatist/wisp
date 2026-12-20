import Testing
@testable import WispCore

@Suite("HTMLSanitizer")
struct HTMLSanitizerTests {
    @Test("Strips script, iframe, object, embed, applet, and meta refresh")
    func stripsDangerousElements() {
        let input = """
        <meta http-equiv="refresh" content="0;url=https://evil.example">
        <p>Hello</p>
        <script type="text/javascript">
          alert('xss');
        </script>
        <iframe src="https://evil.example/frame"></iframe>
        <object data="movie.swf"><param name="a" value="b"></object>
        <embed src="plugin.swf">
        <applet code="Evil.class">fallback</applet>
        <p>World</p>
        """

        let output = HTMLSanitizer.sanitize(input, allowRemoteContent: false)
        let lower = output.lowercased()

        #expect(output.contains("<p>Hello</p>"))
        #expect(output.contains("<p>World</p>"))
        #expect(!lower.contains("<script"))
        #expect(!lower.contains("alert('xss')"))
        #expect(!lower.contains("<iframe"))
        #expect(!lower.contains("<object"))
        #expect(!lower.contains("<embed"))
        #expect(!lower.contains("<applet"))
        #expect(!lower.contains("http-equiv=\"refresh\""))
    }

    @Test("Strips inline event handlers and neutralizes javascript URLs")
    func stripsEventHandlersAndJavaScriptURLs() {
        let input = """
        <a href="javascript:alert(1)" onclick="steal()" onmouseover='bad()'>Click</a>
        <a href="  JaVaScRiPt:void(0)">Mixed</a>
        <img src="data:image/png;base64,AAAA" onerror=alert(2) onload="track()">
        <a href="https://example.com/safe">Safe Link</a>
        """

        let output = HTMLSanitizer.sanitize(input, allowRemoteContent: false)
        let lower = output.lowercased()

        #expect(!lower.contains("onclick"))
        #expect(!lower.contains("onmouseover"))
        #expect(!lower.contains("onerror"))
        #expect(!lower.contains("onload"))
        #expect(!lower.contains("javascript:"))
        #expect(output.contains("href=\"#\""))
        #expect(output.contains(#"href="https://example.com/safe""#))
        #expect(output.contains(#"src="data:image/png;base64,AAAA""#))
    }

    @Test("Embeds strict CSP when remote content is blocked")
    func embedsStrictBlockedCSP() {
        let output = HTMLSanitizer.sanitize("<p>Hi</p>", allowRemoteContent: false)

        #expect(output.contains("<!DOCTYPE html>"))
        #expect(output.contains("color-scheme: light dark"))
        #expect(output.contains(HTMLSanitizer.blockedRemoteCSP))
        #expect(output.contains("img-src data: cid:;"))
        #expect(output.contains("script-src 'none';"))
        #expect(output.contains("frame-src 'none';"))
        #expect(output.contains("media-src 'none';"))
    }

    @Test("Embeds opt-in CSP allowing remote media while keeping scripts and frames blocked")
    func embedsOptInRemoteCSP() {
        let output = HTMLSanitizer.sanitize("<p>Hi</p>", allowRemoteContent: true)

        #expect(output.contains(HTMLSanitizer.allowedRemoteCSP))
        #expect(output.contains("img-src data: cid: https: http:;"))
        #expect(output.contains("style-src 'unsafe-inline' https: http:;"))
        #expect(output.contains("script-src 'none';"))
        #expect(output.contains("frame-src 'none';"))
        #expect(output.contains("object-src 'none';"))
        #expect(output.contains("connect-src 'none';"))
        #expect(output.contains("form-action 'none';"))
    }

    @Test("Detects remote resources across attributes, links, and CSS url")
    func detectsRemoteResources() {
        #expect(HTMLSanitizer.containsRemoteResources(#"<img src="https://cdn.example/pixel.gif">"#))
        #expect(HTMLSanitizer.containsRemoteResources(#"<img src="http://cdn.example/a.png">"#))
        #expect(HTMLSanitizer.containsRemoteResources(#"<img src="//cdn.example/a.png">"#))
        #expect(HTMLSanitizer.containsRemoteResources(#"<img srcset="https://cdn.example/1.png 1x, https://cdn.example/2.png 2x">"#))
        #expect(HTMLSanitizer.containsRemoteResources(#"<video poster="https://cdn.example/poster.jpg"></video>"#))
        #expect(HTMLSanitizer.containsRemoteResources(#"<td background="http://cdn.example/bg.png"></td>"#))
        #expect(HTMLSanitizer.containsRemoteResources(#"<link rel="stylesheet" href="https://cdn.example/style.css">"#))
        #expect(HTMLSanitizer.containsRemoteResources(#"<div style="background-image: url('https://cdn.example/bg.jpg')"></div>"#))
        #expect(HTMLSanitizer.containsRemoteResources(#"<style>.hero { background: url(//cdn.example/hero.png); }</style>"#))
    }

    @Test("Does not flag plain HTML, anchor links, data URIs, or cid URIs as remote resources")
    func ignoresLocalAndAnchorReferences() {
        let safeHTML = """
        <p>Hello <a href="https://example.com">world</a>!</p>
        <img src="data:image/png;base64,iVBORw0KGgo=">
        <img src="cid:inline-logo@example.com">
        <div style="color: red; background-image: url(data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7)"></div>
        """

        #expect(!HTMLSanitizer.containsRemoteResources(safeHTML))
        #expect(!HTMLSanitizer.containsRemoteResources(""))
    }

    @Test("Strips link tags when blocked, always strips resource hints, and disables DNS prefetch")
    func stripsResourceHintsAndDisablesDNSPrefetch() {
        let input = """
        <link rel="dns-prefetch" href="//track.example">
        <link rel="preconnect" href="https://track.example">
        <link rel="prefetch" href="https://track.example/next.js">
        <link rel="preload" as="image" href="https://track.example/pixel.gif">
        <link rel="stylesheet" href="https://cdn.example/mail.css">
        <p>Body</p>
        """

        let blocked = HTMLSanitizer.sanitize(input, allowRemoteContent: false)
        let blockedLower = blocked.lowercased()
        #expect(blockedLower.contains(#"<meta http-equiv="x-dns-prefetch-control" content="off">"#))
        #expect(!blockedLower.contains("<link"))
        #expect(!blockedLower.contains("track.example"))
        #expect(!blockedLower.contains("cdn.example/mail.css"))
        #expect(blocked.contains("<p>Body</p>"))

        let allowed = HTMLSanitizer.sanitize(input, allowRemoteContent: true)
        let allowedLower = allowed.lowercased()
        #expect(allowedLower.contains(#"<meta http-equiv="x-dns-prefetch-control" content="off">"#))
        #expect(!allowedLower.contains("track.example"))
        #expect(!allowedLower.contains("rel=\"dns-prefetch\""))
        #expect(!allowedLower.contains("rel=\"preconnect\""))
        #expect(!allowedLower.contains("rel=\"prefetch\""))
        #expect(!allowedLower.contains("rel=\"preload\""))
        #expect(allowedLower.contains("https://cdn.example/mail.css"))
    }
}
