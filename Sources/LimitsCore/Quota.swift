import Foundation
import CoreFoundation

public enum LimitsFailure: Error, Equatable, Sendable {
    case launch, authorization, unavailable, temporary, incompatible

    var pausesAutomaticUpdates: Bool {
        switch self {
        case .launch, .authorization, .incompatible: true
        case .unavailable, .temporary: false
        }
    }
}

public struct QuotaWindow: Equatable, Sendable, Identifiable {
    public enum Position: String, Sendable { case primary, secondary }
    public let id: Position
    public let remaining: Double
    public let durationMinutes: Int?
    public let reset: Date?
}

public struct QuotaSnapshot: Equatable, Sendable {
    public let windows: [QuotaWindow]
    public let receivedAt: Date
}

// Dynamic JSON is confined to the wire boundary so one invalid window cannot
// prevent decoding its sibling and null can be distinguished from absence.
struct WireProtocol {
    static func object(from line: Data) throws -> [String: Any] {
        guard let value = try? JSONSerialization.jsonObject(with: line),
              let object = value as? [String: Any] else { throw LimitsFailure.incompatible }
        return object
    }

    static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    static func result(from message: [String: Any], isQuotaRequest: Bool) throws -> [String: Any] {
        if let rawError = message["error"] {
            guard message["result"] == nil, let error = rawError as? [String: Any],
                  let code = number(error["code"]), let text = error["message"] as? String else {
                throw LimitsFailure.incompatible
            }
            if isQuotaRequest && code == -32600 && text == "codex account authentication required to read rate limits" {
                throw LimitsFailure.authorization
            }
            switch code {
            case -32700, -32600, -32601, -32602: throw LimitsFailure.incompatible
            default: throw LimitsFailure.temporary
            }
        }
        guard let result = message["result"] as? [String: Any] else { throw LimitsFailure.incompatible }
        return result
    }

    static func snapshot(from result: [String: Any], receivedAt: Date) throws -> QuotaSnapshot {
        var selected = result["rateLimits"]
        if let rawMap = result["rateLimitsByLimitId"], !(rawMap is NSNull) {
            guard let map = rawMap as? [String: Any] else { throw LimitsFailure.incompatible }
            if let codex = map["codex"] { selected = codex }
        }
        guard let selected, !(selected is NSNull) else { throw LimitsFailure.unavailable }
        guard let bucket = selected as? [String: Any] else { throw LimitsFailure.incompatible }
        var windows: [QuotaWindow] = []
        var invalid = false
        for position in [QuotaWindow.Position.primary, .secondary] {
            guard let entry = bucket[position.rawValue], !(entry is NSNull) else { continue }
            guard let window = entry as? [String: Any],
                  let used = number(window["usedPercent"]), (0...100).contains(used) else {
                invalid = true
                continue
            }
            let duration = number(window["windowDurationMins"]).flatMap { Int(exactly: $0) }.flatMap { $0 > 0 ? $0 : nil }
            let reset = number(window["resetsAt"]).map(Date.init(timeIntervalSince1970:))
            windows.append(.init(id: position, remaining: 100 - used, durationMinutes: duration, reset: reset))
        }
        guard !windows.isEmpty else { throw invalid ? LimitsFailure.incompatible : LimitsFailure.unavailable }
        return QuotaSnapshot(windows: windows, receivedAt: receivedAt)
    }
}
