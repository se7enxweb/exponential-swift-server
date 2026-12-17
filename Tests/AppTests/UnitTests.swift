// SPDX-License-Identifier: GPL-2.0-or-later

@testable import ExponentialSwiftServer
import Foundation
import Redis
import XCTVapor

final class SanitizerTests: XCTestCase {
    let sanitizer = HTMLSanitizer(rewriteLink: { href in
        Presenter.localHref(forSiteURL: href, base: "https://site.test") ?? href
    })

    func testKeepsTheAllowedMarkup() {
        let html = "<h2>Title</h2><p>Some <strong>bold</strong> and <em>italic</em> text.</p><ul><li>one</li></ul>"
        XCTAssertEqual(sanitizer.sanitize(html), html)
    }

    func testDropsScriptsStylesAndFramesWithTheirContent() {
        let html = "<p>a</p><script>alert(1)</script><style>p{}</style><iframe src=x>inner</iframe><svg><g/></svg><p>b</p>"
        XCTAssertEqual(sanitizer.sanitize(html), "<p>a</p><p>b</p>")
    }

    func testDropsEventHandlersStylesAndClasses() {
        let out = sanitizer.sanitize("<p onclick=\"x()\" style=\"color:red\" class=\"c\" title=\"t\">x</p>")
        XCTAssertEqual(out, "<p title=\"t\">x</p>")
    }

    func testDropsUnsafeAddressesHoweverEncoded() {
        for href in [
            "javascript:alert(1)", "JaVaScRiPt:alert(1)", "jav&#x61;script:alert(1)", "jav&#97;script:alert(1)",
            "java\tscript:alert(1)", " javascript:alert(1)", "vbscript:x", "data:text/html,x", "//evil.test/x",
            "javascript&colon;alert(1)",
        ] {
            let out = sanitizer.sanitize("<a href=\"\(href)\">x</a>")
            XCTAssertFalse(out.contains("href"), "\(href) -> \(out)")
        }
        XCTAssertFalse(sanitizer.sanitize("<img src=\"data:image/svg+xml,x\" onerror=\"x\">").contains("src"))
    }

    func testKeepsSafeAddressesAndMarksLinks() {
        XCTAssertEqual(
            sanitizer.sanitize("<a href=\"https://other.test/a?b=1&amp;c=2\" target=\"_blank\">x</a>"),
            "<a href=\"https://other.test/a?b=1&amp;c=2\" rel=\"noopener noreferrer nofollow\">x</a>")
        XCTAssertEqual(
            sanitizer.sanitize("<a href=\"/about/us\">x</a>"),
            "<a href=\"/about/us\" rel=\"noopener noreferrer\">x</a>")
        XCTAssertEqual(
            sanitizer.sanitize("<a href=\"mailto:a@b.test\">x</a>"),
            "<a href=\"mailto:a@b.test\" rel=\"noopener noreferrer\">x</a>")
    }

    func testRewritesLinksToTheSite() {
        XCTAssertEqual(
            sanitizer.sanitize("<a href=\"https://site.test/news/hello\">x</a>"),
            "<a href=\"/news/hello\" rel=\"noopener noreferrer\">x</a>")
        // Files of the site stay on the site.
        XCTAssertTrue(sanitizer.sanitize("<a href=\"https://site.test/var/file.pdf\">x</a>")
            .contains("https://site.test/var/file.pdf"))
    }

    func testCommentsUnknownElementsAndStrayBrackets() {
        XCTAssertEqual(sanitizer.sanitize("<!-- hidden --><custom>text</custom>"), "text")
        XCTAssertEqual(sanitizer.sanitize("1 < 2 > 0"), "1 &lt; 2 &gt; 0")
        XCTAssertEqual(sanitizer.sanitize("<p><b>open"), "<p><b>open</b></p>")
        XCTAssertEqual(sanitizer.sanitize("<p>a</b></p>"), "<p>a</p>")
        XCTAssertEqual(sanitizer.sanitize("<p title=\"a\"b\">x</p>"), "<p title=\"a\">x</p>")
    }

    func testImagesAreLazyAndKeepOnlyTheirAttributes() {
        XCTAssertEqual(
            sanitizer.sanitize("<img src=\"https://cdn.test/a.jpg\" alt=\"A &quot;quote&quot;\" width=\"10\" height=\"x\">"),
            "<img src=\"https://cdn.test/a.jpg\" alt=\"A &quot;quote&quot;\" width=\"10\" loading=\"lazy\" decoding=\"async\">")
    }
}

final class WebhookVerifierTests: XCTestCase {
    let body = Array("{\"data\":{}}".utf8)

    func testAcceptsAValidSignature() {
        let now = Date()
        let timestamp = String(Int(now.timeIntervalSince1970))
        let signature = "sha256=" + WebhookVerifier.sign(secret: "k", timestamp: timestamp, body: body)
        XCTAssertNil(WebhookVerifier.verify(secret: "k", timestamp: timestamp, signature: signature, body: body, now: now))
    }

