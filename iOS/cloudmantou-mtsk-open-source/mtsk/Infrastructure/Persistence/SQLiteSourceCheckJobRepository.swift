//
//  SQLiteSourceCheckJobRepository.swift
//  mtsk
//
//  Persistent checkpoints for source-check batches: jobs, per-source states,
//  and completed results. Finished sources are never re-run on resume.
//

import Foundation

actor SQLiteSourceCheckJobRepository: SourceCheckJobRepositoryProtocol {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func saveJob(_ job: SourceCheckJobRecord) async throws {
        try await database.execute(
            """
            INSERT OR REPLACE INTO source_check_jobs (
                id, created_at, keyword, mode, status, total_count, finished_at, auto_disable
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(job.jobID),
                .double(job.createdAt.timeIntervalSince1970),
                .text(job.keyword),
                .text(job.mode),
                .text(job.status.rawValue),
                .integer(Int64(job.totalCount)),
                job.finishedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                .integer(job.autoDisable ? 1 : 0)
            ]
        )
    }

    func updateJobStatus(id: String, status: SourceCheckJobStatus, finishedAt: Date? = nil) async throws {
        if let finishedAt {
            try await database.execute(
                "UPDATE source_check_jobs SET status = ?, finished_at = ? WHERE id = ?;",
                bindings: [.text(status.rawValue), .double(finishedAt.timeIntervalSince1970), .text(id)]
            )
        } else {
            try await database.execute(
                "UPDATE source_check_jobs SET status = ? WHERE id = ?;",
                bindings: [.text(status.rawValue), .text(id)]
            )
        }
    }

    func updateJobTotalCount(id: String, totalCount: Int) async throws {
        try await database.execute(
            "UPDATE source_check_jobs SET total_count = ? WHERE id = ?;",
            bindings: [.integer(Int64(totalCount)), .text(id)]
        )
    }

    func fetchJob(id: String) async throws -> SourceCheckJobRecord? {
        let rows = try await database.query("SELECT * FROM source_check_jobs WHERE id = ? LIMIT 1;", bindings: [.text(id)])
        return rows.first.map { decodeJob(row: $0) }
    }

    /// Latest job that still has unfinished work (running/paused, or items
    /// left behind by a dead process). Nil when everything is settled.
    func latestUnfinishedJob() async throws -> SourceCheckJobRecord? {
        let rows = try await database.query(
            """
            SELECT j.* FROM source_check_jobs j
            WHERE j.status IN ('running', 'paused')
               OR EXISTS (
                    SELECT 1 FROM source_check_items i
                    WHERE i.job_id = j.id
                      AND i.status IN ('pending', 'running', 'interrupted', 'cancelled')
               )
            ORDER BY j.created_at DESC LIMIT 1;
            """
        )
        return rows.first.map { decodeJob(row: $0) }
    }

    func saveItem(_ item: SourceCheckItemRecord) async throws {
        try await database.execute(
            """
            INSERT OR REPLACE INTO source_check_items (
                job_id, source_alias, source_name, source_revision, status,
                outcome, failure_group, stages_json, started_at, finished_at, note
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(item.jobID),
                .text(item.sourceAlias),
                .text(item.sourceName),
                .double(item.sourceRevision),
                .text(item.status.rawValue),
                item.outcomeRaw.map { .text($0) } ?? .null,
                item.failureGroup.map { .text($0) } ?? .null,
                item.stagesJSON.map { .text($0) } ?? .null,
                item.startedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                item.finishedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                item.note.map { .text($0) } ?? .null
            ]
        )
    }

    func items(jobID: String) async throws -> [SourceCheckItemRecord] {
        let rows = try await database.query(
            "SELECT * FROM source_check_items WHERE job_id = ? ORDER BY rowid ASC;",
            bindings: [.text(jobID)]
        )
        return rows.map { decodeItem(row: $0) }
    }

    /// Items stuck in `running` belong to a dead process: mark them
    /// `interrupted` so resume restarts them from the flow entrypoint.
    /// Returns the number of rows repaired.
    @discardableResult
    func markStaleRunningAsInterrupted() async throws -> Int {
        let rows = try await database.query(
            "SELECT job_id, source_alias FROM source_check_items WHERE status = 'running';"
        )
        guard !rows.isEmpty else { return 0 }
        try await database.execute(
            "UPDATE source_check_items SET status = 'interrupted', note = '上次运行中断' WHERE status = 'running';"
        )
        return rows.count
    }

    func deleteJob(id: String) async throws {
        try await database.executeTransaction([
            SQLiteStatement("DELETE FROM source_check_items WHERE job_id = ?;", bindings: [.text(id)]),
            SQLiteStatement("DELETE FROM source_check_jobs WHERE id = ?;", bindings: [.text(id)])
        ])
    }

    private func decodeJob(row: [String: SQLiteValue]) -> SourceCheckJobRecord {
        SourceCheckJobRecord(
            jobID: row.string("id"),
            createdAt: Date(timeIntervalSince1970: row.double("created_at")),
            keyword: row.string("keyword"),
            mode: row.string("mode"),
            status: SourceCheckJobStatus(rawValue: row.string("status")) ?? .cancelled,
            totalCount: Int(row.integer("total_count")),
            finishedAt: optionalDate(row, key: "finished_at"),
            autoDisable: row.integer("auto_disable") != 0
        )
    }

    private func decodeItem(row: [String: SQLiteValue]) -> SourceCheckItemRecord {
        SourceCheckItemRecord(
            jobID: row.string("job_id"),
            sourceAlias: row.string("source_alias"),
            sourceName: row.string("source_name"),
            sourceRevision: row.double("source_revision"),
            status: SourceCheckItemStatus(rawValue: row.string("status")) ?? .interrupted,
            outcomeRaw: row.optionalString("outcome"),
            failureGroup: row.optionalString("failure_group"),
            stagesJSON: row.optionalString("stages_json"),
            startedAt: optionalDate(row, key: "started_at"),
            finishedAt: optionalDate(row, key: "finished_at"),
            note: row.optionalString("note")
        )
    }

    private func optionalDate(_ row: [String: SQLiteValue], key: String) -> Date? {
        guard let value = row[key] else { return nil }
        if case .null = value { return nil }
        let timestamp = row.double(key)
        guard timestamp > 0 else { return nil }
        return Date(timeIntervalSince1970: timestamp)
    }
}
