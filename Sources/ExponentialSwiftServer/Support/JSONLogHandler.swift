// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Logging

/// One JSON object per line on standard output (`LOG_FORMAT=json`), for log collectors:
/// `{"ts":"…","level":"info","label":"…","msg":"request","method":"GET","path":"/","status":"200",…}`.
public struct JSONLogHandler: LogHandler {
    public var logLevel: Logger.Level
    public var metadata: Logger.Metadata = [:]
    private let label: String
    private static let lock = NSLock()

    public init(label: String, level: Logger.Level = .info) {
        self.label = label
        logLevel = level
    }

    public subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    public func log(
        level: Logger.Level, message: Logger.Message, metadata explicit: Logger.Metadata?, source: String,
        file: String, function: String, line: UInt
    ) {
        var record: [String: String] = [
            "ts": ISO8601DateFormatter().string(from: Date()),
            "level": level.rawValue,
            "label": label,
            "msg": message.description,
        ]
        for (key, value) in metadata.merging(explicit ?? [:], uniquingKeysWith: { _, new in new }) {
            record[key] = "\(value)"
        }
        guard var data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        Self.lock.lock()
        FileHandle.standardOutput.write(data)
        Self.lock.unlock()
    }
}
