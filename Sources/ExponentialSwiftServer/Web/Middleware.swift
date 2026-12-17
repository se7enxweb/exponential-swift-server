// SPDX-License-Identifier: GPL-2.0-or-later

import Crypto
import Foundation
import Vapor

/// Gives every successful GET answer with a body a weak ETag (a hash of the body) and answers 304 Not Modified when
/// the browser or the app already has it.
struct ETagMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let response = try await next.respond(to: request)
        guard request.method == .GET || request.method == .HEAD, response.status == .ok,
              response.headers.first(name: .eTag) == nil, let buffer = response.body.buffer else {
            return response
        }
        let digest = SHA256.hash(data: Array(buffer.readableBytesView))
        let etag = "W/\"" + digest.prefix(12).map { String(format: "%02x", $0) }.joined() + "\""
        response.headers.replaceOrAdd(name: .eTag, value: etag)
        let sent = request.headers[.ifNoneMatch].flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if sent.contains(etag) || sent.contains("*") {
            let notModified = Response(status: .notModified, headers: response.headers)
            notModified.headers.remove(name: .contentLength)
            return notModified
        }
        return response
    }
}

/// One log line per request: method, path, status, duration and how the content was obtained (`X-Cache`).
struct RequestLogMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            let response = try await next.respond(to: request)
            log(request, status: response.status.code, cache: response.headers.first(name: "X-Cache"), start: start)
            return response
        } catch {
            let status = (error as? any AbortError)?.status.code ?? 500
            log(request, status: status, cache: nil, start: start)
            throw error
        }
    }

    private func log(_ request: Request, status: UInt, cache: String?, start: UInt64) {
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        var metadata: Logger.Metadata = [
            "method": "\(request.method.rawValue)",
            "path": "\(request.url.path)",
            "status": "\(status)",
            "duration_ms": "\(String(format: "%.1f", milliseconds))",
        ]
        if let cache { metadata["cache"] = "\(cache)" }
        request.logger.log(level: status >= 500 ? .error : .info, "request", metadata: metadata)
    }
}

/// Security and caching headers on every answer.
struct HeadersMiddleware: AsyncMiddleware {
    let cacheTTL: Int

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let response = try await next.respond(to: request)
        let headers = [
            ("X-Content-Type-Options", "nosniff"),
            ("Referrer-Policy", "strict-origin-when-cross-origin"),
            ("X-Frame-Options", "SAMEORIGIN"),
            ("Content-Security-Policy",
             "default-src 'self'; img-src 'self' https: data:; style-src 'self'; script-src 'none'; "
                + "frame-ancestors 'self'; base-uri 'self'; form-action 'self'"),
        ]
        for (name, value) in headers where !response.headers.contains(name: name) {
            response.headers.replaceOrAdd(name: name, value: value)
        }
        if !response.headers.contains(name: .cacheControl) {
            let path = request.url.path
            let value = path.hasPrefix("/hooks") || path == "/healthz" || path == "/readyz" || response.status != .ok
                ? "no-store" : "public, max-age=\(cacheTTL)"
            response.headers.replaceOrAdd(name: .cacheControl, value: value)
        }
        return response
    }
}

/// Errors as pages for browsers and as RFC 9457 problems for the JSON end points.
struct ErrorPageMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        do {
            return try await next.respond(to: request)
        } catch {
            let (status, detail) = Self.describe(error)
            if status.code >= 500 {
                request.logger.error("request failed", metadata: ["error": "\(String(reflecting: error))"])
            }
            if request.url.path.hasPrefix("/bff/") || request.url.path.hasPrefix("/hooks/") {
                let problem = ProblemBody(title: status.reasonPhrase, status: Int(status.code), detail: detail)
                let response = Response(status: status)
                try response.content.encode(problem, as: .json)
                response.headers.contentType = HTTPMediaType(type: "application", subType: "problem+json")
                return response
            }
            let context = ErrorContext(
                page: PageContext.make(request, title: status.reasonPhrase),
                status: Int(status.code), title: status.reasonPhrase, detail: detail)
            return htmlResponse(try await request.view.render("error", context), status: status)
        }
    }

    static func describe(_ error: any Error) -> (HTTPResponseStatus, String?) {
        switch error {
        case let upstream as UpstreamError:
            switch upstream {
            case .notFound:
                return (.notFound, "There is no content at this address.")
            case let .rejected(code, detail):
                return code == 401 || code == 403
                    ? (.notFound, "There is no content at this address.")
                    : (.badGateway, detail ?? "The site refused the request (HTTP \(code)).")
            case .unavailable:
                return (.badGateway, "The content site cannot be reached right now. Please try again shortly.")
            }
        case let abort as any AbortError:
            return (abort.status, abort.reason)
        default:
            return (.internalServerError, nil)
        }
    }
}

struct ProblemBody: Content {
    var type = "about:blank"
    var title: String
    var status: Int
    var detail: String?
}

struct ErrorContext: Encodable {
    var page: PageContext
    var status: Int
    var title: String
    var detail: String?
}

/// A rendered template as an HTML answer.
func htmlResponse(_ view: View, status: HTTPResponseStatus = .ok) -> Response {
    var headers = HTTPHeaders()
    headers.contentType = .html
    return Response(status: status, headers: headers, body: .init(buffer: view.data))
}
