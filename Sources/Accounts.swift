// Usage numbers per account, and the stored last-seen numbers of accounts that aren't checked right now.

import Foundation

// MARK: - Model

struct Limit: Identifiable, Codable {
    let id: String
    let label: String
    let used: Double
    let resetsAt: Date?
    let window: TimeInterval
    /// Set on a stored limit whose window has reset since it was last read. Its usage since
    /// then is unknown: something else (the CLI, t3code) may have spent it.
    var wasResetAt: Date? = nil

    var left: Double { max(0, 100 - used) }

    /// Usage you'd be at if spending evenly over the window.
    func expected(at now: Date) -> Double? {
        guard let resetsAt else { return nil }
        let elapsed = window - resetsAt.timeIntervalSince(now)
        return min(100, max(0, elapsed / window * 100))
    }

    func paceText(at now: Date) -> String? {
        guard let expected = expected(at: now) else { return nil }
        let d = used - expected
        if abs(d) < 2 { return "On pace" }
        return String(format: "%.0f%% %@", abs(d), d > 0 ? "in deficit" : "in reserve")
    }

    func inDeficit(at now: Date) -> Bool { (expected(at: now).map { used - $0 >= 2 }) ?? false }

    /// How worried to look, 0...1, for the bar color. Grows with where the current rate would end
    /// the window (fine up to 100%, full at 160%), faded in over its first 10% while the rate is
    /// still jumpy, and as the limit runs low (full at 5% left).
    func severity(at now: Date) -> Double {
        let low = (25 - left) / 20
        guard let expected = expected(at: now), expected > 0 else { return min(1, max(0, low)) }
        let projected = used / (expected / 100)
        let pace = min(1, (projected - 100) / 60) * min(1, expected / 10)
        return min(1, max(0, pace, low))
    }

    /// Only set when the average rate so far would hit the limit before the reset.
    func runsOut(at now: Date) -> String? {
        guard let resetsAt else { return nil }
        let elapsed = window - resetsAt.timeIntervalSince(now)
        guard used > 0, elapsed > 300, inDeficit(at: now) else { return nil }  // keep in line with the pace text
        let runout = elapsed * (100 - used) / used
        guard runout < resetsAt.timeIntervalSince(now) else { return nil }
        return "Runs out in \(relative(now.addingTimeInterval(runout), now: now))"
    }

    /// A stored value brought up to date: once the reset time has passed, the old usage is void.
    func aged(at now: Date) -> Limit {
        guard let resetsAt, resetsAt <= now else { return self }
        return Limit(id: id, label: label, used: 0, resetsAt: nil, window: window, wasResetAt: resetsAt)
    }
}

extension Limit {
    static let kinds: [(String, String, TimeInterval)] = [
        ("five_hour", "Session", 5 * 3600),
        ("seven_day", "Weekly", 7 * 86400),
        ("seven_day_opus", "Weekly · Opus", 7 * 86400),
        ("seven_day_sonnet", "Weekly · Sonnet", 7 * 86400),
    ]

    /// The limits in a usage response; claude.ai and Claude Code's usage endpoint send the same shape.
    static func parse(_ usage: [String: Any]) -> [Limit] {
        kinds.compactMap { key, label, window -> Limit? in
            guard let l = usage[key] as? [String: Any], let used = l["utilization"] as? Double else { return nil }
            return Limit(id: key, label: label, used: used, resetsAt: parseDate(l["resets_at"] as? String), window: window)
        }
    }

    static func parseDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        // The API sends microseconds, which ISO8601DateFormatter can't parse.
        let trimmed = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        // Resets sit on whole minutes but can arrive as e.g. 12:09:59.98; round like the desktop app does.
        return ISO8601DateFormatter().date(from: trimmed).map { Date(timeIntervalSince1970: ($0.timeIntervalSince1970 / 60).rounded() * 60) }
    }
}

struct Snapshot: Codable {
    let email: String
    /// The name the desktop app shows in its lower-left corner; stored, so inactive accounts keep it.
    var name: String? = nil
    let limits: [Limit]
    let updated: Date
}

/// Last-seen numbers per account (no credentials), so accounts that aren't active
/// in the desktop app right now can still be shown.
enum AccountStore {
    static let key = "accounts"

    static func all() -> [String: Snapshot] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: Snapshot].self, from: data)) ?? [:]
    }

    static func save(_ s: Snapshot) {
        var accounts = all()
        var s = s
        if s.name == nil { s.name = accounts[s.email]?.name }  // keep a name once it's known
        accounts[s.email] = s
        if let data = try? JSONEncoder().encode(accounts) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func others(than email: String?) -> [Snapshot] {
        all().values.filter { $0.email.lowercased() != email?.lowercased() }.sorted { $0.email < $1.email }
    }
}

/// "12:49", or "Thu 19:59" when it's not today.
func clock(_ date: Date, now: Date) -> String {
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate(Calendar.current.isDate(date, inSameDayAs: now) ? "HHmm" : "EEEHHmm")
    return f.string(from: date)
}

/// "4h 1m (12:49)", or "2d 11h (Thu 19:59)" when it's not today.
func relative(_ date: Date, now: Date) -> String {
    "\(duration(date.timeIntervalSince(now))) (\(clock(date, now: now)))"
}

func duration(_ t: TimeInterval) -> String {
    let m = max(0, Int(t / 60))
    if m >= 1440 { return "\(m / 1440)d \(m % 1440 / 60)h" }
    if m >= 60 { return "\(m / 60)h \(m % 60)m" }
    return "\(m)m"
}
