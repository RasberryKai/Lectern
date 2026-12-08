import Foundation

public struct StudyTimerSettings: Codable, Equatable, Sendable {
    public static let fuseRange = 3...120
    public var enabled = true
    public var newSeconds = 20
    public var reviewSeconds = 10
    public var repeatSeconds = 8
    public var bufferPercent = 10
    public var marginPercent = 3
    public var fuseEnabled = true

    public init() {}

    public func marginSeconds(totalSeconds: Int) -> Double {
        min(120, max(20, (Double(totalSeconds) * Double(marginPercent) / 100).rounded()))
    }

    func validated() throws {
        guard [newSeconds, reviewSeconds, repeatSeconds].allSatisfy(Self.fuseRange.contains),
              (0...50).contains(bufferPercent), (1...10).contains(marginPercent) else {
            throw LibraryError.invalid("Study timer settings are outside the allowed range.")
        }
    }
}

public struct StudyTimerPlan: Equatable, Sendable {
    public let newCount: Int
    public let reviewCount: Int
    public let repeatCount: Int
    public let solveCount: Int
    public let workSeconds: Int
    public let totalSeconds: Int
    public var bufferSeconds: Int { totalSeconds - workSeconds }

    public init(plan: StudyPlan, catalog: StudyCatalog, settings: StudyTimerSettings) {
        var newCards = 0
        var reviews = 0
        var repeats = 0
        var solves = 0
        let configurations = Dictionary(uniqueKeysWithValues: catalog.decks.map {
            ($0.id, $0.overrides.applying(to: catalog.preferences.defaults))
        })
        for entry in plan.cards.prefix(plan.startingCount) {
            if entry.card.solve != nil {
                solves += 1
            } else if entry.memory == nil {
                newCards += 1
                let config = configurations[entry.moduleID] ?? catalog.preferences.defaults
                if Self.plansRepeat(for: entry, configuration: config) {
                    repeats += 1
                }
            } else {
                reviews += 1
            }
        }
        newCount = newCards
        reviewCount = reviews
        repeatCount = repeats
        solveCount = solves
        let work = newCards * settings.newSeconds + reviews * settings.reviewSeconds + repeats * settings.repeatSeconds
        workSeconds = work
        // Compute in hundredths of a second so an exact minute never rounds up from floating-point error.
        let buffered = work * (100 + settings.bufferPercent)
        totalSeconds = ((buffered + 5_999) / 6_000) * 60
    }

    public static func plansRepeat(for entry: StudyCard, in catalog: StudyCatalog) -> Bool {
        plansRepeat(for: entry, configuration: catalog.configuration(moduleID: entry.moduleID))
    }

    private static func plansRepeat(for entry: StudyCard, configuration: StudyConfiguration) -> Bool {
        guard entry.card.solve == nil, entry.memory == nil else { return false }
        if case .repeatAfter = configuration.flipFirstCorrect { return true }
        return false
    }
}
