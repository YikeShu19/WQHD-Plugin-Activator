import Foundation

public enum AdaptationManifestTemporalState: String, Codable, Hashable, Sendable {
    case current = "CURRENT"
    case notYetValid = "NOT_YET_VALID"
    case expired = "EXPIRED"
    case unknown = "UNKNOWN"
}

public struct AdaptationManifestTemporalResult: Codable, Hashable, Sendable {
    public let state: AdaptationManifestTemporalState
    public let issuedAt: Date?
    public let expiresAt: Date?
    public let evaluatedAt: Date?
    public init(state: AdaptationManifestTemporalState, issuedAt: Date?,
                expiresAt: Date?, evaluatedAt: Date?) {
        self.state = state
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.evaluatedAt = evaluatedAt
    }
}

public struct AdaptationManifestTemporalValidator: Sendable {
    public init() {}

    public func evaluate(_ envelope: AdaptationPackageEnvelope,
                         evaluatedAt: Date?) -> AdaptationManifestTemporalResult {
        guard let evaluatedAt,
              evaluatedAt.timeIntervalSince1970.isFinite,
              let manifest = envelope.root.objectValue?["manifest"]?.objectValue,
              let issuedAt = AdaptationISO8601Timestamp.parse(manifest["issued_at"]?.stringValue),
              let expiresAt = AdaptationISO8601Timestamp.parse(manifest["expires_at"]?.stringValue),
              issuedAt < expiresAt else {
            return AdaptationManifestTemporalResult(state: .unknown, issuedAt: nil,
                expiresAt: nil, evaluatedAt: evaluatedAt)
        }
        let state: AdaptationManifestTemporalState
        if evaluatedAt < issuedAt {
            state = .notYetValid
        } else if evaluatedAt >= expiresAt {
            state = .expired
        } else {
            state = .current
        }
        return AdaptationManifestTemporalResult(state: state, issuedAt: issuedAt,
            expiresAt: expiresAt, evaluatedAt: evaluatedAt)
    }
}

enum AdaptationISO8601Timestamp {
    static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        let bytes = Array(value.utf8)
        guard bytes.count >= 20, bytes.count <= 35,
              bytes[4] == 45, bytes[7] == 45, bytes[10] == 84,
              bytes[13] == 58, bytes[16] == 58 else { return nil }

        func number(_ range: Range<Int>) -> Int? {
            guard range.upperBound <= bytes.count else { return nil }
            var result = 0
            for index in range {
                let byte = bytes[index]
                guard byte >= 48, byte <= 57 else { return nil }
                result = result * 10 + Int(byte - 48)
            }
            return result
        }

        guard let year = number(0..<4), year > 0,
              let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(14..<16),
              let second = number(17..<19),
              month >= 1, month <= 12, day >= 1, day <= 31,
              hour <= 23, minute <= 59, second <= 59 else { return nil }

        var zoneIndex = 19
        if bytes[zoneIndex] == 46 {
            zoneIndex += 1
            let fractionStart = zoneIndex
            while zoneIndex < bytes.count && bytes[zoneIndex] >= 48 && bytes[zoneIndex] <= 57 {
                zoneIndex += 1
            }
            let fractionCount = zoneIndex - fractionStart
            guard fractionCount >= 1, fractionCount <= 9 else { return nil }
        }

        if zoneIndex >= bytes.count { return nil }
        if bytes[zoneIndex] == 90 {
            guard zoneIndex + 1 == bytes.count else { return nil }
        } else if bytes[zoneIndex] == 43 || bytes[zoneIndex] == 45 {
            guard zoneIndex + 6 == bytes.count, bytes[zoneIndex + 3] == 58,
                  let offsetHour = number((zoneIndex + 1)..<(zoneIndex + 3)),
                  let offsetMinute = number((zoneIndex + 4)..<(zoneIndex + 6)),
                  offsetHour <= 23, offsetMinute <= 59 else { return nil }
            if bytes[zoneIndex] == 45 && offsetHour == 0 && offsetMinute == 0 {
                return nil
            }
        } else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: month, day: day,
            hour: hour, minute: minute, second: second)
        guard let calendarDate = calendar.date(from: components) else { return nil }
        let verified = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second],
            from: calendarDate)
        guard verified.year == year, verified.month == month, verified.day == day,
              verified.hour == hour, verified.minute == minute, verified.second == second else { return nil }

        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return value.contains(".") ? nil : formatter.date(from: value)
    }
}
