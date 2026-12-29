import Foundation

// MARK: - MetaJSONValue

/// Arbitrary JSON value used to preserve unknown top-level keys in `ReminderMeta`
/// across read-modify-write cycles.
enum MetaJSONValue: Equatable, Hashable, Sendable, Codable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([MetaJSONValue])
    case object([String: MetaJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([MetaJSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: MetaJSONValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let b):
            try container.encode(b)
        case .int(let i):
            try container.encode(i)
        case .double(let d):
            try container.encode(d)
        case .string(let s):
            try container.encode(s)
        case .array(let arr):
            try container.encode(arr)
        case .object(let obj):
            try container.encode(obj)
        }
    }
}

// MARK: - WeekendDays

enum WeekendDays {
    /// Detects the region's weekend days as sorted ISO weekday numbers (1 = Monday … 7 = Sunday)
    /// from the supplied calendar (defaults to `Calendar.current`).
    /// Falls back to `[6, 7]` (Saturday & Sunday) if detection yields 0 or 7 days.
    static func systemDefault(calendar: Calendar = .current) -> [Int] {
        var greg = Calendar(identifier: .gregorian)
        greg.timeZone = calendar.timeZone
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 28 // Monday
        comps.hour = 12
        comps.minute = 0
        guard let monday = greg.date(from: comps) else {
            return RepeatRule.defaultWeekend
        }
        var result: [Int] = []
        for offset in 0..<7 {
            if let day = greg.date(byAdding: .day, value: offset, to: monday),
               calendar.isDateInWeekend(day) {
                result.append(offset + 1)
            }
        }
        if result.count >= 1 && result.count <= 6 {
            return result
        }
        return RepeatRule.defaultWeekend
    }

    /// Returns all 7 ISO weekday numbers (1 = Monday … 7 = Sunday), ordered starting
    /// from the calendar's `firstWeekday`.
    static func orderedWeekdays(calendar: Calendar = .current) -> [Int] {
        // Foundation firstWeekday: 1 = Sunday … 7 = Saturday -> ISO: 1 = Monday … 7 = Sunday.
        let firstISO = calendar.firstWeekday == 1 ? 7 : max(1, min(7, calendar.firstWeekday - 1))
        return (0..<7).map { offset in
            ((firstISO - 1 + offset) % 7) + 1
        }
    }

    /// Localized short weekday symbol (e.g. "Mon", "Fri") for an ISO weekday (1 = Monday … 7 = Sunday).
    static func shortSymbol(for isoWeekday: Int, calendar: Calendar = .current) -> String {
        let symbols = calendar.shortWeekdaySymbols
        guard symbols.count == 7, (1...7).contains(isoWeekday) else {
            let fallback = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
            return (1...7).contains(isoWeekday) ? fallback[isoWeekday - 1] : ""
        }
        // Foundation symbols are indexed 0 = Sunday, 1 = Monday, …, 6 = Saturday.
        return symbols[isoWeekday % 7]
    }

    /// Formats a compact caption like "Skips Fri" or "Skips Sat & Sun" using localized
    /// short weekday symbols in ascending ISO weekday order.
    static func skipsCaption(for weekend: [Int], calendar: Calendar = .current) -> String {
        let sorted = Array(Set(weekend.filter { (1...7).contains($0) })).sorted()
        let names = sorted.map { shortSymbol(for: $0, calendar: calendar) }
        guard !names.isEmpty else { return "" }
        let joined: String
        if names.count == 1 {
            joined = names[0]
        } else if names.count == 2 {
            joined = "\(names[0]) & \(names[1])"
        } else {
            joined = "\(names.dropLast().joined(separator: ", ")) & \(names.last!)"
        }
        return "Skips \(joined)"
    }

    /// Toggles `isoDay` in `current` while enforcing the 1…6 day invariant (never 0 or all 7).
    static func toggling(_ isoDay: Int, in current: [Int]) -> [Int] {
        guard (1...7).contains(isoDay) else { return current }
        var set = Set(current.filter { (1...7).contains($0) })
        if set.contains(isoDay) {
            guard set.count > 1 else { return set.sorted() }
            set.remove(isoDay)
        } else {
            guard set.count < 6 else { return set.sorted() }
            set.insert(isoDay)
        }
        return set.sorted()
    }

