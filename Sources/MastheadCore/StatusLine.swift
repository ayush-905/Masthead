import Foundation

/// The part of Claude Code's status line input Masthead uses: usage limits, model and cost.
public struct StatusLineInput: Decodable, Sendable {
    public let sessionId: String?
    public let cwd: String?
    public let model: Model?
    public let cost: Cost?
    public let rateLimits: RateLimits?
    public let contextWindow: ContextWindow?
    /// The pull request for the session's branch, when Claude Code knows one.
    public let pr: PullRequest?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case cwd
        case model
        case cost
        case rateLimits = "rate_limits"
        case contextWindow = "context_window"
        case pr
    }

    public struct PullRequest: Decodable, Sendable, Equatable {
        public let number: Int?
        public let url: String?
    }

    public struct Model: Decodable, Sendable {
        public let id: String?
        public let displayName: String?

        enum CodingKeys: String, CodingKey {
            case id
            case displayName = "display_name"
        }
    }

    public struct Cost: Decodable, Sendable {
        public let totalCostUsd: Double?

        enum CodingKeys: String, CodingKey {
            case totalCostUsd = "total_cost_usd"
        }
    }

    public struct RateLimits: Decodable, Sendable {
        public let fiveHour: UsageWindow?
        public let sevenDay: UsageWindow?

        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
        }
    }

    public struct ContextWindow: Decodable, Sendable {
        public let usedPercentage: Double?

        enum CodingKeys: String, CodingKey {
            case usedPercentage = "used_percentage"
        }
    }

    public static func decode(_ text: String) throws -> StatusLineInput {
        try JSONDecoder().decode(StatusLineInput.self, from: Data(text.utf8))
    }
}

/// One usage-limit window, e.g. the 5-hour one: percent used and when it resets.
public struct UsageWindow: Codable, Equatable, Sendable {
    public let usedPercent: Double
    public let resetsAt: Date?

    public init(usedPercent: Double, resetsAt: Date?) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }

    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percentage"
        case resetsAt = "resets_at"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Kept inside a sane range: these numbers come from outside and are turned into whole numbers for display.
        let percent = try container.decode(Double.self, forKey: .usedPercent)
        usedPercent = percent.isFinite ? min(max(percent, 0), 1000) : 0
        // The docs say epoch seconds; accept an ISO date too in case that changes.
        if let seconds = try? container.decode(Double.self, forKey: .resetsAt) {
            resetsAt = seconds.isFinite && (0...10_000_000_000).contains(seconds) ? Date(timeIntervalSince1970: seconds) : nil
        } else if let text = try? container.decode(String.self, forKey: .resetsAt) {
            resetsAt = ISO8601DateFormatter().date(from: text)
        } else {
            resetsAt = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(usedPercent, forKey: .usedPercent)
        try container.encodeIfPresent(resetsAt?.timeIntervalSince1970, forKey: .resetsAt)
    }
}

public enum StatusLineText {
    /// What our status line prints when it isn't wrapping another one, e.g. "5h 23% · resets 16:00 · 7d 41%".
    public static func text(for input: StatusLineInput, timeZone: TimeZone = .current, twentyFourHour: Bool = ClockStyle.usesTwentyFourHour) -> String {
        var parts: [String] = []
        if let window = input.rateLimits?.fiveHour {
            var text = "5h \(window.usedPercent.wholeNumber)%"
            if let reset = window.resetsAt { text += " · resets \(clock(reset, timeZone: timeZone, twentyFourHour: twentyFourHour))" }
            parts.append(text)
        }
        if let window = input.rateLimits?.sevenDay {
            parts.append("7d \(window.usedPercent.wholeNumber)%")
        }
        return parts.joined(separator: " · ")
    }

    /// "22:49" today, "Thu 11:56" on another day; "10:49 PM" and "Thu 11:56 AM" on a 12-hour Mac.
    public static func clock(_ date: Date, timeZone: TimeZone = .current, twentyFourHour: Bool = ClockStyle.usesTwentyFourHour, now: Date = Date()) -> String {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        let time = ClockStyle.timePattern(twentyFourHour: twentyFourHour)
        return ClockStyle.string(date, pattern: calendar.isDate(date, inSameDayAs: now) ? time : "EEE \(time)", timeZone: timeZone)
    }
}
