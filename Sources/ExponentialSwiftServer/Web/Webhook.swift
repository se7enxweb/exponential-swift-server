// SPDX-License-Identifier: GPL-2.0-or-later

import Crypto
import Foundation

/// Checks the signature of a webhook request of Exponential:
/// `X-Exponential-Signature: sha256=<hex of HMAC-SHA-256(secret, timestamp + "." + body)>`, over the raw bytes of
/// the body, with `X-Exponential-Timestamp` no further than `tolerance` seconds from now. During a secret rotation
/// the header carries two values (`sha256=<new>, sha256=<old>`); either may match.
public enum WebhookVerifier {
    public enum Failure: String, Error, Sendable {
        case missing
        case staleTimestamp = "stale_timestamp"
        case badSignature = "bad_signature"
    }

    public static func verify(
        secret: String, timestamp: String?, signature: String?, body: [UInt8],
        now: Date = Date(), tolerance: TimeInterval = 300
    ) -> Failure? {
        guard let timestamp, let signature, let seconds = Double(timestamp.trimmingCharacters(in: .whitespaces)) else {
            return .missing
        }
        guard abs(now.timeIntervalSince1970 - seconds) <= tolerance else {
            return .staleTimestamp
        }
        let expected = sign(secret: secret, timestamp: timestamp.trimmingCharacters(in: .whitespaces), body: body)
        let candidates = signature.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        var matched = false
        for candidate in candidates where candidate.hasPrefix("sha256=") {
            // Every candidate is compared, in constant time, so the time taken does not tell which one matched.
            if constantTimeEqual(Array(candidate.dropFirst(7).lowercased().utf8), Array(expected.utf8)) {
                matched = true
            }
        }
        return matched ? nil : .badSignature
    }

    /// The hex HMAC-SHA-256 of `timestamp + "." + body`.
    public static func sign(secret: String, timestamp: String, body: [UInt8]) -> String {
        var message = Array(timestamp.utf8)
        message.append(UInt8(ascii: "."))
        message.append(contentsOf: body)
        let code = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: Array(secret.utf8)))
        return code.map { String(format: "%02x", $0) }.joined()
    }

    static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in 0..<a.count {
            difference |= a[index] ^ b[index]
        }
        return difference == 0
    }
}

/// The body of a webhook request (only what the server needs).
struct WebhookPayload: Decodable {
    struct Body: Decodable {
        var contentEvent: ContentEvent?
    }

    struct ContentEvent: Decodable {
        var id: String?
        var event: String
        var objectId: Int?
        var purgeTags: [String]?
    }

    var data: Body?
}

/// The delivery ids seen last, so that a retried delivery is purged once.
actor DeliveryMemory {
    private var seen: Set<String> = []
    private var order: [String] = []
    private let limit: Int

    init(limit: Int = 1000) {
        self.limit = limit
    }

    /// True the first time an id is seen.
    func remember(_ id: String) -> Bool {
        guard !seen.contains(id) else { return false }
        seen.insert(id)
        order.append(id)
        if order.count > limit {
            seen.remove(order.removeFirst())
        }
        return true
    }
}
