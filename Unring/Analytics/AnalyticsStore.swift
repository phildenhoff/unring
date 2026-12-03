import Foundation
import SQLite3

struct DailyListeningSummary {
    let todayActiveSeconds: Double
    let todaySystemSeconds: Double
    let todayAmbientSeconds: Double
    let sevenDayActiveSeconds: Double
    let totalEventsLogged: Int
}

struct CalibrationRecord: Identifiable {
    let id: Int64
    let timestamp: Date
    let ear: String
    let matchedFreqHz: Double
    let octaveChecked: Bool
}

/// Zero-dependency SQLite3 event & listening telemetry database stored at
/// ~/Library/Application Support/Unring/events.sqlite
final class AnalyticsStore {
    let databaseURL: URL
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.unring.analytics.sqlite", qos: .utility)

    init() {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!
        let dir = appSupport.appendingPathComponent("Unring", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.databaseURL = dir.appendingPathComponent("events.sqlite")

        queue.sync {
            self.openAndMigrate()
        }
    }

    deinit {
        queue.sync {
            if let db {
                sqlite3_close(db)
            }
        }
    }

    private func openAndMigrate() {
        var handle: OpaquePointer?
        guard sqlite3_open(databaseURL.path, &handle) == SQLITE_OK, let handle else {
            return
        }
        self.db = handle

        execute("PRAGMA journal_mode=WAL;")
        execute("PRAGMA synchronous=NORMAL;")

        execute("""
        CREATE TABLE IF NOT EXISTS events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp_ms INTEGER NOT NULL,
            event_type TEXT NOT NULL,
            payload_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_events_ts ON events(timestamp_ms);
        CREATE INDEX IF NOT EXISTS idx_events_type ON events(event_type);
        """)

        execute("""
        CREATE TABLE IF NOT EXISTS activity_heartbeats (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp_ms INTEGER NOT NULL,
            duration_sec REAL NOT NULL,
            active_system_sec REAL NOT NULL,
            active_ambient_sec REAL NOT NULL,
            filter_enabled INTEGER NOT NULL,
            ambient_mode TEXT NOT NULL,
            left_freq_hz REAL NOT NULL,
            right_freq_hz REAL NOT NULL,
            width_preset TEXT NOT NULL,
            output_device TEXT NOT NULL,
            sample_rate REAL NOT NULL,
            peak_pre REAL NOT NULL,
            peak_post REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_heartbeats_ts ON activity_heartbeats(timestamp_ms);
        """)

        execute("""
        CREATE TABLE IF NOT EXISTS calibrations (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp_ms INTEGER NOT NULL,
            ear TEXT NOT NULL,
            matched_freq_hz REAL NOT NULL,
            octave_checked INTEGER NOT NULL,
            steps_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_calibrations_ts ON calibrations(timestamp_ms);
        """)
    }

    private func execute(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    func logEvent(type: String, payload: [String: Any] = [:]) {
        let ts = Int64(Date().timeIntervalSince1970 * 1000.0)
        let jsonData = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
        let json = String(data: jsonData, encoding: .utf8) ?? "{}"

        queue.async { [weak self] in
            guard let db = self?.db else { return }
            var stmt: OpaquePointer?
            let sql = "INSERT INTO events (timestamp_ms, event_type, payload_json) VALUES (?, ?, ?);"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int64(stmt, 1, ts)
                sqlite3_bind_text(stmt, 2, (type as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 3, (json as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func logHeartbeat(
        durationSec: Double,
        activeSystemSec: Double,
        activeAmbientSec: Double,
        filterEnabled: Bool,
        ambientMode: String,
        leftFreqHz: Double,
        rightFreqHz: Double,
        widthPreset: String,
        outputDevice: String,
        sampleRate: Double,
        peakPre: Double,
        peakPost: Double
    ) {
        let ts = Int64(Date().timeIntervalSince1970 * 1000.0)
        queue.async { [weak self] in
            guard let db = self?.db else { return }
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO activity_heartbeats (
                timestamp_ms, duration_sec, active_system_sec, active_ambient_sec,
                filter_enabled, ambient_mode, left_freq_hz, right_freq_hz,
                width_preset, output_device, sample_rate, peak_pre, peak_post
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int64(stmt, 1, ts)
                sqlite3_bind_double(stmt, 2, durationSec)
                sqlite3_bind_double(stmt, 3, activeSystemSec)
                sqlite3_bind_double(stmt, 4, activeAmbientSec)
                sqlite3_bind_int(stmt, 5, filterEnabled ? 1 : 0)
                sqlite3_bind_text(stmt, 6, (ambientMode as NSString).utf8String, -1, nil)
                sqlite3_bind_double(stmt, 7, leftFreqHz)
                sqlite3_bind_double(stmt, 8, rightFreqHz)
                sqlite3_bind_text(stmt, 9, (widthPreset as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 10, (outputDevice as NSString).utf8String, -1, nil)
                sqlite3_bind_double(stmt, 11, sampleRate)
                sqlite3_bind_double(stmt, 12, peakPre)
                sqlite3_bind_double(stmt, 13, peakPost)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func logCalibration(
        ear: String,
        matchedFreqHz: Double,
        octaveChecked: Bool,
        steps: [[String: Any]]
    ) {
        let ts = Int64(Date().timeIntervalSince1970 * 1000.0)
        let jsonData = (try? JSONSerialization.data(withJSONObject: steps)) ?? Data("[]".utf8)
        let json = String(data: jsonData, encoding: .utf8) ?? "[]"

        queue.async { [weak self] in
            guard let db = self?.db else { return }
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO calibrations (timestamp_ms, ear, matched_freq_hz, octave_checked, steps_json)
            VALUES (?, ?, ?, ?, ?);
            """
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int64(stmt, 1, ts)
                sqlite3_bind_text(stmt, 2, (ear as NSString).utf8String, -1, nil)
                sqlite3_bind_double(stmt, 3, matchedFreqHz)
                sqlite3_bind_int(stmt, 4, octaveChecked ? 1 : 0)
                sqlite3_bind_text(stmt, 5, (json as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func fetchSummary(completion: @escaping (DailyListeningSummary) -> Void) {
        queue.async { [weak self] in
            guard let db = self?.db else {
                completion(DailyListeningSummary(
                    todayActiveSeconds: 0,
                    todaySystemSeconds: 0,
                    todayAmbientSeconds: 0,
                    sevenDayActiveSeconds: 0,
                    totalEventsLogged: 0
                ))
                return
            }

            let startOfToday = Calendar.current.startOfDay(for: Date())
            let todayMs = Int64(startOfToday.timeIntervalSince1970 * 1000.0)
            let sevenDaysMs = Int64(startOfToday.addingTimeInterval(-6 * 86_400).timeIntervalSince1970 * 1000.0)

            var todayActive = 0.0
            var todaySys = 0.0
            var todayAmb = 0.0

            var stmt: OpaquePointer?
            let sqlToday = """
            SELECT
                COALESCE(SUM(MAX(active_system_sec, active_ambient_sec)), 0),
                COALESCE(SUM(active_system_sec), 0),
                COALESCE(SUM(active_ambient_sec), 0)
            FROM activity_heartbeats
            WHERE timestamp_ms >= ? AND filter_enabled = 1;
            """
            if sqlite3_prepare_v2(db, sqlToday, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int64(stmt, 1, todayMs)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    todayActive = sqlite3_column_double(stmt, 0)
                    todaySys = sqlite3_column_double(stmt, 1)
                    todayAmb = sqlite3_column_double(stmt, 2)
                }
            }
            sqlite3_finalize(stmt)

            var sevenDay = 0.0
            let sqlWeek = """
            SELECT COALESCE(SUM(MAX(active_system_sec, active_ambient_sec)), 0)
            FROM activity_heartbeats
            WHERE timestamp_ms >= ? AND filter_enabled = 1;
            """
            if sqlite3_prepare_v2(db, sqlWeek, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int64(stmt, 1, sevenDaysMs)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    sevenDay = sqlite3_column_double(stmt, 0)
                }
            }
            sqlite3_finalize(stmt)

            var totalEvents = 0
            let sqlCount = "SELECT COUNT(*) FROM events;"
            if sqlite3_prepare_v2(db, sqlCount, -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW {
                    totalEvents = Int(sqlite3_column_int64(stmt, 0))
                }
            }
            sqlite3_finalize(stmt)

            completion(DailyListeningSummary(
                todayActiveSeconds: todayActive,
                todaySystemSeconds: todaySys,
                todayAmbientSeconds: todayAmb,
                sevenDayActiveSeconds: sevenDay,
                totalEventsLogged: totalEvents
            ))
        }
    }

    func fetchRecentCalibrations(limit: Int = 10, completion: @escaping ([CalibrationRecord]) -> Void) {
        queue.async { [weak self] in
            guard let db = self?.db else {
                completion([])
                return
            }
            var records: [CalibrationRecord] = []
            var stmt: OpaquePointer?
            let sql = """
            SELECT id, timestamp_ms, ear, matched_freq_hz, octave_checked
            FROM calibrations
            ORDER BY timestamp_ms DESC
            LIMIT ?;
            """
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, Int32(limit))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let id = sqlite3_column_int64(stmt, 0)
                    let ts = sqlite3_column_int64(stmt, 1)
                    let earPtr = sqlite3_column_text(stmt, 2)
                    let ear = earPtr.map { String(cString: $0) } ?? "both"
                    let freq = sqlite3_column_double(stmt, 3)
                    let oct = sqlite3_column_int(stmt, 4) != 0
                    records.append(CalibrationRecord(
                        id: id,
                        timestamp: Date(timeIntervalSince1970: Double(ts) / 1000.0),
                        ear: ear,
                        matchedFreqHz: freq,
                        octaveChecked: oct
                    ))
                }
            }
            sqlite3_finalize(stmt)
            completion(records)
        }
    }
}
