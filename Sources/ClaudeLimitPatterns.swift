import Foundation

/// A parsed match of a Claude Code "usage limit reached" banner: which scope
/// hit its limit, and (if the banner names one) the reset time that follows.
struct LimitMatch: Equatable {
    var scope: LimitScope
    var resetsAt: Date?
}

/// Centralized regex patterns for detecting Claude Code's limit-reached
/// banners in terminal output.
///
/// **Drift warning (spec §10.3):** banner wording changes across Claude Code
/// CLI versions. Every regex the app uses to detect a "usage limit reached"
/// state lives in this one file, so a wording change is a one-file diff.
/// Tests use fixture strings (not live CLI output) so they stay
/// deterministic across CLI updates.
enum ClaudeLimitPatterns {
    /// Scans `text` (typically the last N lines of terminal output) for a
    /// Claude Code "usage limit reached" banner.
    ///
    /// Returns `nil` when no banner is present — including "approaching"
    /// warnings, which are a caution, not a hit. Scope patterns are
    /// line-anchored (`^\s*(?:✗\s*)?...`, matched with `.anchorsMatchLines`)
    /// so a banner phrase embedded mid-line — e.g. inside a code block or
    /// quoted string the user typed — does not false-positive.
    ///
    /// `now`/`calendar` are always supplied by the caller; this function
    /// never reads the wall clock, so reset-time math stays deterministic
    /// and testable.
    static func match(in text: String, now: Date, calendar: Calendar) -> LimitMatch? {
        guard let scope = matchScope(in: text) else { return nil }
        let resetsAt = matchResetsAt(in: text, now: now, calendar: calendar)
        return LimitMatch(scope: scope, resetsAt: resetsAt)
    }

    // MARK: - Scope patterns (line-anchored; checked in precedence order model > week > session)

    /// Optional leading whitespace and an optional "✗ " status marker some
    /// Claude Code CLI versions prefix limit banners with.
    private static let linePrefix = #"^\s*(?:✗\s*)?"#

    /// `Opus usage limit reached`, `Claude Opus 4.8 usage limit reached`,
    /// `Opus usage limit reached — switching to Sonnet`. Captures the model
    /// family name in group 1.
    private static let modelPattern = try! NSRegularExpression(
        pattern: linePrefix + #"(?:Claude\s+)?(Opus|Sonnet|Haiku)(?:\s+[\d.]+)?\s+usage limit reached\b"#,
        options: [.anchorsMatchLines, .caseInsensitive]
    )

    /// `You've reached your weekly usage limit`.
    private static let weekPattern = try! NSRegularExpression(
        pattern: linePrefix + #"You(?:'|’)ve reached your weekly usage limit\b"#,
        options: [.anchorsMatchLines, .caseInsensitive]
    )

    /// `You've reached your usage limit`, `5-hour limit reached`.
    private static let sessionPattern = try! NSRegularExpression(
        pattern: linePrefix + #"(?:You(?:'|’)ve reached your usage limit\b|\d+-hour limit reached\b)"#,
        options: [.anchorsMatchLines, .caseInsensitive]
    )

    private static func matchScope(in text: String) -> LimitScope? {
        let full = NSRange(text.startIndex..<text.endIndex, in: text)

        // Precedence: model > week > session. A banner that names a specific
        // model (e.g. "Opus usage limit reached") is more specific than a
        // generic weekly/session banner, so it's checked first.
        if let m = modelPattern.firstMatch(in: text, options: [], range: full),
           let modelRange = Range(m.range(at: 1), in: text) {
            return .model(text[modelRange].lowercased())
        }
        if weekPattern.firstMatch(in: text, options: [], range: full) != nil {
            return .week
        }
        if sessionPattern.firstMatch(in: text, options: [], range: full) != nil {
            return .session
        }
        return nil
    }

    // MARK: - Reset-time patterns (not line-anchored; the "resets ..." clause
    // typically trails the scope clause after a separator like "·" or "∙")

    /// `resets at 3am`, `resets 11:30pm`, `resets at 3am (America/New_York)`.
    /// Any trailing text (e.g. a parenthesized timezone name) is ignored —
    /// this parses the hour/minute only and resolves it against the
    /// caller-supplied `calendar`, it does not perform timezone conversion.
    private static let resetTimePattern = try! NSRegularExpression(
        pattern: #"resets\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b"#,
        options: [.caseInsensitive]
    )

    /// `resets Jul 12` — month name + day-of-month, no time-of-day given.
    private static let resetDatePattern = try! NSRegularExpression(
        pattern: #"resets\s+([A-Za-z]{3,9})\s+(\d{1,2})\b"#,
        options: [.caseInsensitive]
    )

    private static let monthNumbers: [String: Int] = [
        "jan": 1, "january": 1,
        "feb": 2, "february": 2,
        "mar": 3, "march": 3,
        "apr": 4, "april": 4,
        "may": 5,
        "jun": 6, "june": 6,
        "jul": 7, "july": 7,
        "aug": 8, "august": 8,
        "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10,
        "nov": 11, "november": 11,
        "dec": 12, "december": 12,
    ]

    private static func matchResetsAt(in text: String, now: Date, calendar: Calendar) -> Date? {
        let full = NSRange(text.startIndex..<text.endIndex, in: text)

        // Time-of-day form is checked first: "resets at 3am (...)" must not
        // fall through to the looser month/day pattern.
        if let m = resetTimePattern.firstMatch(in: text, options: [], range: full),
           let hourRange = Range(m.range(at: 1), in: text),
           let meridiemRange = Range(m.range(at: 3), in: text) {
            guard var hour = Int(text[hourRange]), hour >= 1, hour <= 12 else { return nil }
            var minute = 0
            if m.range(at: 2).location != NSNotFound, let minuteRange = Range(m.range(at: 2), in: text) {
                minute = Int(text[minuteRange]) ?? 0
            }
            guard minute >= 0, minute < 60 else { return nil }
            let meridiem = text[meridiemRange].lowercased()
            if meridiem == "pm", hour != 12 { hour += 12 }
            if meridiem == "am", hour == 12 { hour = 0 }
            return nextOccurrence(hour: hour, minute: minute, after: now, calendar: calendar)
        }

        if let m = resetDatePattern.firstMatch(in: text, options: [], range: full),
           let monthRange = Range(m.range(at: 1), in: text),
           let dayRange = Range(m.range(at: 2), in: text),
           let month = monthNumbers[text[monthRange].lowercased()],
           let day = Int(text[dayRange]), day >= 1, day <= 31 {
            var components = calendar.dateComponents([.year], from: now)
            components.month = month
            components.day = day
            components.hour = 0
            components.minute = 0
            components.second = 0
            return calendar.date(from: components)
        }

        return nil
    }

    /// The next `hour:minute` strictly after `now` — today if that time
    /// hasn't happened yet, otherwise the same time tomorrow.
    private static func nextOccurrence(hour: Int, minute: Int, after now: Date, calendar: Calendar) -> Date? {
        var components = calendar.dateComponents([.year, .month, .day], from: now)
        components.hour = hour
        components.minute = minute
        components.second = 0
        guard let candidate = calendar.date(from: components) else { return nil }
        if candidate > now {
            return candidate
        }
        return calendar.date(byAdding: .day, value: 1, to: candidate)
    }
}
