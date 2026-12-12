import Foundation

public struct UsageSample: Codable, Equatable, Sendable {
    public let at: Date
    public let percent: Double

    public init(at: Date, percent: Double) {
        self.at = at
        self.percent = percent
    }
}

/// When the 5-hour limit runs out at the pace of the last stretch of work.
public enum LimitForecast {
    public enum Outcome: Equatable, Sendable {
        /// Fewer than two readings at least five minutes apart in the recent stretch.
        case notEnoughData
        case alreadyAtLimit
        /// The pace is flat, or the window resets first.
        case notBeforeReset(resetsAt: Date?)
        case hitsLimit(at: Date)
    }

    /// Readings from the last `window` seconds; older ones describe a different pace.
    public static func forecast(samples: [UsageSample], resetsAt: Date?, now: Date, window: TimeInterval = 45 * 60) -> Outcome {
        let recent = samples.filter { now.timeIntervalSince($0.at) <= window && $0.at <= now }.sorted { $0.at < $1.at }
        guard let last = recent.last else { return .notEnoughData }
        if last.percent >= 100 { return .alreadyAtLimit }
        guard let first = recent.first, last.at.timeIntervalSince(first.at) >= 5 * 60 else { return .notEnoughData }
        let rate = (last.percent - first.percent) / last.at.timeIntervalSince(first.at)
        guard rate > 0 else { return .notBeforeReset(resetsAt: resetsAt) }
        let eta = last.at.addingTimeInterval((100 - last.percent) / rate)
        if let resetsAt, eta >= resetsAt { return .notBeforeReset(resetsAt: resetsAt) }
        return .hitsLimit(at: eta)
    }

    /// One line for the usage bar.
    public static func text(_ outcome: Outcome, twentyFourHour: Bool = ClockStyle.usesTwentyFourHour) -> String? {
        switch outcome {
        case .notEnoughData: return nil
        case .alreadyAtLimit: return "At the limit"
        case .notBeforeReset(let reset): return reset.map { "At this pace you won't hit it before \(StatusLineText.clock($0, twentyFourHour: twentyFourHour))" } ?? "At this pace you won't hit it"
        case .hitsLimit(let at): return "At this pace you'll hit it around \(StatusLineText.clock(at, twentyFourHour: twentyFourHour))"
        }
    }
}

/// The local calendar day, as stored in the ledger: "2026-12-05".
public enum LocalDay {
    public static func string(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
