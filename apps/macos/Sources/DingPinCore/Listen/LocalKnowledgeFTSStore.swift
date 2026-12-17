import Foundation
import SQLite3

private let sqliteTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum LocalKnowledgeStoreError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(msg): return "打开知识库数据库失败：\(msg)"
        case let .prepareFailed(msg): return "准备 SQL 语句失败：\(msg)"
        case let .stepFailed(msg): return "执行 SQL 语句失败：\(msg)"
        }
    }
}

/// 纯 SQLite3 + FTS5 本地知识库与会议转写检索存储（支持中英文混合检索）
public final class LocalKnowledgeFTSStore: @unchecked Sendable {
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var transcriptRowIDs: [UUID: Int64] = [:]
    public let databasePath: String

    public init(databaseURL: URL) throws {
        self.databasePath = databaseURL.path
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databaseURL.path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "未知错误"
            sqlite3_close(handle)
            throw LocalKnowledgeStoreError.openFailed(msg)
        }
        self.db = handle
        try migrateSchema()
    }

    /// 便于单元测试构造内存数据库
    public init(inMemory: Bool = true) throws {
        self.databasePath = inMemory ? ":memory:" : ""
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(":memory:", &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "未知错误"
            sqlite3_close(handle)
            throw LocalKnowledgeStoreError.openFailed(msg)
        }
        self.db = handle
        try migrateSchema()
    }

    deinit {
        lock.withLock {
            if let db {
                sqlite3_close(db)
                self.db = nil
            }
        }
    }

    public static func defaultDatabaseURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Tally", isDirectory: true)
            .appendingPathComponent("knowledge.sqlite", isDirectory: false)
    }

    private func migrateSchema() throws {
        if databasePath != ":memory:" && !databasePath.isEmpty {
            try? executeLocked("PRAGMA journal_mode = WAL;")
            try? executeLocked("PRAGMA synchronous = NORMAL;")
        }
        let statements = [
            """
            CREATE TABLE IF NOT EXISTS knowledge_sources (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                kind TEXT NOT NULL,
                file_path TEXT NOT NULL,
                updated_at REAL NOT NULL,
                chunk_count INTEGER NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS knowledge_chunks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_id TEXT NOT NULL,
                chunk_index INTEGER NOT NULL,
                heading TEXT NOT NULL,
                content TEXT NOT NULL
            );
            """,
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS knowledge_chunks_fts USING fts5(
                source_id UNINDEXED,
                title,
                heading,
                content,
                tokenize='unicode61'
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS meeting_sessions (
                id TEXT PRIMARY KEY,
                started_at REAL NOT NULL,
                ended_at REAL,
                window_title TEXT NOT NULL,
                app_bundle_id TEXT NOT NULL,
                mode_id TEXT NOT NULL,
                summary_md TEXT NOT NULL DEFAULT '',
                notepad_text TEXT NOT NULL DEFAULT ''
            );
            """,
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS meeting_transcript_fts USING fts5(
                session_id UNINDEXED,
                speaker UNINDEXED,
                timestamp_sec UNINDEXED,
                content,
                tokenize='unicode61'
            );
            """
        ]

        try lock.withLock {
            for sql in statements {
                try executeLocked(sql)
            }
            // 向后兼容旧本地数据库结构
            try? executeLocked("ALTER TABLE meeting_sessions ADD COLUMN notepad_text TEXT NOT NULL DEFAULT '';")
        }
    }

    /// 写入或刷新一份本地资料（自动分块并同步建立 FTS5 索引）
    @discardableResult
    public func upsertKnowledgeSource(
        id: String = UUID().uuidString,
        title: String,
        kind: String,
        filePath: String,
        rawText: String,
        maxChunkCharacters: Int = 550
    ) throws -> KnowledgeSourceRecord {
        let chunks = Self.chunkText(rawText, defaultHeading: title, maxCharacters: maxChunkCharacters)
        let now = Date()
        let record = KnowledgeSourceRecord(
            id: id,
            title: title,
            kind: kind,
            filePath: filePath,
            updatedAt: now,
            chunkCount: chunks.count
        )

        try lock.withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try deleteSourceLocked(id: id)

                try withPreparedStatementLocked(
                    "INSERT OR REPLACE INTO knowledge_sources (id, title, kind, file_path, updated_at, chunk_count) VALUES (?, ?, ?, ?, ?, ?);"
                ) { stmt in
                    bindText(stmt, index: 1, value: id)
                    bindText(stmt, index: 2, value: title)
                    bindText(stmt, index: 3, value: kind)
                    bindText(stmt, index: 4, value: filePath)
                    sqlite3_bind_double(stmt, 5, now.timeIntervalSince1970)
                    sqlite3_bind_int(stmt, 6, Int32(chunks.count))
                    try stepDoneLocked(stmt)
                }

                for (idx, chunk) in chunks.enumerated() {
                    try withPreparedStatementLocked(
                        "INSERT INTO knowledge_chunks (source_id, chunk_index, heading, content) VALUES (?, ?, ?, ?);"
                    ) { stmt in
                        bindText(stmt, index: 1, value: id)
                        sqlite3_bind_int(stmt, 2, Int32(idx))
                        bindText(stmt, index: 3, value: chunk.heading)
                        bindText(stmt, index: 4, value: chunk.content)
                        try stepDoneLocked(stmt)
                    }
                    let chunkRowId = sqlite3_last_insert_rowid(db)

                    try withPreparedStatementLocked(
                        "INSERT INTO knowledge_chunks_fts (rowid, source_id, title, heading, content) VALUES (?, ?, ?, ?, ?);"
                    ) { stmt in
                        sqlite3_bind_int64(stmt, 1, chunkRowId)
                        bindText(stmt, index: 2, value: id)
                        bindText(stmt, index: 3, value: title)
                        bindText(stmt, index: 4, value: chunk.heading)
                        bindText(stmt, index: 5, value: chunk.content)
                        try stepDoneLocked(stmt)
                    }
                }

                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
        return record
    }

    public func deleteKnowledgeSource(id: String) throws {
        try lock.withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try deleteSourceLocked(id: id)
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    public func listKnowledgeSources() throws -> [KnowledgeSourceRecord] {
        try lock.withLock {
            var results: [KnowledgeSourceRecord] = []
            try withPreparedStatementLocked(
                "SELECT id, title, kind, file_path, updated_at, chunk_count FROM knowledge_sources ORDER BY updated_at DESC;"
            ) { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let record = KnowledgeSourceRecord(
                        id: columnText(stmt, 0),
                        title: columnText(stmt, 1),
                        kind: columnText(stmt, 2),
                        filePath: columnText(stmt, 3),
                        updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                        chunkCount: Int(sqlite3_column_int(stmt, 5))
                    )
                    results.append(record)
                }
            }
            return results
        }
    }

    /// 混合检索：先走 FTS5 BM25，再补充中文子串 LIKE 召回以弥补 unicode61 不分词的限制
    public func searchKnowledge(query: String, limit: Int = 5, sourceIDs: Set<String>? = nil) throws -> [KnowledgeChunkMatch] {
        let terms = Self.extractSearchTerms(from: query)
        guard !terms.isEmpty, limit > 0, sourceIDs?.isEmpty != true else { return [] }
        let ids = Array(sourceIDs ?? [])
        let scope = ids.isEmpty ? "" : " AND c.source_id IN (" + Array(repeating: "?", count: ids.count).joined(separator: ",") + ")"

        return try lock.withLock {
            var matchesById: [Int64: KnowledgeChunkMatch] = [:]

            let ftsExpression = terms
                .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }
                .joined(separator: " OR ")

            if !ftsExpression.isEmpty {
                let ftsSQL = """
                SELECT c.id, c.source_id, COALESCE(s.title, ''), c.heading, c.content, bm25(knowledge_chunks_fts) AS rank
                FROM knowledge_chunks_fts
                JOIN knowledge_chunks c ON c.id = knowledge_chunks_fts.rowid
                LEFT JOIN knowledge_sources s ON s.id = c.source_id
                WHERE knowledge_chunks_fts MATCH ?\(scope)
                ORDER BY rank ASC
                LIMIT ?;
                """
                try withPreparedStatementLocked(ftsSQL) { stmt in
                    bindText(stmt, index: 1, value: ftsExpression)
                    for (i, id) in ids.enumerated() { bindText(stmt, index: Int32(i + 2), value: id) }
                    sqlite3_bind_int(stmt, Int32(ids.count + 2), Int32(limit * 2))
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let id = sqlite3_column_int64(stmt, 0)
                        let bm25Score = sqlite3_column_double(stmt, 5)
                        let normalizedScore = 10.0 - bm25Score
                        matchesById[id] = KnowledgeChunkMatch(
                            id: id,
                            sourceId: columnText(stmt, 1),
                            sourceTitle: columnText(stmt, 2),
                            heading: columnText(stmt, 3),
                            content: columnText(stmt, 4),
                            score: normalizedScore
                        )
                    }
                }
            }

            // 对中文词或组合查询做精确子串补充召回
            let likeSQL = """
            SELECT c.id, c.source_id, COALESCE(s.title, ''), c.heading, c.content
            FROM knowledge_chunks c
            LEFT JOIN knowledge_sources s ON s.id = c.source_id
            WHERE (c.content LIKE ? OR c.heading LIKE ? OR COALESCE(s.title, '') LIKE ?)\(scope)
            LIMIT ?;
            """
            for term in terms.prefix(6) {
                let pattern = "%\(Self.escapeLikePattern(term))%"
                try withPreparedStatementLocked(likeSQL) { stmt in
                    bindText(stmt, index: 1, value: pattern)
                    bindText(stmt, index: 2, value: pattern)
                    bindText(stmt, index: 3, value: pattern)
                    for (i, id) in ids.enumerated() { bindText(stmt, index: Int32(i + 4), value: id) }
                    sqlite3_bind_int(stmt, Int32(ids.count + 4), Int32(limit))
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let id = sqlite3_column_int64(stmt, 0)
                        let existing = matchesById[id]
                        let bonus = term.count >= 3 ? 4.0 : 2.0
                        matchesById[id] = KnowledgeChunkMatch(
                            id: id,
                            sourceId: columnText(stmt, 1),
                            sourceTitle: columnText(stmt, 2),
                            heading: columnText(stmt, 3),
                            content: columnText(stmt, 4),
                            score: (existing?.score ?? 5.0) + bonus
                        )
                    }
                }
            }

            return matchesById.values
                .sorted { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score > rhs.score }
                    return lhs.id < rhs.id
                }
                .prefix(limit)
                .map { $0 }
        }
    }

    public func saveMeetingSession(_ session: MeetingSessionRecord) throws {
        try lock.withLock {
            try withPreparedStatementLocked(
                "INSERT OR REPLACE INTO meeting_sessions (id, started_at, ended_at, window_title, app_bundle_id, mode_id, summary_md, notepad_text) VALUES (?, ?, ?, ?, ?, ?, ?, ?);"
            ) { stmt in
                bindText(stmt, index: 1, value: session.id)
                sqlite3_bind_double(stmt, 2, session.startedAt.timeIntervalSince1970)
                if let endedAt = session.endedAt {
                    sqlite3_bind_double(stmt, 3, endedAt.timeIntervalSince1970)
                } else {
                    sqlite3_bind_null(stmt, 3)
                }
                bindText(stmt, index: 4, value: session.windowTitle)
                bindText(stmt, index: 5, value: session.appBundleId)
                bindText(stmt, index: 6, value: session.modeId)
                bindText(stmt, index: 7, value: session.summaryMarkdown)
                bindText(stmt, index: 8, value: session.notepadText)
                try stepDoneLocked(stmt)
            }
        }
    }

    public func listMeetingSessions(limit: Int = 30, after: MeetingSessionRecord? = nil, id: String? = nil) throws -> [MeetingSessionRecord] {
        try lock.withLock {
            var sessions: [MeetingSessionRecord] = []
            let sql = """
                SELECT id, started_at, ended_at, window_title, app_bundle_id, mode_id, summary_md, COALESCE(notepad_text, '')
                FROM meeting_sessions WHERE (?1 IS NULL OR id = ?1) AND (?2 IS NULL OR (started_at, id) < (?2, ?3))
                ORDER BY started_at DESC, id DESC LIMIT ?4;
                """
            try withPreparedStatementLocked(sql) { stmt in
                if let id { bindText(stmt, index: 1, value: id) }
                if let after {
                    sqlite3_bind_double(stmt, 2, after.startedAt.timeIntervalSince1970)
                    bindText(stmt, index: 3, value: after.id)
                }
                sqlite3_bind_int(stmt, 4, Int32(clamping: max(1, limit)))
                while try nextRowLocked(stmt) {
                    let endedAt: Date? = sqlite3_column_type(stmt, 2) == SQLITE_NULL
                        ? nil
                        : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
                    sessions.append(MeetingSessionRecord(
                        id: columnText(stmt, 0),
                        startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                        endedAt: endedAt,
                        windowTitle: columnText(stmt, 3),
                        appBundleId: columnText(stmt, 4),
                        modeId: columnText(stmt, 5),
                        summaryMarkdown: columnText(stmt, 6),
                        notepadText: columnText(stmt, 7)
                    ))
                }
            }
            return sessions
        }
    }

    public func deleteMeetingSession(id: String) throws {
        try lock.withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try withPreparedStatementLocked("DELETE FROM meeting_transcript_fts WHERE session_id = ?;") { stmt in
                    bindText(stmt, index: 1, value: id)
                    try stepDoneLocked(stmt)
                }
                try withPreparedStatementLocked("DELETE FROM meeting_sessions WHERE id = ?;") { stmt in
                    bindText(stmt, index: 1, value: id)
                    try stepDoneLocked(stmt)
                }
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    /// 跨历史会议联合检索：结合 FTS5 MATCH 与中文 LIKE 子串召回，定位“过去哪场会议几点说过什么”
    public func searchAcrossPastMeetings(
        query: String,
        excludingSessionId: String? = nil,
        limit: Int = 5
    ) throws -> [PastMeetingHit] {
        let terms = Self.extractSearchTerms(from: query)
        guard !terms.isEmpty, limit > 0 else { return [] }

        return try lock.withLock {
            var hitsByKey: [String: PastMeetingHit] = [:]

            let ftsExpression = terms
                .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }
                .joined(separator: " OR ")

            if !ftsExpression.isEmpty {
                let ftsSQL = """
                SELECT t.session_id, COALESCE(s.window_title, '历史会议'), COALESCE(s.started_at, 0), t.speaker, t.timestamp_sec, t.content, t.rowid
                FROM meeting_transcript_fts t
                LEFT JOIN meeting_sessions s ON s.id = t.session_id
                WHERE meeting_transcript_fts MATCH ? AND (? IS NULL OR t.session_id != ?)
                LIMIT ?;
                """
                try withPreparedStatementLocked(ftsSQL) { stmt in
                    bindText(stmt, index: 1, value: ftsExpression)
                    if let excludingSessionId {
                        bindText(stmt, index: 2, value: excludingSessionId)
                        bindText(stmt, index: 3, value: excludingSessionId)
                    } else {
                        sqlite3_bind_null(stmt, 2)
                        sqlite3_bind_null(stmt, 3)
                    }
                    sqlite3_bind_int(stmt, 4, Int32(limit * 2))
                    while try nextRowLocked(stmt) {
                        let sid = columnText(stmt, 0)
                        let sec = sqlite3_column_double(stmt, 4)
                        let content = columnText(stmt, 5)
                        let spkMeta = Self.decodeStoredSpeaker(columnText(stmt, 3))
                        let key = String(sqlite3_column_int64(stmt, 6))
                        hitsByKey[key] = PastMeetingHit(
                            id: key,
                            sessionId: sid,
                            windowTitle: columnText(stmt, 1),
                            startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                            speaker: spkMeta.displayName ?? spkMeta.speaker.displayBadge,
                            elapsedSeconds: sec,
                            content: content
                        )
                    }
                }
            }

            let cappedTerms = Array(terms.prefix(4))
            if hitsByKey.count < limit && !cappedTerms.isEmpty {
                let likeClauses = cappedTerms.map { _ in "t.content LIKE ?" }.joined(separator: " OR ")
                let likeSQL = """
                SELECT t.session_id, COALESCE(s.window_title, '历史会议'), COALESCE(s.started_at, 0), t.speaker, t.timestamp_sec, t.content, t.rowid
                FROM meeting_transcript_fts t
                LEFT JOIN meeting_sessions s ON s.id = t.session_id
                WHERE (\(likeClauses)) AND (? IS NULL OR t.session_id != ?)
                LIMIT ?;
                """
                try withPreparedStatementLocked(likeSQL) { stmt in
                    for (idx, term) in cappedTerms.enumerated() {
                        let pattern = "%\(Self.escapeLikePattern(term))%"
                        bindText(stmt, index: Int32(idx + 1), value: pattern)
                    }
                    let baseIdx = Int32(cappedTerms.count)
                    if let excludingSessionId {
                        bindText(stmt, index: baseIdx + 1, value: excludingSessionId)
                        bindText(stmt, index: baseIdx + 2, value: excludingSessionId)
                    } else {
                        sqlite3_bind_null(stmt, baseIdx + 1)
                        sqlite3_bind_null(stmt, baseIdx + 2)
                    }
                    sqlite3_bind_int(stmt, baseIdx + 3, Int32(limit))
                    while try nextRowLocked(stmt) {
                        let sid = columnText(stmt, 0)
                        let sec = sqlite3_column_double(stmt, 4)
                        let content = columnText(stmt, 5)
                        let spkMeta = Self.decodeStoredSpeaker(columnText(stmt, 3))
                        let key = String(sqlite3_column_int64(stmt, 6))
                        if hitsByKey[key] == nil {
                            hitsByKey[key] = PastMeetingHit(
                                id: key,
                                sessionId: sid,
                                windowTitle: columnText(stmt, 1),
                                startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                                speaker: spkMeta.displayName ?? spkMeta.speaker.displayBadge,
                                elapsedSeconds: sec,
                                content: content
                            )
                        }
                    }
                }
            }

            return hitsByKey.values
                .sorted { $0.startedAt > $1.startedAt }
                .prefix(limit)
                .map { $0 }
        }
    }

    public func appendTranscriptLine(sessionId: String, entry: TranscriptEntry) throws {
        let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let encodedSpeaker = Self.encodeStoredSpeaker(entry)
        try lock.withLock {
            try withPreparedStatementLocked(
                "INSERT INTO meeting_transcript_fts (session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?);"
            ) { stmt in
                bindText(stmt, index: 1, value: sessionId)
                bindText(stmt, index: 2, value: encodedSpeaker)
                sqlite3_bind_double(stmt, 3, entry.elapsedSeconds)
                bindText(stmt, index: 4, value: trimmed)
                try stepDoneLocked(stmt)
            }
            transcriptRowIDs[entry.id] = sqlite3_last_insert_rowid(db)
        }
    }

    public func updateTranscriptLineText(sessionId: String, entry: TranscriptEntry) throws {
        let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let encodedSpeaker = Self.encodeStoredSpeaker(entry)
        try lock.withLock {
            guard let oldRowID = transcriptRowIDs[entry.id] else {
                try withPreparedStatementLocked(
                    "INSERT INTO meeting_transcript_fts (session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?);"
                ) { stmt in
                    bindText(stmt, index: 1, value: sessionId)
                    bindText(stmt, index: 2, value: encodedSpeaker)
                    sqlite3_bind_double(stmt, 3, entry.elapsedSeconds)
                    bindText(stmt, index: 4, value: trimmed)
                    try stepDoneLocked(stmt)
                }
                transcriptRowIDs[entry.id] = sqlite3_last_insert_rowid(db)
                return
            }

            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try withPreparedStatementLocked("DELETE FROM meeting_transcript_fts WHERE rowid = ?;") { stmt in
                    sqlite3_bind_int64(stmt, 1, oldRowID)
                    try stepDoneLocked(stmt)
                }
                try withPreparedStatementLocked(
                    "INSERT INTO meeting_transcript_fts (session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?);"
                ) { stmt in
                    bindText(stmt, index: 1, value: sessionId)
                    bindText(stmt, index: 2, value: encodedSpeaker)
                    sqlite3_bind_double(stmt, 3, entry.elapsedSeconds)
                    bindText(stmt, index: 4, value: trimmed)
                    try stepDoneLocked(stmt)
                }
                transcriptRowIDs[entry.id] = sqlite3_last_insert_rowid(db)
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    public func updateSpeakerNameInSession(sessionId: String, clusterID: String, newName: String) throws {
        let cleanName = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "|", with: " ")
        guard !sessionId.isEmpty, !clusterID.isEmpty, !cleanName.isEmpty else { return }
        let updatedSpeakerToken = "window|\(clusterID)|\(cleanName)"

        try lock.withLock {
            var rowsToReplace: [(rowid: Int64, timestampSec: Double, content: String)] = []
            try withPreparedStatementLocked(
                "SELECT rowid, speaker, timestamp_sec, content FROM meeting_transcript_fts WHERE session_id = ?;"
            ) { stmt in
                bindText(stmt, index: 1, value: sessionId)
                while try nextRowLocked(stmt) {
                    let rowid = sqlite3_column_int64(stmt, 0)
                    let rawSpeaker = columnText(stmt, 1)
                    let decoded = Self.decodeStoredSpeaker(rawSpeaker)
                    if decoded.speaker == .window && decoded.clusterID == clusterID {
                        rowsToReplace.append((rowid, sqlite3_column_double(stmt, 2), columnText(stmt, 3)))
                    }
                }
            }

            guard !rowsToReplace.isEmpty else { return }
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                for row in rowsToReplace {
                    try withPreparedStatementLocked("DELETE FROM meeting_transcript_fts WHERE rowid = ?;") { stmt in
                        sqlite3_bind_int64(stmt, 1, row.rowid)
                        try stepDoneLocked(stmt)
                    }
                    try withPreparedStatementLocked(
                        "INSERT INTO meeting_transcript_fts (session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?);"
                    ) { stmt in
                        bindText(stmt, index: 1, value: sessionId)
                        bindText(stmt, index: 2, value: updatedSpeakerToken)
                        sqlite3_bind_double(stmt, 3, row.timestampSec)
                        bindText(stmt, index: 4, value: row.content)
                        try stepDoneLocked(stmt)
                    }
                }
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    /// Resolve a hit in the same order used by the transcript reader, even for simultaneous speakers.
    public func transcriptOffset(for hit: PastMeetingHit) throws -> Int {
        try lock.withLock {
            let sql = """
                SELECT COUNT(t.rowid) FROM meeting_transcript_fts h LEFT JOIN meeting_transcript_fts t
                ON t.session_id = h.session_id AND (CAST(t.timestamp_sec AS REAL), t.rowid) < (CAST(h.timestamp_sec AS REAL), h.rowid)
                WHERE h.session_id = ? AND h.rowid = ? AND h.content = ? GROUP BY h.rowid;
                """
            var offset: Int?
            try withPreparedStatementLocked(sql) { stmt in
                bindText(stmt, index: 1, value: hit.sessionId)
                sqlite3_bind_int64(stmt, 2, Int64(hit.id) ?? -1)
                bindText(stmt, index: 3, value: hit.content)
                if try nextRowLocked(stmt) { offset = Int(sqlite3_column_int64(stmt, 0)) }
            }
            guard let offset else { throw LocalKnowledgeStoreError.stepFailed("原文已变化，请重新搜索") }
            return offset
        }
    }

    public func fetchTranscriptLines(sessionId: String, limit: Int = 200, offset: Int = 0) throws -> [TranscriptEntry] {
        try lock.withLock {
            var rows: [TranscriptEntry] = []
            try withPreparedStatementLocked(
                "SELECT speaker, timestamp_sec, content FROM meeting_transcript_fts WHERE session_id = ? ORDER BY CAST(timestamp_sec AS REAL), rowid LIMIT ? OFFSET ?;"
            ) { stmt in
                bindText(stmt, index: 1, value: sessionId)
                sqlite3_bind_int(stmt, 2, Int32(clamping: max(1, limit)))
                sqlite3_bind_int64(stmt, 3, Int64(max(0, offset)))
                while try nextRowLocked(stmt) {
                    let rawSpeaker = columnText(stmt, 0)
                    let spk = Self.decodeStoredSpeaker(rawSpeaker)
                    let elapsed = sqlite3_column_double(stmt, 1)
                    let content = columnText(stmt, 2)
                    rows.append(TranscriptEntry(
                        elapsedSeconds: elapsed,
                        speaker: spk.speaker,
                        text: content,
                        isFinal: true,
                        speakerClusterID: spk.clusterID,
                        speakerName: spk.displayName
                    ))
                }
            }
            return rows
        }
    }

    public static func encodeStoredSpeaker(_ entry: TranscriptEntry) -> String {
        guard entry.speaker == .window else {
            return entry.speaker.rawValue
        }
        let cid = (entry.speakerClusterID ?? "").replacingOccurrences(of: "|", with: "-")
        let name = (entry.speakerName ?? "").replacingOccurrences(of: "|", with: " ")
        if cid.isEmpty && name.isEmpty {
            return "window"
        }
        return "window|\(cid)|\(name)"
    }

    public static func decodeStoredSpeaker(_ raw: String) -> (speaker: TranscriptSpeaker, clusterID: String?, displayName: String?) {
        if raw == "mic" { return (.mic, nil, nil) }
        if raw == "note" { return (.note, nil, nil) }
        if raw.hasPrefix("window|") {
            let parts = raw.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            let cid = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil
            let name = parts.count > 2 && !parts[2].isEmpty ? String(parts[2]) : nil
            return (.window, cid, name)
        }
        return (.window, nil, nil)
    }

    public func searchTranscripts(query: String, sessionId: String? = nil, limit: Int = 8) throws -> [String] {
        let terms = Self.extractSearchTerms(from: query)
        guard !terms.isEmpty, limit > 0 else { return [] }
        return try lock.withLock {
            var hits: [String] = []
            for term in terms.prefix(4) {
                let pattern = "%\(Self.escapeLikePattern(term))%"
                let sql: String
                if sessionId != nil {
                    sql = "SELECT speaker, timestamp_sec, content FROM meeting_transcript_fts WHERE session_id = ? AND content LIKE ? LIMIT ?;"
                } else {
                    sql = "SELECT speaker, timestamp_sec, content FROM meeting_transcript_fts WHERE content LIKE ? LIMIT ?;"
                }
                try withPreparedStatementLocked(sql) { stmt in
                    if let sessionId {
                        bindText(stmt, index: 1, value: sessionId)
                        bindText(stmt, index: 2, value: pattern)
                        sqlite3_bind_int(stmt, 3, Int32(limit))
                    } else {
                        bindText(stmt, index: 1, value: pattern)
                        sqlite3_bind_int(stmt, 2, Int32(limit))
                    }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let speaker = columnText(stmt, 0)
                        let sec = Int(sqlite3_column_double(stmt, 1))
                        let content = columnText(stmt, 2)
                        let line = String(format: "[%02d:%02d %@] %@", sec / 60, sec % 60, speaker, content)
                        if !hits.contains(line) {
                            hits.append(line)
                        }
                    }
                }
            }
            return Array(hits.prefix(limit))
        }
    }

    // MARK: - Private SQLite Helpers

    private func deleteSourceLocked(id: String) throws {
        try withPreparedStatementLocked("DELETE FROM knowledge_chunks_fts WHERE source_id = ?;") { stmt in
            bindText(stmt, index: 1, value: id)
            try stepDoneLocked(stmt)
        }
        try withPreparedStatementLocked("DELETE FROM knowledge_chunks WHERE source_id = ?;") { stmt in
            bindText(stmt, index: 1, value: id)
            try stepDoneLocked(stmt)
        }
        try withPreparedStatementLocked("DELETE FROM knowledge_sources WHERE id = ?;") { stmt in
            bindText(stmt, index: 1, value: id)
            try stepDoneLocked(stmt)
        }
    }

    private func executeLocked(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errorMessage) != SQLITE_OK {
            let msg = errorMessage.map { String(cString: $0) } ?? currentErrorMessage()
            sqlite3_free(errorMessage)
            throw LocalKnowledgeStoreError.stepFailed(msg)
        }
    }

    private func withPreparedStatementLocked(_ sql: String, body: (OpaquePointer) throws -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LocalKnowledgeStoreError.prepareFailed(currentErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        try body(stmt)
    }

    private func nextRowLocked(_ stmt: OpaquePointer) throws -> Bool {
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw LocalKnowledgeStoreError.stepFailed(currentErrorMessage())
        }
    }

    private func stepDoneLocked(_ stmt: OpaquePointer) throws {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw LocalKnowledgeStoreError.stepFailed(currentErrorMessage())
        }
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        value.withCString { cString in
            _ = sqlite3_bind_text(stmt, index, cString, -1, sqliteTransientDestructor)
        }
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }

    private func currentErrorMessage() -> String {
        guard let db else { return "数据库已关闭" }
        return String(cString: sqlite3_errmsg(db))
    }

    // MARK: - Chunking & Query Tokenizing

    struct RawChunk {
        let heading: String
        let content: String
    }

    static func chunkText(_ raw: String, defaultHeading: String, maxCharacters: Int) -> [RawChunk] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var chunks: [RawChunk] = []
        var currentHeading = defaultHeading
        var buffer = ""

        func flushBuffer() {
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                buffer = ""
                return
            }
            if trimmed.count <= maxCharacters {
                chunks.append(RawChunk(heading: currentHeading, content: trimmed))
            } else {
                var idx = trimmed.startIndex
                while idx < trimmed.endIndex {
                    let end = trimmed.index(idx, offsetBy: maxCharacters, limitedBy: trimmed.endIndex) ?? trimmed.endIndex
                    chunks.append(RawChunk(heading: currentHeading, content: String(trimmed[idx..<end])))
                    idx = end
                }
            }
            buffer = ""
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                flushBuffer()
                currentHeading = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                if currentHeading.isEmpty { currentHeading = defaultHeading }
                continue
            }
            if buffer.count + line.count + 1 > maxCharacters && !buffer.isEmpty {
                flushBuffer()
            }
            buffer.append(line)
            buffer.append("\n")
        }
        flushBuffer()
        return chunks
    }

    static func extractSearchTerms(from query: String) -> [String] {
        let stopWords: Set<String> = [
            "请问", "什么", "怎么", "如何", "为什么", "一下", "我们", "你们", "这个", "那个", "关于",
            "the", "and", "for", "with", "what", "how", "why", "can", "you", "this", "that"
        ]
        let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let roughParts = query.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && !stopWords.contains($0.lowercased()) }

        var terms: [String] = []
        for part in roughParts {
            if !terms.contains(part) {
                terms.append(part)
            }
            // 对较长纯中文提问提取 2-3 字滑窗词根，提升中文无空格段落匹配率
            let cjkScalars = part.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
            if cjkScalars.count >= 4 {
                let chars = Array(part)
                for i in 0..<(chars.count - 1) where terms.count < 12 {
                    let two = String([chars[i], chars[i + 1]])
                    if !stopWords.contains(two) && !terms.contains(two) {
                        terms.append(two)
                    }
                }
            }
        }
        return Array(terms.prefix(12))
    }

    private static func escapeLikePattern(_ s: String) -> String {
        s.replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
