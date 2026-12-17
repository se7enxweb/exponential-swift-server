// SPDX-License-Identifier: GPL-2.0-or-later

@testable import ExponentialSwiftServer
import XCTVapor

/// The server against the mock site: pages, JSON, cache, webhook, health.
final class AppTests: XCTestCase {
    var site: MockSite!
    var app: Application!

    override func setUp() async throws {
        site = try await MockSite.start()
        app = try await makeApp()
    }

    override func tearDown() async throws {
        try await app?.asyncShutdown()
        try await site?.stop()
        app = nil
        site = nil
    }

    private func makeApp(cacheTTL: Int = 60) async throws -> Application {
        let app = try await Application.make(.testing)
        try await configure(app, settings: Settings(
            baseURL: site.baseURL,
            preferredImageAlias: "large",
            cacheTTL: cacheTTL,
            webhookSecret: "s3cret",
            brand: Branding(name: "Test Site", tagline: "A tagline", accentColor: "#ff6600")
        ))
        return app
    }

    // MARK: Pages

    func testHomeRendersTheTopAndItsChildrenSafely() async throws {
        do {
            let response = try await app.sendRequest(.GET, "/")
            XCTAssertEqual(response.status, .ok)
            let html = response.body.string
            XCTAssertTrue(html.contains("Test Site"))
            XCTAssertTrue(html.contains("Welcome to the mock site"))
            XCTAssertTrue(html.contains("href=\"/news\""), "the child links to its URL alias")
            XCTAssertTrue(html.contains("href=\"/news/hello\""), "a link to the site is rewritten to this server")
            XCTAssertFalse(html.contains("<script"))
            XCTAssertFalse(html.contains("onclick"))
            XCTAssertFalse(html.contains("onerror"))
            XCTAssertFalse(html.contains("javascript:"))
            XCTAssertFalse(html.contains("a comment"))
            XCTAssertEqual(response.headers.first(name: "X-Cache"), "MISS")
            XCTAssertNotNil(response.headers.first(name: .eTag))
        }
    }

    func testContentPageByURLAlias() async throws {
        do {
            let response = try await app.sendRequest(.GET, "/news/hello")
            XCTAssertEqual(response.status, .ok)
            let html = response.body.string
            XCTAssertTrue(html.contains("<h1>Hello world</h1>"))
            XCTAssertTrue(html.contains("<a href=\"/news\">News</a>"), "breadcrumbs name the folder")
            XCTAssertTrue(html.contains("hello_large.jpg"), "the preferred image alias is used")
            XCTAssertTrue(html.contains("<strong>bold</strong>"))
            XCTAssertFalse(html.contains("<iframe"))
            XCTAssertTrue(html.contains("href=\"/l/72\""), "relations link to their location")
            XCTAssertTrue(html.contains("An article for the tests."), "the meta description comes from metadata")
        }
    }

    func testContentPageByLocationIdAndNotFound() async throws {
        do {
            let response = try await app.sendRequest(.GET, "/l/60")
            XCTAssertEqual(response.status, .ok)
            XCTAssertTrue(response.body.string.contains("Hello world"))
        }
        do {
            let response = try await app.sendRequest(.GET, "/l/999")
            XCTAssertEqual(response.status, .notFound)
            XCTAssertTrue(response.body.string.contains("There is no content at this address."))
        }
        do {
            let response = try await app.sendRequest(.GET, "/no/such/page")
            XCTAssertEqual(response.status, .notFound)
        }
    }

    func testSearch() async throws {
        do {
            let response = try await app.sendRequest(.GET, "/search?q=hello")
            XCTAssertEqual(response.status, .ok)
            let html = response.body.string
            XCTAssertTrue(html.contains("1 results"))
            XCTAssertTrue(html.contains("href=\"/news/hello\""))
        }
        do {
            let response = try await app.sendRequest(.GET, "/search")
            XCTAssertEqual(response.status, .ok)
            XCTAssertTrue(response.body.string.contains("Type a word"))
        }
    }

    func testAboutPageListsTheDocumentationFirst() async throws {
        do {
            let response = try await app.sendRequest(.GET, "/about")
            XCTAssertEqual(response.status, .ok)
            let html = response.body.string
            let doc = try XCTUnwrap(html.range(of: "doc.exponential.earth"))
            let ezpedia = try XCTUnwrap(html.range(of: "eZpedia"))
            XCTAssertLessThan(doc.lowerBound, ezpedia.lowerBound)
            XCTAssertTrue(html.contains("exponential-app"))
            XCTAssertTrue(html.contains("6.0.15"), "the kernel version of the site")
        }
    }