    func testAcceptsEitherValueDuringARotation() {
        let now = Date()
        let timestamp = String(Int(now.timeIntervalSince1970))
        let old = WebhookVerifier.sign(secret: "old", timestamp: timestamp, body: body)
        let new = WebhookVerifier.sign(secret: "new", timestamp: timestamp, body: body)
        let header = "sha256=\(new), sha256=\(old)"
        XCTAssertNil(WebhookVerifier.verify(secret: "old", timestamp: timestamp, signature: header, body: body, now: now))
        XCTAssertNil(WebhookVerifier.verify(secret: "new", timestamp: timestamp, signature: header, body: body, now: now))
    }

    func testRefusesWrongStaleAndMissing() {
        let now = Date()
        let timestamp = String(Int(now.timeIntervalSince1970))
        let signature = "sha256=" + WebhookVerifier.sign(secret: "k", timestamp: timestamp, body: body)
        XCTAssertEqual(
            WebhookVerifier.verify(secret: "other", timestamp: timestamp, signature: signature, body: body, now: now),
            .badSignature)
        XCTAssertEqual(
            WebhookVerifier.verify(secret: "k", timestamp: timestamp, signature: signature, body: body + [0x20], now: now),
            .badSignature)
        XCTAssertEqual(
            WebhookVerifier.verify(secret: "k", timestamp: timestamp, signature: signature, body: body,
                                   now: now.addingTimeInterval(301)),
            .staleTimestamp)
        XCTAssertEqual(WebhookVerifier.verify(secret: "k", timestamp: nil, signature: signature, body: body), .missing)
    }

    func testKnownVector() {
        // HMAC-SHA-256 with the key "secret" over "1700000000.{}", computed with Python's hmac module.
        XCTAssertEqual(
            WebhookVerifier.sign(secret: "secret", timestamp: "1700000000", body: Array("{}".utf8)),
            "b8569b78799ff9e3cbff0fc2d63a33a2b57f3282abd07c37ae5e8e7d79a5f163")
    }
}

final class CacheTests: XCTestCase {
    func entry(_ tags: [String]) -> CacheEntry {
        CacheEntry(body: Data("{}".utf8), etag: "W/\"1\"", tags: tags, freshUntil: Date().addingTimeInterval(60))
    }

    func testPurgeByTag() async {
        let cache = MemoryCache(maxEntries: 10)
        await cache.set("a", entry(["c1", "l2"]))
        await cache.set("b", entry(["c3"]))
        let purged = await cache.purge(tags: ["l2"])
        XCTAssertEqual(purged, 1)
        let a = await cache.get("a")
        let b = await cache.get("b")
        XCTAssertNil(a)
        XCTAssertNotNil(b)
    }

    func testEvictsTheOldest() async {
        let cache = MemoryCache(maxEntries: 2)
        await cache.set("a", entry(["x"]))
        await cache.set("b", entry(["x"]))
        await cache.set("c", entry(["x"]))
        let a = await cache.get("a")
        let count = await cache.count
        XCTAssertNil(a)
        XCTAssertEqual(count, 2)
        let purged = await cache.purge(tags: ["x"])
        XCTAssertEqual(purged, 2)
    }

    func testRedisCacheWhenAServerIsGiven() async throws {
        guard let url = ProcessInfo.processInfo.environment["REDIS_URL"] else {
            throw XCTSkip("REDIS_URL is not set")
        }
        let app = try await Application.make(.testing)
        app.redis.configuration = try RedisConfiguration(url: url)
        try await app.asyncBoot()
        let cache = RedisCache(app: app, prefix: "expswift-test-\(UUID().uuidString):")
        await cache.set("a", entry(["c1"]))
        await cache.set("b", entry(["c2"]))
        let a = await cache.get("a")
        XCTAssertEqual(a?.etag, "W/\"1\"")
        _ = await cache.purge(tags: ["c1"])
        let gone = await cache.get("a")
        let kept = await cache.get("b")
        XCTAssertNil(gone)
        XCTAssertNotNil(kept)
        await cache.purgeAll()
        let none = await cache.get("b")
        XCTAssertNil(none)
        try await app.asyncShutdown()
    }
}

final class SettingsTests: XCTestCase {
    func testBrandingRefusesUnsafeValues() {
        XCTAssertEqual(Branding(accentColor: "red; } body { display:none").accentColor, Branding.defaultAccent)
        XCTAssertEqual(Branding(accentColor: "#ABC").accentColor, "#abc")
        XCTAssertNil(Branding.safeURL("javascript:alert(1)"))
        XCTAssertEqual(Settings(baseURL: "https://x.test///").baseURL, "https://x.test")
    }

    func testAddressesAvoidReservedPaths() {
        let presenter = Presenter(settings: Settings())
        XCTAssertEqual(presenter.href(locationId: 2, urlAlias: ""), "/")
        XCTAssertEqual(presenter.href(locationId: 60, urlAlias: "news/hello"), "/news/hello")
        XCTAssertEqual(presenter.href(locationId: 61, urlAlias: "search/tips"), "/l/61")
        XCTAssertEqual(presenter.href(locationId: 62, urlAlias: nil), "/l/62")
    }
}
