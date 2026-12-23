import Foundation

/// Which photos PhotoNester looks at: the whole library, or only those taken between two dates.
struct PhotoScope: Codable, Equatable {
    var usesDateRange = false
    /// First and last day to include. Only used when `usesDateRange` is on.
    var start: Date
    var end: Date

    static var everything: PhotoScope {
        let now = Date()
        let yearAgo = Calendar.current.date(byAdding: .year, value: -1, to: now) ?? now
        return PhotoScope(usesDateRange: false, start: yearAgo, end: now)
    }

    /// The exact moments the range covers: the start of the first day to the end of the last.
    var bounds: (from: Date, to: Date)? {
        guard usesDateRange else { return nil }
        let calendar = Calendar.current
        let first = calendar.startOfDay(for: min(start, end))
        let lastDay = calendar.startOfDay(for: max(start, end))
        let last = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
        return (first, last)
    }

    var summary: String {
        guard usesDateRange else { return "All photos" }
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        return "\(min(start, end).formatted(style)) – \(max(start, end).formatted(style))"
    }
}

struct PhotoScopeStore {
    let url: URL

    init(directory: URL) {
        url = directory.appendingPathComponent("scope.json")
    }

    func load() -> PhotoScope {
        guard let data = try? Data(contentsOf: url) else { return .everything }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(PhotoScope.self, from: data)) ?? .everything
    }

    func save(_ scope: PhotoScope) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(scope).write(to: url, options: .atomic)
    }
}