    func testBrandStylesheet() async throws {
        do {
            let response = try await app.sendRequest(.GET, "/brand.css")
            XCTAssertEqual(response.status, .ok)
            XCTAssertTrue(response.body.string.contains("--accent: #ff6600"))
        }
    }

    // MARK: JSON

    func testBFFLocation() async throws {
        do {
            let response = try await app.sendRequest(.GET, "/bff/v1/locations/60")
            XCTAssertEqual(response.status, .ok)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(response.body.string.utf8)) as? [String: Any])
            let data = try XCTUnwrap(json["data"] as? [String: Any])
            let item = try XCTUnwrap(data["item"] as? [String: Any])
            XCTAssertEqual(item["name"] as? String, "Hello world")
            XCTAssertEqual(item["href"] as? String, "/news/hello")
            XCTAssertEqual((data["breadcrumbs"] as? [Any])?.count, 3)
            let fields = try XCTUnwrap(data["fields"] as? [[String: Any]])
            XCTAssertTrue(fields.contains { $0["kind"] as? String == "richtext" })
            XCTAssertFalse(response.body.string.contains("<iframe"))
            XCTAssertEqual(json["cache"] as? String, "MISS")
        }
        do {
            let response = try await app.sendRequest(.GET, "/bff/v1/locations/999")
            XCTAssertEqual(response.status, .notFound)
            XCTAssertEqual(response.headers.contentType?.subType, "problem+json")
        }
    }

    func testBFFSearchAndResolve() async throws {
        do {
            let response = try await app.sendRequest(.GET, "/bff/v1/search?q=news")
            XCTAssertEqual(response.status, .ok)
            XCTAssertTrue(response.body.string.contains("\"total\":1"))
        }
        do {
            let response = try await app.sendRequest(.GET, "/bff/v1/resolve?path=/news")
            XCTAssertEqual(response.status, .ok)
            XCTAssertTrue(response.body.string.contains("\"name\":\"News\""))
        }
    }

    // MARK: Cache

    func testFreshAnswersComeFromTheCache() async throws {
        do {
            let response = try await app.sendRequest(.GET, "/l/60")
            XCTAssertEqual(response.headers.first(name: "X-Cache"), "MISS")
        }
        let asked = await site.state.count("location/60")
        do {
            let response = try await app.sendRequest(.GET, "/l/60")
            XCTAssertEqual(response.headers.first(name: "X-Cache"), "HIT")
        }
        let askedAgain = await site.state.count("location/60")
        XCTAssertEqual(asked, askedAgain, "a fresh answer does not reach the site")
    }

    func testStaleAnswersAreRevalidatedWithTheirETag() async throws {
        try await app.asyncShutdown()
        app = try await makeApp(cacheTTL: 0)
        do {
            let response = try await app.sendRequest(.GET, "/l/60")
            XCTAssertEqual(response.status, .ok)
        }
        do {
            let response = try await app.sendRequest(.GET, "/l/60")
            XCTAssertEqual(response.status, .ok)
            XCTAssertEqual(response.headers.first(name: "X-Cache"), "REVALIDATED")
        }
        let notModified = await site.state.notModified
        XCTAssertGreaterThan(notModified, 0)

        // A new revision on the site: the next request sees it.
        await site.state.bump()
        do {
            let response = try await app.sendRequest(.GET, "/l/60")
            XCTAssertTrue(response.body.string.contains("revision 2"))
        }
    }

    func testStaleAnswersAreServedWhenTheSiteIsDown() async throws {
        try await app.asyncShutdown()
        app = try await makeApp(cacheTTL: 0)
        do {
            let response = try await app.sendRequest(.GET, "/l/60")
            XCTAssertEqual(response.status, .ok)
        }
        await site.state.setDown(true)
        do {
            let response = try await app.sendRequest(.GET, "/l/60")
            XCTAssertEqual(response.status, .ok)
            XCTAssertEqual(response.headers.first(name: "X-Cache"), "STALE")
        }
        do {
            let response = try await app.sendRequest(.GET, "/l/58")
            XCTAssertEqual(response.status, .badGateway, "nothing cached and the site is down")
        }
    }

    func testPagesAnswer304ToTheirETag() async throws {
        let first = try await app.sendRequest(.GET, "/news")
        let etag = first.headers.first(name: .eTag) ?? ""
        XCTAssertFalse(etag.isEmpty)
        do {
            let response = try await app.sendRequest(.GET, "/news", headers: ["If-None-Match": etag])
            XCTAssertEqual(response.status, .notModified)
            XCTAssertTrue(response.body.string.isEmpty)
        }
    }

    // MARK: Webhook

    private func signedHeaders(_ body: String, secret: String = "s3cret", at time: Date = Date()) -> HTTPHeaders {
        let timestamp = String(Int(time.timeIntervalSince1970))
        let signature = WebhookVerifier.sign(secret: secret, timestamp: timestamp, body: Array(body.utf8))
        return [
            "Content-Type": "application/json",
            "X-Exponential-Timestamp": timestamp,
            "X-Exponential-Signature": "sha256=\(signature)",
            "X-Exponential-Event": "publish",
            "X-Exponential-Delivery": UUID().uuidString,
        ]
    }

    private func event(_ kind: String, tags: [String]) -> String {
        let tagList = tags.map { "\"\($0)\"" }.joined(separator: ",")
        return """
        {"data":{"contentEvent":{"id":"1-a","event":"\(kind)","objectId":59,"purgeTags":[\(tagList)]}},\
        "extensions":{"schema":"exp-graphql-webhook/1","webhook":"swift","delivery":"d","attempt":1}}
        """
    }

    func testWebhookPurgesByTag() async throws {
        _ = try await app.sendRequest(.GET, "/l/60")
        do {
            let response = try await app.sendRequest(.GET, "/l/60")
            XCTAssertEqual(response.headers.first(name: "X-Cache"), "HIT")
        }
        let payload = event("update", tags: ["c59", "l60", "pl58"])
        do {
            let response = try await app.sendRequest(.POST, "/hooks/exponential", headers: signedHeaders(payload), body: ByteBuffer(string: payload))
            XCTAssertEqual(response.status, .noContent)
        }
        do {
            let response = try await app.sendRequest(.GET, "/l/60")
            XCTAssertNotEqual(response.headers.first(name: "X-Cache"), "HIT", "the purged answer is read again")
        }
    }

    func testWebhookClearPurgesEverything() async throws {
        _ = try await app.sendRequest(.GET, "/l/58")
        let payload = event("clear", tags: ["ez-all"])
        do {
            let response = try await app.sendRequest(.POST, "/hooks/exponential", headers: signedHeaders(payload), body: ByteBuffer(string: payload))
            XCTAssertEqual(response.status, .noContent)
        }
        do {
            let response = try await app.sendRequest(.GET, "/l/58")
            XCTAssertEqual(response.headers.first(name: "X-Cache"), "MISS")
        }
    }

    func testWebhookRefusesBadSignaturesAndOldTimestamps() async throws {
        let payload = event("publish", tags: ["c59"])
        do {
            let response = try await app.sendRequest(.POST, "/hooks/exponential", headers: signedHeaders(payload, secret: "wrong"), body: ByteBuffer(string: payload))
            XCTAssertEqual(response.status, .unauthorized)
        }
        let old = Date().addingTimeInterval(-3600)
        do {
            let response = try await app.sendRequest(.POST, "/hooks/exponential", headers: signedHeaders(payload, at: old), body: ByteBuffer(string: payload))
            XCTAssertEqual(response.status, .unauthorized)
        }
        do {
            let response = try await app.sendRequest(.POST, "/hooks/exponential", body: ByteBuffer(string: payload))
            XCTAssertEqual(response.status, .unauthorized)
        }
    }

    // MARK: Health

    func testHealth() async throws {
        do {
            let response = try await app.sendRequest(.GET, "/healthz")
            XCTAssertEqual(response.status, .ok)
            XCTAssertTrue(response.body.string.contains("\"status\":\"ok\""))
            XCTAssertEqual(response.headers.first(name: .cacheControl), "no-store")
        }
        do {
            let response = try await app.sendRequest(.GET, "/readyz")
            XCTAssertEqual(response.status, .ok)
            XCTAssertTrue(response.body.string.contains("6.0.15"))
        }
        await site.state.setDown(true)
        try await app.asyncShutdown()
        app = try await makeApp()
        do {
            let response = try await app.sendRequest(.GET, "/readyz")
            XCTAssertEqual(response.status, .serviceUnavailable)
        }
    }
}
