import Foundation
import SQLite3

enum Span: String, CaseIterable, Identifiable {
    case hour = "Last hour", day = "24 hours", week = "7 days", month = "30 days"
    var id: String { rawValue }
    var length: Int { [.hour: 3600, .day: 86400, .week: 7 * 86400, .month: 30 * 86400][self]! }
    var bucket: Int { [.hour: 120, .day: 600, .week: 3600, .month: 3 * 3600][self]! }
}

/// Readings over one span: chart points, and totals weighted by time.
struct Summary: Equatable {
    struct Point: Equatable, Identifiable {
        var id: Date { time }
        let time: Date
        let pm25: Double?
        let pm25Highest: Int?
        let fanStep: Int?
    }
    var span: Span
    var start: Date
    var end: Date
    var points: [Point] = []
    var average: Double?
    var peak: (value: Int, time: Date)?
    var onSeconds = 0
    var recordedSeconds = 0
    var ratingSeconds: [Reading.Rating: Int] = [:]

    static func == (a: Summary, b: Summary) -> Bool { a.span == b.span && a.end == b.end && a.points == b.points }
}

/// Every reading so far, kept in a small database on this Mac.
final class History: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()
    private let typicalGap: Int

    /// `path` can be ":memory:". `typicalGap` is the usual number of seconds between readings.
    init(path: String, typicalGap: Int) throws {
        self.typicalGap = typicalGap
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              sqlite3_exec(db, """
                CREATE TABLE IF NOT EXISTS samples (ts INTEGER, device TEXT, is_on INTEGER, mode TEXT,
                fan_step INTEGER, pm25 INTEGER, aq_level INTEGER, filter_life INTEGER, PRIMARY KEY (device, ts))
                """, nil, nil, nil) == SQLITE_OK
        else { throw CocoaError(.fileReadCorruptFile) }
        sqlite3_busy_timeout(db, 2000)
    }

    deinit { sqlite3_close_v2(db) }

    func add(_ r: Reading, purifier: String) {
        run("INSERT OR REPLACE INTO samples VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            [Int(r.time.timeIntervalSince1970), purifier, r.isOn ? 1 : 0, r.mode.rawValue, r.fanStep, r.pm25,
             r.rating?.rawValue, r.filterLife]) { _ in }
    }

    func count(purifier: String, since: Date) -> Int {
        var n = 0
        run("SELECT count(*) FROM samples WHERE device = ? AND ts > ?", [purifier, Int(since.timeIntervalSince1970)]) {
            n = Int(sqlite3_column_int64($0, 0))
        }
        return n
    }

    func erase() { run("DELETE FROM samples", []) { _ in } }

    /// PM2.5 and ratings count only while the purifier is on, because a reading taken while it is off may be
    /// stale. Time with nothing recorded is left out, never filled in.
    func summary(_ span: Span, purifier: String, now: Date = Date()) -> Summary {
        let end = Int(now.timeIntervalSince1970), size = span.bucket
        let first = (end - span.length) / size * size + size
        struct Row { let ts: Int, isOn: Bool, fan: Int?, pm25: Int?, rating: Int? }
        var rows: [Row] = []
        run("SELECT ts, is_on, fan_step, pm25, aq_level FROM samples WHERE device = ? AND ts >= ? AND ts <= ? ORDER BY ts",
            [purifier, first, end]) { s in
            func int(_ i: Int32) -> Int? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, i)) }
            rows.append(Row(ts: int(0) ?? 0, isOn: int(1) == 1, fan: int(2), pm25: int(3), rating: int(4)))
        }

        struct Bucket { var sum = 0, time = 0, highest: Int?, fan: [Int: Int] = [:] }
        var buckets: [Int: Bucket] = [:]
        var out = Summary(span: span, start: Date(timeIntervalSince1970: Double(first)), end: now)
        var sum = 0, time = 0
        for (i, row) in rows.enumerated() {
            // A reading stands for the time until the next one, unless there is a gap.
            var seconds = max(1, (i + 1 < rows.count ? rows[i + 1].ts : end) - row.ts)
            if seconds > 3 * typicalGap { seconds = typicalGap }
            out.recordedSeconds += seconds
            var b = buckets[row.ts / size * size] ?? Bucket()
            if let fan = row.fan { b.fan[fan, default: 0] += seconds }
            if row.isOn {
                out.onSeconds += seconds
                if let rating = row.rating.flatMap(Reading.Rating.init) { out.ratingSeconds[rating, default: 0] += seconds }
                if let pm = row.pm25 {
                    b.sum += pm * seconds
                    b.time += seconds
                    b.highest = max(b.highest ?? 0, pm)
                    sum += pm * seconds
                    time += seconds
                    if pm > out.peak?.value ?? -1 { out.peak = (pm, Date(timeIntervalSince1970: Double(row.ts))) }
                }
            }
            buckets[row.ts / size * size] = b
        }
        out.average = time > 0 ? Double(sum) / Double(time) : nil
        out.points = stride(from: first, through: end, by: size).map { t in
            let b = buckets[t]
            return Summary.Point(time: Date(timeIntervalSince1970: Double(t)),
                                 pm25: b.flatMap { $0.time > 0 ? Double($0.sum) / Double($0.time) : nil },
                                 pm25Highest: b?.highest, fanStep: b?.fan.max { $0.value < $1.value }?.key)
        }
        return out
    }

    /// Values are always bound, never put into the SQL text.
    private func run(_ sql: String, _ values: [Any?], row: (OpaquePointer) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
        defer { sqlite3_finalize(statement) }
        for (i, value) in values.enumerated() {
            switch value {
            case let n as Int: sqlite3_bind_int64(statement, Int32(i + 1), Int64(n))
            case let s as String: sqlite3_bind_text(statement, Int32(i + 1), s, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            default: sqlite3_bind_null(statement, Int32(i + 1))
            }
        }
        while sqlite3_step(statement) == SQLITE_ROW { row(statement) }
    }
}
