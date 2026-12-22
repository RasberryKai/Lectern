import Foundation

/// A Gregorian calendar date, independent of the user's current time zone.
/// Persisting a midnight timestamp would move an exam to another day when travelling.
public struct ExamDate: Codable, Equatable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.component(.year, from: date) == year,
              calendar.component(.month, from: date) == month,
              calendar.component(.day, from: date) == day else {
            throw LibraryError.invalid("Exam date must be a valid Gregorian calendar date.")
        }
        self.year = year; self.month = month; self.day = day
    }

    public init(date: Date, timeZone: TimeZone = .current) throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        try self.init(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
    }

    /// Use this only at the DatePicker boundary; the stored value remains date-only.
    public func date(in timeZone: TimeZone = .current) -> Date {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    public func daysRemaining(from now: Date, timeZone: TimeZone = .current) -> Int {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date(in: timeZone))).day ?? 0
    }

    private enum CodingKeys: String, CodingKey { case year, month, day }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(year: values.decode(Int.self, forKey: .year), month: values.decode(Int.self, forKey: .month), day: values.decode(Int.self, forKey: .day))
    }
}

extension ExamDate {
    /// Reads a typed date: day first ("29.1.2027", "29/1/27", "29 Jan"), "Jan 29" or "2027-01-29".
    /// Month names work in English, German and the current language. Without a year it is the next such day.
    public init?(typed: String, today: Date, timeZone: TimeZone = .current) {
        let words = typed.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var numbers = words.filter { $0.allSatisfy(\.isNumber) }
        let names = words.filter { !$0.allSatisfy(\.isNumber) }
        guard names.count <= 1, let now = try? ExamDate(date: today, timeZone: timeZone) else { return nil }
        if numbers.count == 3, numbers[0].count == 4 { numbers.reverse() }
        if let name = names.first {
            guard let month = Self.month(named: name), !numbers.isEmpty else { return nil }
            numbers.insert(String(month), at: 1)
        }
        guard (2...3).contains(numbers.count), numbers[0].count <= 2, numbers[1].count <= 2,
              let day = Int(numbers[0]), let month = Int(numbers[1]) else { return nil }
        if numbers.count == 3 {
            guard [2, 4].contains(numbers[2].count), let typedYear = Int(numbers[2]),
                  let value = try? ExamDate(year: numbers[2].count == 2 ? 2000 + typedYear : typedYear, month: month, day: day)
            else { return nil }
            self = value
        } else {
            let year = (month, day) < (now.month, now.day) ? now.year + 1 : now.year
            guard let value = try? ExamDate(year: year, month: month, day: day) else { return nil }
            self = value
        }
    }

    private static func month(named name: String) -> Int? {
        guard name.count >= 3 else { return nil }
        for locale in [Locale(identifier: "en"), Locale(identifier: "de"), .current] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            if let index = calendar.standaloneMonthSymbols.firstIndex(where: {
                $0.range(of: name, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
            }) { return index + 1 }
        }
        return nil
    }
}
