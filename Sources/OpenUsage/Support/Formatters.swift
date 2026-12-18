import Foundation

/// Shared display formatters for live usage data: the mode-aware deadline/reset phrasing
/// (`deadlineLabel`, `resetRelativeLabel`, `resetAbsoluteLabel`), compact durations, and USD currency.
enum Formatters {
    static func currency(_ amount: Double, fractionDigits: Int = 2) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = "USD"
        f.locale = Locale(identifier: "en_US")
        f.maximumFractionDigits = fractionDigits
        f.minimumFractionDigits = fractionDigits
        // The fallback must also respect the requested precision: a raw "$\(amount)" would leak the
        // double's full decimals (e.g. "$180.168"), which is exactly the rounding glitch we're fixing.
        return f.string(from: amount as NSNumber) ?? "$\(String(format: "%.\(fractionDigits)f", amount))"
    }

    /// The app's compact month/day, e.g. "Jun 21" — localized, no year. Shared so every short calendar
    /// date (reset deadlines, the Usage Trend axis) reads the same and changes in one place.
    static func monthDayLabel(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// The one mode-aware deadline phrase, shared by every "<verb> + when" label (reset countdowns,
    /// run-out projections): `.relative` → "<prefix> in 2d 6h", `.absolute` → "<prefix> today at
    /// 5:30 PM" / "<prefix> tomorrow at 9:00 AM" / "<prefix> Feb 15 at 3:45 PM" (ported from the
    /// original's `formatResetAbsoluteLabel`; time uses the locale's 12/24-hour convention). An
    /// imminent deadline (≤5 min out relative, past-due absolute) collapses to "<prefix> soon".
    static func deadlineLabel(
        _ prefix: String,
        at date: Date,
        mode: ResetDisplayMode,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String? {
        guard let when = whenLabel(at: date, mode: mode, now: now, calendar: calendar) else { return nil }
        if when == imminent { return "\(prefix) \(when)" }
        switch mode {
        case .relative: return "\(prefix) in \(when)"
        case .absolute: return "\(prefix) \(when)"
        }
    }

    /// The verb-less "when" phrase shared by `deadlineLabel` (which prefixes a verb) and the
    /// reset-credit tooltip (which lists bare entries): `.relative` → "2d 6h" / `imminent`;
    /// `.absolute` → "today at 5:30 PM" / "tomorrow at 9:00 AM" / "Feb 15 at 3:45 PM" / `imminent`
    /// (past-due or ≤5 min out). `nil` only when the duration is non-finite.
    static func whenLabel(
        at date: Date,
        mode: ResetDisplayMode,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String? {
        switch mode {
        case .relative:
            let seconds = date.timeIntervalSince(now)
            if seconds <= 5 * 60 { return imminent }
            return duration(from: now, to: date, calendar: calendar)
        case .absolute:
            guard date.timeIntervalSince(now) > 0 else { return imminent }
            let dayDiff = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: now),
                to: calendar.startOfDay(for: date)
            ).day ?? 0
            // The wall-clock part honors the user's Auto/12h/24h time-format setting.
            let time = TimeFormatSetting.current.shortTime(date)
            if dayDiff <= 0 { return "today at \(time)" }
            if dayDiff == 1 { return "tomorrow at \(time)" }
            return "\(monthDayLabel(date)) at \(time)"
        }
    }

    /// The collapsed phrase for a deadline that's past-due or within ~5 minutes — too close to print a
    /// useful countdown. Shared so `deadlineLabel` and any bare-`whenLabel` caller agree on the wording.
    static let imminent = "soon"

    static func resetRelativeLabel(until resetsAt: Date, now: Date = Date()) -> String? {
        deadlineLabel("Resets", at: resetsAt, mode: .relative, now: now)
    }

    static func resetAbsoluteLabel(at resetsAt: Date, now: Date = Date(), calendar: Calendar = .current) -> String? {
        deadlineLabel("Resets", at: resetsAt, mode: .absolute, now: now, calendar: calendar)
    }

    /// The time from `start` to `end`, rounded up to the minute, in its largest unit and the next one
    /// down: "4h 12m", "2d 5h", "3mo 17d", "1y 2mo". Months and years are calendar ones, so a reset a
    /// month out reads "1mo" rather than "30d 0h"; a zero second unit is left out ("17d", not "17d 0h").
    static func duration(from start: Date, to end: Date, calendar: Calendar = .current) -> String? {
        let seconds = end.timeIntervalSince(start)
        guard seconds.isFinite, seconds > 0 else { return nil }
        let end = start.addingTimeInterval((seconds / 60).rounded(.up) * 60)
        let months = calendar.dateComponents([.year, .month], from: start, to: end)
        let monthsEnd = calendar.date(byAdding: months, to: start) ?? start
        return twoUnits(years: months.year ?? 0, months: months.month ?? 0,
                        minutes: end.timeIntervalSince(monthsEnd) / 60)
    }

    /// A fixed-length span ("Resets every 7d", "Last updated 3d ago") in days, hours and minutes — no
    /// calendar months, since a bare length has no start date to count them from. Same two-unit,
    /// no-zero-tail shape as `duration(from:to:)`.
    static func compactDuration(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        return twoUnits(years: 0, months: 0, minutes: (seconds / 60).rounded(.up))
    }

    private static func twoUnits(years: Int, months: Int, minutes: Double) -> String? {
        // A reset absurdly far off must not trap converting to Int.
        let minutes = minutes < Double(Int.max) ? Int(minutes.rounded()) : Int.max
        let parts = [
            (years, "y"), (months, "mo"),
            (minutes / (24 * 60), "d"), (minutes % (24 * 60) / 60, "h"), (minutes % 60, "m")
        ]
        guard let first = parts.firstIndex(where: { $0.0 > 0 }) else { return nil }
        return parts[first...].prefix(2).filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }.joined(separator: " ")
    }
}