    /// Loads the stored weekend setting from `defaults`, or initializes and stores
    /// `systemDefault(calendar:)` once on first launch.
    static func loadOrInitialize(
        from defaults: UserDefaults,
        key: String,
        calendar: Calendar = .current
    ) -> [Int] {
        if let raw = defaults.array(forKey: key) as? [Int] {
            let clean = Array(Set(raw.filter { (1...7).contains($0) })).sorted()
            if clean.count >= 1 && clean.count <= 6 {
                return clean
            }
        }
        let initial = systemDefault(calendar: calendar)
        defaults.set(initial, forKey: key)
        return initial
    }
}

// MARK: - RepeatRule

struct RepeatRule: Codable, Equatable, Hashable, Sendable {
    static let defaultWeekend: [Int] = [6, 7]

    static var defaultCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .autoupdatingCurrent
        return cal
    }

    enum Unit: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
        case day
        case week
        case month
        case year
        case weekday
    }

    let unit: Unit
    let every: Int
    /// Optional non-default weekend days (ISO weekdays 1 = Monday … 7 = Sunday,
    /// ascending, unique, 1…6 entries) for `unit == .weekday`.
    /// Stored as `nil` when equal to `[6, 7]` (Sat & Sun) or for non-weekday units.
    let weekend: [Int]?

    var effectiveWeekend: [Int] {
        weekend ?? Self.defaultWeekend
    }

    init(unit: Unit, every: Int = 1, weekend: [Int]? = nil) {
        self.unit = unit
        self.every = unit == .weekday ? 1 : max(1, every)
        self.weekend = unit == .weekday ? Self.sanitizedWeekend(weekend) : nil
    }

    /// Normalizes a programmatically supplied weekend list (sorts, deduplicates,
    /// filters to 1…7, requires 1…6 entries, and collapses `[6, 7]` to `nil`).
    static func sanitizedWeekend(_ days: [Int]?) -> [Int]? {
        guard let days else { return nil }
        let uniqueSorted = Array(Set(days.filter { (1...7).contains($0) })).sorted()
        guard uniqueSorted.count >= 1, uniqueSorted.count <= 6 else {
            return nil
        }
        return uniqueSorted == defaultWeekend ? nil : uniqueSorted
    }

    /// Strictly validates a JSON-decoded weekend array per format v2:
    /// ascending, unique, values 1…7, 1…6 entries. Collapses `[6, 7]` to `nil`.
    /// Returns `nil` (treated as missing / default `[6, 7]`) on any invalid array.
    static func parseStrictWeekend(_ days: [Int]) -> [Int]? {
        guard days.count >= 1, days.count <= 6 else {
            return nil
        }
        var prev = 0
        for d in days {
            guard (1...7).contains(d), d > prev else {
                return nil
            }
            prev = d
        }
        return days == defaultWeekend ? nil : days
    }

    private enum CodingKeys: String, CodingKey {
        case every
        case unit
        case weekend
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedUnit = try container.decode(Unit.self, forKey: .unit)
        let decodedEvery = try container.decode(Int.self, forKey: .every)
        guard decodedEvery >= 1 else {
            throw DecodingError.dataCorruptedError(
                forKey: .every,
                in: container,
                debugDescription: "RepeatRule.every must be >= 1"
            )
        }
        self.unit = decodedUnit
        self.every = decodedUnit == .weekday ? 1 : decodedEvery
        if decodedUnit == .weekday,
           let rawWeekend = (try? container.decodeIfPresent(LenientDecode<[Int]>.self, forKey: .weekend))?.value {
            self.weekend = Self.parseStrictWeekend(rawWeekend)
        } else {
            self.weekend = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(every, forKey: .every)
        try container.encode(unit, forKey: .unit)
        if unit == .weekday, let weekend, weekend != Self.defaultWeekend {
            try container.encode(weekend, forKey: .weekend)
        }
    }

    var shortLabel: String {
        switch (unit, every) {
        case (.weekday, _):
            return "Weekdays"
        case (.day, 1):
            return "Daily"
        case (.day, let n):
            return "Every \(n) days"
        case (.week, 1):
            return "Weekly"
        case (.week, let n):
            return "Every \(n) weeks"
        case (.month, 1):
            return "Monthly"
        case (.month, let n):
            return "Every \(n) months"
        case (.year, 1):
            return "Yearly"
        case (.year, let n):
            return "Every \(n) years"
        }
    }

    /// Small caption like "Skips Fri" / "Skips Sat & Sun" for `.weekday` rules; `nil` otherwise.
    func skipsCaption(calendar: Calendar = .current) -> String? {
        guard unit == .weekday else { return nil }
        return WeekendDays.skipsCaption(for: effectiveWeekend, calendar: calendar)
    }

    /// Returns the first occurrence strictly after `now`, always advancing from
    /// the original `due` so end-of-month and leap-day schedules never drift.
    /// Uses a Gregorian calendar in `calendar.timeZone`; weekday mode skips the
    /// rule's own ISO weekend days without depending on `Calendar.current`'s locale.
    func nextDue(after due: Date, now: Date, calendar: Calendar = RepeatRule.defaultCalendar) -> Date {
        let maxSteps = 100_000
        var greg = Calendar(identifier: .gregorian)
        greg.timeZone = calendar.timeZone

        if unit == .weekday {
            let weekendSet = Set(effectiveWeekend)
            func isSkipped(_ date: Date) -> Bool {
                let wd = greg.component(.weekday, from: date) // 1=Sun, 2=Mon, …, 7=Sat
                let iso = wd == 1 ? 7 : wd - 1               // 1=Mon, …, 6=Sat, 7=Sun
                return weekendSet.contains(iso)
            }

            for step in 1...maxSteps {
                guard let candidate = greg.date(byAdding: .day, value: step, to: due) else {
                    break
                }
                if candidate > now && !isSkipped(candidate) {
                    return candidate
                }
            }
            // Fallback if `due` is centuries in the past: next non-weekend day after `now`.
            for step in 1...14 {
                if let candidate = greg.date(byAdding: .day, value: step, to: now),
                   !isSkipped(candidate) {
                    return candidate
                }
            }
            return now.addingTimeInterval(86_400)
        }

        let component: Calendar.Component
        let multiplier: Int
        switch unit {
        case .day:
            component = .day
            multiplier = every
        case .week:
            component = .day
            multiplier = every * 7
        case .month:
            component = .month
            multiplier = every
        case .year:
            component = .year
            multiplier = every
        case .weekday:
            component = .day
            multiplier = 1
        }

        for k in 1...maxSteps {
            let (delta, overflow) = k.multipliedReportingOverflow(by: multiplier)
            if overflow { break }
            guard let candidate = greg.date(byAdding: component, value: delta, to: due) else {
                break
            }
            if candidate > now {
                return candidate
            }
        }

        return greg.date(byAdding: component, value: multiplier, to: now)
            ?? now.addingTimeInterval(86_400)
    }
}

