import Foundation

/// How clock times read in the notch: "22:49", or "10:49 PM" on a Mac set to 12-hour time.
public enum ClockStyle {
    /// The Mac's own setting: the region's habit, or the 24-hour switch in Date & Time settings.
    public static var usesTwentyFourHour: Bool {
        !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")
    }

    /// "HH:mm" or "h:mm a", for a date format.
    public static func timePattern(twentyFourHour: Bool = usesTwentyFourHour) -> String {
        twentyFourHour ? "HH:mm" : "h:mm a"
    }

    /// `date` in a fixed pattern, with English day and month names and "AM"/"PM" whatever the Mac's language.
    public static func string(_ date: Date, pattern: String, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = timeZone
        formatter.amSymbol = "AM"
        formatter.pmSymbol = "PM"
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
