/// The order also selects the sound when one reading produces several kinds of news.
public enum QuotaAlertKind: String, CaseIterable, Codable, Hashable, Sendable {
    case threshold
    case reset
    case jump
}

public struct QuotaAlertRules: Hashable, Codable, Sendable {
    public var lower = 80
    public var upper = 90
    public var jumpPoints = 10
    public var minutes = 15

    public init() {}

    public init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let first = (try? values.decode(Int.self, forKey: .lower)) ?? lower
        let second = (try? values.decode(Int.self, forKey: .upper)) ?? upper
        if (1...100).contains(first), (1...100).contains(second), first < second {
            lower = first
            upper = second
        }
        if let points = try? values.decode(Int.self, forKey: .jumpPoints),
            (2...100).contains(points)
        {
            jumpPoints = points
        }
        if let interval = try? values.decode(Int.self, forKey: .minutes),
            (5...30).contains(interval)
        {
            minutes = interval
        }
    }

    public var isValid: Bool {
        (1...100).contains(lower) && (1...100).contains(upper) && lower < upper
            && (2...100).contains(jumpPoints) && (5...30).contains(minutes)
    }
}