// MARK: - Subtask

struct Subtask: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var title: String
    var done: Bool

    init(id: String, title: String, done: Bool = false) {
        self.id = id
        self.title = title
        self.done = done
    }

    private static let idAlphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")

    static func makeID(existing: Set<String>) -> String {
        var rng = SystemRandomNumberGenerator()
        while true {
            let candidate = String((0..<6).map { _ in idAlphabet.randomElement(using: &rng)! })
            if !existing.contains(candidate) {
                return candidate
            }
        }
    }
}

// MARK: - ReminderMeta

struct ReminderMeta: Equatable, Hashable, Sendable {
    var repeatRule: RepeatRule?
    var subtasks: [Subtask]
    var completedAt: String?
    var unknownFields: [String: MetaJSONValue]

    static let empty = ReminderMeta(repeatRule: nil, subtasks: [], completedAt: nil, unknownFields: [:])

    private static let knownKeys: Set<String> = ["completedAt", "repeat", "subtasks"]

    init(
        repeatRule: RepeatRule? = nil,
        subtasks: [Subtask] = [],
        completedAt: String? = nil,
        unknownFields: [String: MetaJSONValue] = [:]
    ) {
        self.repeatRule = repeatRule
        self.subtasks = subtasks
        self.completedAt = (completedAt?.isEmpty == false) ? completedAt : nil
        self.unknownFields = unknownFields.filter { !Self.knownKeys.contains($0.key) }
    }

