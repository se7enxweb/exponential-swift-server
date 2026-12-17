// SPDX-License-Identifier: GPL-2.0-or-later

import ExponentialClient
import Foundation

/// Builds the pages from the gateway's answers: a content page (the content, its breadcrumbs and its children) and
/// a search page. Shared by the HTML routes and the JSON end points.
public struct PageService: Sendable {
    public let gateway: ContentGateway
    public let presenter: Presenter
    private let schema: SchemaMemo

    public init(gateway: ContentGateway, presenter: Presenter) {
        self.gateway = gateway
        self.presenter = presenter
        schema = SchemaMemo()
    }

    var settings: Settings { gateway.settings }

    /// The page of a content item. `page` is the page of its children (1 is the first).
    public func contentPage(_ fetched: Fetched<Content>, page: Int) async throws -> Fetched<ContentPageView> {
        let content = fetched.value
        let pageSize = settings.pageSize
        let page = max(1, page)

        async let childrenAnswer = gateway.children(
            of: content.location.id, offset: (page - 1) * pageSize, limit: pageSize)
        async let classOrder = fieldOrder(of: content.classIdentifier)
        let (breadcrumbs, crumbStatuses) = await breadcrumbs(for: content)
        let children = try await childrenAnswer
        let itemHref = presenter.href(locationId: content.location.id, urlAlias: content.location.urlAlias)

        let view = ContentPageView(
            item: presenter.summary(content),
            fields: presenter.fields(content, classOrder: await classOrder),
            breadcrumbs: breadcrumbs,
            children: children.value.items.map(presenter.summary),
            pagination: Presenter.pagination(total: children.value.total, page: page, pageSize: pageSize) { number in
                number == 1 ? itemHref : itemHref + "?page=\(number)"
            },
            metaDescription: presenter.metaDescription(content)
        )
        return Fetched(value: view, status: CacheStatus.combine([fetched.status, children.status] + crumbStatuses))
    }

    public func searchPage(query: String, page: Int) async throws -> Fetched<SearchView> {
        let pageSize = settings.pageSize
        let page = max(1, page)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Fetched(
                value: SearchView(query: "", items: [], pagination: Presenter.pagination(
                    total: 0, page: 1, pageSize: pageSize, link: { _ in "" })),
                status: .hit)
        }
        let answer = try await gateway.search(trimmed, offset: (page - 1) * pageSize, limit: pageSize)
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let view = SearchView(
            query: trimmed,
            items: answer.value.items.map(presenter.summary),
            pagination: Presenter.pagination(total: answer.value.total, page: page, pageSize: pageSize) { number in
                "/search?q=\(encoded)&page=\(number)"
            }
        )
        return Fetched(value: view, status: answer.status)
    }

    /// Home, then every location between the top of the site and the content (the content itself last, unlinked).
    func breadcrumbs(for content: Content) async -> ([LinkView], [CacheStatus]) {
        let ids = content.location.pathString.split(separator: "/").compactMap { Int($0) }
        var crumbs = [LinkView(name: settings.brand.name, href: "/")]
        guard content.location.id != settings.rootLocationId else { return ([], []) }
        guard let rootIndex = ids.firstIndex(of: settings.rootLocationId) else {
            crumbs.append(LinkView(name: content.name, href: ""))
            return (crumbs, [])
        }
        let ancestors = ids[(rootIndex + 1)...].filter { $0 != content.location.id }
        var statuses: [CacheStatus] = []
        for id in ancestors {
            if let answer = try? await gateway.location(id) {
                statuses.append(answer.status)
                crumbs.append(LinkView(
                    name: answer.value.name,
                    href: presenter.href(locationId: id, urlAlias: answer.value.location.urlAlias)))
            }
        }
        crumbs.append(LinkView(name: content.name, href: ""))
        return (crumbs, statuses)
    }

    /// The field order of a class, when the site shows class definitions to this reader. A refusal is remembered
    /// for ten minutes, so pages do not ask again each time.
    func fieldOrder(of classIdentifier: String) async -> [String]? {
        guard await schema.mayAsk() else { return nil }
        if let contentClass = await gateway.contentClass(classIdentifier) {
            return contentClass.fields.map(\.identifier)
        }
        await schema.refused()
        return nil
    }
}

/// Whether the class definitions are worth asking for.
actor SchemaMemo {
    private var refusedUntil: Date?

    func mayAsk() -> Bool {
        guard let refusedUntil else { return true }
        return Date() >= refusedUntil
    }

    func refused() {
        refusedUntil = Date().addingTimeInterval(600)
    }
}

/// The client's content type, named for files that also import Vapor (whose `Content` is a protocol).
public typealias ExpContent = ExponentialClient.Content