    var isEmpty: Bool {
        repeatRule == nil && subtasks.isEmpty
    }

    static func decode(_ field: String) -> ReminderMeta {
        guard !field.isEmpty, let data = field.data(using: .utf8) else {
            return .empty
        }
        guard let decoded = try? JSONDecoder().decode(WireMetaDecode.self, from: data) else {
            return .empty
        }
        return ReminderMeta(
            repeatRule: decoded.repeatRule,
            subtasks: decoded.subtasks ?? [],
            completedAt: decoded.completedAt,
            unknownFields: decoded.unknownFields
        )
    }

    var encodedField: String {
        let cleanCompletedAt = (completedAt?.isEmpty == false) ? completedAt : nil
        guard repeatRule != nil || !subtasks.isEmpty || cleanCompletedAt != nil || !unknownFields.isEmpty else {
            return ""
        }
        let wire = WireMetaEncode(
            completedAt: cleanCompletedAt,
            repeatRule: repeatRule,
            subtasks: subtasks.isEmpty ? nil : subtasks,
            unknownFields: unknownFields
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(wire),
              let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }
}

private struct AnyMetaCodingKey: CodingKey, Hashable {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        nil
    }
}

private struct WireMetaEncode: Encodable {
    let completedAt: String?
    let repeatRule: RepeatRule?
    let subtasks: [Subtask]?
    let unknownFields: [String: MetaJSONValue]

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AnyMetaCodingKey.self)
        for (key, value) in unknownFields {
            guard key != "completedAt" && key != "repeat" && key != "subtasks" else {
                continue
            }
            try container.encode(value, forKey: AnyMetaCodingKey(stringValue: key))
        }
        if let completedAt {
            try container.encode(completedAt, forKey: AnyMetaCodingKey(stringValue: "completedAt"))
        }
        if let repeatRule {
            try container.encode(repeatRule, forKey: AnyMetaCodingKey(stringValue: "repeat"))
        }
        if let subtasks {
            try container.encode(subtasks, forKey: AnyMetaCodingKey(stringValue: "subtasks"))
        }
    }
}

private struct LenientDecode<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        self.value = try? T(from: decoder)
    }
}

private struct WireMetaDecode: Decodable {
    let completedAt: String?
    let repeatRule: RepeatRule?
    let subtasks: [Subtask]?
    let unknownFields: [String: MetaJSONValue]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyMetaCodingKey.self)
        let completedKey = AnyMetaCodingKey(stringValue: "completedAt")
        let repeatKey = AnyMetaCodingKey(stringValue: "repeat")
        let subtasksKey = AnyMetaCodingKey(stringValue: "subtasks")

        let rawCompletedAt = (try? container.decodeIfPresent(LenientDecode<String>.self, forKey: completedKey))?.value
        self.completedAt = (rawCompletedAt?.isEmpty == false) ? rawCompletedAt : nil
        self.repeatRule = (try? container.decodeIfPresent(LenientDecode<RepeatRule>.self, forKey: repeatKey))?.value
        if let rawSubtasks = try? container.decodeIfPresent([LenientDecode<Subtask>].self, forKey: subtasksKey) {
            self.subtasks = rawSubtasks.compactMap(\.value).filter { !$0.id.isEmpty && !$0.title.isEmpty }
        } else {
            self.subtasks = nil
        }

        var extra: [String: MetaJSONValue] = [:]
        for key in container.allKeys {
            let name = key.stringValue
            guard name != "completedAt" && name != "repeat" && name != "subtasks" else {
                continue
            }
            if let value = try? container.decode(MetaJSONValue.self, forKey: key) {
                extra[name] = value
            }
        }
        self.unknownFields = extra
    }
}
