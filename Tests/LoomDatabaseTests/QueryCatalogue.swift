import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// One query of the catalogue the Phase 4 suites share: `QueryRenderingTests` compares `sql` and `countSQL`,
/// `QueryExecutionTests` compares `rows` with what `fetch()` and `fetchCount()` return (`03-query-dsl.md` §11,
/// requirement 18: "every query of the rendering test").
struct QrCase: Sendable {
  var name: String
  var query: any QueryProtocol
  /// `normalizedSQL(statement().sql)`.
  var sql: String
  /// The one statement `fetchCount()` records, normalised; `nil` where the plan asks for no count text.
  var countSQL: String?
  /// The number of rows `fetch()` returns over the rows of `QrFixture`.
  var rows: Int

  init(_ name: String, _ query: some QueryProtocol, sql: String, count countSQL: String? = nil, rows: Int) {
    self.name = name
    self.query = query
    self.sql = sql
    self.countSQL = countSQL
    self.rows = rows
  }
}

/// Texts the expectations share.
enum QrSQL {
  /// `<UF>` of `03` §5: `UserFile.selectList`.
  static let uf =
    #""user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
  static let user = #""user"."id", "user"."name""#
  static let file = #""file"."id", "file"."path""#
  static let attributes =
    #""attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value""#
  static let audit =
    #""audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
  static let joinFile = #"JOIN "file" ON ("user_file"."file_id" = "file"."id")"#
  static let leftJoinUserFile = #"LEFT JOIN "user_file" ON ("user"."id" = "user_file"."user_id")"#
  static let selfJoin =
    #"JOIN "attributes" AS "other" ON (("attributes"."user_file_id" = "other"."user_file_id") "#
    + #"AND ("attributes"."id" <> "other"."id"))"#
  static let sumSize = #"SUM("user_file"."size")"#

  /// The child statements of a `UserFile` load (`05-relationships.md` §5.1), for `files` distinct files and a
  /// bucket of `parents` parent keys.
  static func fileLoad(_ files: Int) -> String {
    #"SELECT \#(file) FROM "file" WHERE "file"."id" IN (\#(list(files)))"#
  }

  static func attributesLoad(_ parents: Int) -> String {
    #"SELECT \#(attributes) FROM "attributes" WHERE "attributes"."user_file_id" IN (\#(list(parents))) "#
      + #"ORDER BY "attributes"."id""#
  }

  private static func list(_ count: Int) -> String {
    [String](repeating: "?", count: count).joined(separator: ", ")
  }
}

/// The seeded database of the Phase 4 suites: the running example with the rows of
/// `SpSupport.insertRunningRows(on:)` (three user files) and three audit entries.
///
/// | user file | user | file | size | count | attributes |
/// |---|---|---|---|---|---|
/// | 0 | ada | /a | 10 | 2 | color, shape |
/// | 1 | ada | /b | 5 | 4 | |
/// | 2 | grace | /a | 30 | 1 | color |
///
/// `edsger` has no file. The audit entries have `createdAt` NULL, a day before `cutoff` and a day after it, and the
/// revisions 0, 1 and 2.
@DatabaseActor
struct QrFixture {
  let db: Database
  let rows: SpRows
  let audit: [AuditEntry]

  nonisolated static let cutoff = Date(timeIntervalSince1970: 1_750_000_000)

  var user: User { rows.users[0] }

  static func open() async throws -> QrFixture {
    let db = try await SpSupport.open()
    let rows = try await SpSupport.insertRunningRows(on: db)
    // `insertSQL` writes `COALESCE(?, CURRENT_TIMESTAMP)` and the revision 0 (`04-writes.md`), so the NULL date
    // and the revisions are written with raw statements.
    let dates: [Date?] = [nil, cutoff.addingTimeInterval(-86_400), cutoff.addingTimeInterval(86_400)]
    for date in dates {
      _ = try await db.insert(AuditEntry.Draft(createdAt: date, payload: [:], actor: "ada"))
    }
    try await db.exec(raw: #"UPDATE "audit_log" SET "created_at" = NULL WHERE "id" = 1"#)
    try await db.exec(raw: #"UPDATE "audit_log" SET "revision" = "id" - 1"#)
    let audit = try await db.fetch(
      #"SELECT \#(AuditEntry.selectList, mode: .raw) FROM "audit_log" ORDER BY "id""#,
      as: AuditEntry.self
    )
    return QrFixture(db: db, rows: rows, audit: audit)
  }

  /// `fetch().count` and `fetchCount()` of one query.
  static func counts(_ query: some QueryProtocol) async throws -> (fetched: Int, counted: Int) {
    let fetched = try await query.fetch().count
    let counted = try await query.fetchCount()
    return (fetched, counted)
  }

  /// `fetchCount()` and the statements it stepped.
  static func recordedCount(_ query: some QueryProtocol, on db: Database) async throws -> (Int, [String]) {
    try await db.recordingExecutedSQL { try await query.fetchCount() }
  }

  static func sql(_ query: some QueryProtocol) -> String {
    normalizedSQL(query.statement().sql)
  }
}

// MARK: - The rows of `03` §5

extension QrFixture {
  /// The query of every row of the §5 table that has one: the query rows (1 to 7, 10, 14 to 16, 18, 23 to 26) and
  /// the receivers of the `fetchCount` rows (11, 12, 20 to 22), as the table writes them.
  var tableRows: [QrCase] {
    let uf = QrSQL.uf
    let user = self.user
    var cases: [QrCase] = []
    cases.append(
      QrCase(
        "row 1",
        db.from(UserFile.self).where { $0.size > 1024 },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE ("user_file"."size" > ?)"#,
        rows: 0
      )
    )
    cases.append(
      QrCase(
        "row 2",
        db.from(UserFile.self).select(\.size, \.count).where { $0.userID == user.id },
        sql: #"SELECT "user_file"."size", "user_file"."count" FROM "user_file" WHERE ("user_file"."user_id" = ?)"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "row 3",
        db.from(UserFile.self).select { ($0.userID, $0.size.sum()) }.group { [$0.userID] }
          .having { $0.size.sum() > 10 },
        sql: #"SELECT "user_file"."user_id", SUM("user_file"."size") FROM "user_file" "#
          + #"GROUP BY "user_file"."user_id" HAVING (SUM("user_file"."size") > ?)"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "row 4",
        db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.select { ($0.id, $1.path) },
        sql: #"SELECT "user_file"."id", "file"."path" FROM "user_file" \#(QrSQL.joinFile)"#,
        rows: 3
      )
    )
    cases.append(
      QrCase(
        "row 5",
        db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }.selectAll(),
        sql: #"SELECT "user"."id", "user"."name", \#(uf) FROM "user" \#(QrSQL.leftJoinUserFile)"#,
        count: #"SELECT COUNT(*) FROM "user" \#(QrSQL.leftJoinUserFile)"#,
        rows: 4
      )
    )
    cases.append(
      QrCase(
        "row 6",
        db.from(Attributes.self)
          .join(Attributes.self, as: "other") { $0.userFileID == $1.userFileID && $0.id != $1.id }
          .select { ($0.key, $1.key) },
        sql: #"SELECT "attributes"."key", "other"."key" FROM "attributes" \#(QrSQL.selfJoin)"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "row 7",
        db.from(UserFile.self).order(\.size, .desc).order(\.id).limit(20).offset(40),
        sql: #"SELECT \#(uf) FROM "user_file" ORDER BY "user_file"."size" DESC, "user_file"."id" ASC "#
          + "LIMIT ? OFFSET ?",
        rows: 0
      )
    )
    cases.append(
      QrCase(
        "row 10",
        db.from(UserFile.self).where {
          $0.userID.in(db.from(User.self).select(\.id).where { $0.name.like("a%") }.subquery)
        },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE ("user_file"."user_id" IN "#
          + #"(SELECT "user"."id" FROM "user" WHERE ("user"."name" LIKE ?)))"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "row 11",
        db.from(UserFile.self).where { $0.size > 0 },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE ("user_file"."size" > ?)"#,
        count: #"SELECT COUNT(*) FROM "user_file" WHERE ("user_file"."size" > ?)"#,
        rows: 3
      )
    )
    cases.append(
      QrCase(
        "row 12",
        db.from(UserFile.self).group { [$0.userID] },
        sql: #"SELECT \#(uf) FROM "user_file" GROUP BY "user_file"."user_id""#,
        count: #"SELECT COUNT(*) FROM (SELECT \#(uf) FROM "user_file" GROUP BY "user_file"."user_id")"#,
        rows: 2
      )
    )
    return cases + laterTableRows
  }

  private var laterTableRows: [QrCase] {
    let uf = QrSQL.uf
    let cutoff = Self.cutoff
    let maybeDate: TextDate? = nil
    let ids = [rows.files[0].id, rows.files[1].id, File.ID()]
    var cases: [QrCase] = []
    cases.append(
      QrCase(
        "row 14",
        db.from(AuditEntry.self).where { $0.createdAt == nil || $0.createdAt > TextDate(cutoff) },
        sql: #"SELECT \#(QrSQL.audit) FROM "audit_log" WHERE "#
          + #"(("audit_log"."created_at" IS NULL) OR ("audit_log"."created_at" > ?))"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "row 15",
        db.from(AuditEntry.self).where { $0.createdAt.is(maybeDate) },
        sql: #"SELECT \#(QrSQL.audit) FROM "audit_log" WHERE ("audit_log"."created_at" IS ?)"#,
        rows: 1
      )
    )
    cases.append(
      QrCase(
        "row 16",
        db.from(UserFile.self).where { $0.size.between(1, 100) && $0.fileID.in(array: ids) },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE "#
          + #"(("user_file"."size" BETWEEN ? AND ?) AND ("user_file"."file_id" IN (?, ?, ?)))"#,
        rows: 3
      )
    )
    let row18: Query3<UserFile, File, Attributes?, (UserFile.ID, String, String?)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $2.key == nil && $1.path.like("a%") }
      .select { ($0.id, $1.path, $2.value) }
    cases.append(
      QrCase(
        "row 18",
        row18,
        sql: #"SELECT "user_file"."id", "file"."path", "attributes"."value" FROM "user_file" \#(QrSQL.joinFile) "#
          + #"LEFT JOIN "attributes" ON ("user_file"."id" = "attributes"."user_file_id") "#
          + #"WHERE (("attributes"."key" IS NULL) AND ("file"."path" LIKE ?))"#,
        rows: 0
      )
    )
    cases.append(
      QrCase(
        "row 20",
        db.from(UserFile.self).select { $0.size.sum() },
        sql: #"SELECT SUM("user_file"."size") FROM "user_file""#,
        count: #"SELECT COUNT(*) FROM (SELECT SUM("user_file"."size") FROM "user_file")"#,
        rows: 1
      )
    )
    cases.append(
      QrCase(
        "row 21",
        db.from(UserFile.self).select(\.size).where { $0.size > 5 },
        sql: #"SELECT "user_file"."size" FROM "user_file" WHERE ("user_file"."size" > ?)"#,
        count: #"SELECT COUNT(*) FROM (SELECT "user_file"."size" FROM "user_file" WHERE ("user_file"."size" > ?))"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "row 22",
        db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.order(\.size),
        sql: #"SELECT \#(uf) FROM "user_file" \#(QrSQL.joinFile) ORDER BY "user_file"."size" ASC"#,
        count: #"SELECT COUNT(*) FROM "user_file" \#(QrSQL.joinFile)"#,
        rows: 3
      )
    )
    cases.append(
      QrCase(
        "row 23",
        db.from(UserFile.self).where { $0.size.gt(1024).or($0.count.eq(0)) },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE (("user_file"."size" > ?) OR ("user_file"."count" = ?))"#,
        rows: 0
      )
    )
    cases.append(
      QrCase(
        "row 24",
        db.from(User.self).leftJoin(UserFile.self) { $0.id.eq($1.userID) }
          .where { $1.size.lt(10).or($1.id.isNull()) },
        sql: #"SELECT "user"."id", "user"."name" FROM "user" \#(QrSQL.leftJoinUserFile) "#
          + #"WHERE (("user_file"."size" < ?) OR ("user_file"."id" IS NULL))"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "row 25",
        db.from(UserFile.self).where { $0.size > 1024 }.where { $0.count > 0 },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE (("user_file"."size" > ?) AND ("user_file"."count" > ?))"#,
        rows: 0
      )
    )
    cases.append(
      QrCase(
        "row 26",
        db.from(UserFile.self).where { $0.size > 1024 }.where { $0.count > 0 }.where { $0.size < 4096 },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE "#
          + #"((("user_file"."size" > ?) AND ("user_file"."count" > ?)) AND ("user_file"."size" < ?))"#,
        rows: 0
      )
    )
    return cases
  }
}

// MARK: - Clauses (`03` §6.2 rules 8 and 9, §3.4)

extension QrFixture {
  /// Folded `where`, `having` and `group(by:)` calls, paging and aliases.
  var clauseCases: [QrCase] {
    let uf = QrSQL.uf
    var cases: [QrCase] = []
    cases.append(
      QrCase(
        "a disjunction, then a second where",
        db.from(UserFile.self).where { $0.size > 20 || $0.count == 4 }.where { $0.size < 4096 },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE "#
          + #"((("user_file"."size" > ?) OR ("user_file"."count" = ?)) AND ("user_file"."size" < ?))"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "a where before a join and one after it",
        db.from(UserFile.self).where { $0.size > 6 }.join(File.self) { $0.fileID == $1.id }
          .where { $1.path.like("/a%") },
        sql: #"SELECT \#(uf) FROM "user_file" \#(QrSQL.joinFile) "#
          + #"WHERE (("user_file"."size" > ?) AND ("file"."path" LIKE ?))"#,
        count: #"SELECT COUNT(*) FROM "user_file" \#(QrSQL.joinFile) "#
          + #"WHERE (("user_file"."size" > ?) AND ("file"."path" LIKE ?))"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "two having calls",
        db.from(UserFile.self).select { ($0.userID, $0.size.sum()) }.group { [$0.userID] }
          .having { $0.size.sum() > 10 }
          .having { $0.size.sum() < 100 },
        sql: #"SELECT "user_file"."user_id", \#(QrSQL.sumSize) FROM "user_file" GROUP BY "user_file"."user_id" "#
          + #"HAVING ((SUM("user_file"."size") > ?) AND (SUM("user_file"."size") < ?))"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "two group calls",
        db.from(UserFile.self).select { ($0.userID, $0.fileID, $0.size.sum()) }.group { [$0.userID] }
          .group { [$0.fileID] },
        sql: #"SELECT "user_file"."user_id", "user_file"."file_id", \#(QrSQL.sumSize) FROM "user_file" "#
          + #"GROUP BY "user_file"."user_id", "user_file"."file_id""#,
        rows: 3
      )
    )
    cases.append(
      QrCase(
        "offset without limit",
        db.from(UserFile.self).order(\.size).offset(1),
        sql: #"SELECT \#(uf) FROM "user_file" ORDER BY "user_file"."size" ASC LIMIT -1 OFFSET ?"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "limit and offset",
        db.from(UserFile.self).order(\.size).limit(2).offset(1),
        sql: #"SELECT \#(uf) FROM "user_file" ORDER BY "user_file"."size" ASC LIMIT ? OFFSET ?"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "order with a null ordering",
        db.from(AuditEntry.self).order { [$0.createdAt.desc(nulls: .last), $0.id.asc(nulls: .first)] },
        sql: #"SELECT \#(QrSQL.audit) FROM "audit_log" "#
          + #"ORDER BY "audit_log"."created_at" DESC NULLS LAST, "audit_log"."id" ASC NULLS FIRST"#,
        count: #"SELECT COUNT(*) FROM "audit_log""#,
        rows: 3
      )
    )
    return cases + aliasCases
  }

  /// `03` §3.4 "Qualifiers and aliases": the clause reads `"table" AS "alias"` and every column of the namespace
  /// is qualified with the alias.
  var aliasCases: [QrCase] {
    let uf = QrSQL.uf
    var cases: [QrCase] = []
    cases.append(
      QrCase(
        "an aliased join in where and selectAll",
        db.from(UserFile.self).join(File.self, as: "f") { $0.fileID == $1.id }.where { $1.path.like("/a%") }
          .selectAll(),
        sql: #"SELECT \#(uf), "f"."id", "f"."path" FROM "user_file" "#
          + #"JOIN "file" AS "f" ON ("user_file"."file_id" = "f"."id") WHERE ("f"."path" LIKE ?)"#,
        count: #"SELECT COUNT(*) FROM "user_file" JOIN "file" AS "f" ON ("user_file"."file_id" = "f"."id") "#
          + #"WHERE ("f"."path" LIKE ?)"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "an aliased left join in select, order and group",
        db.from(User.self).leftJoin(UserFile.self, as: "uf") { $0.id == $1.userID }
          .select { ($0.name, $1.size.sum()) }
          .group { user, userFile in [user.id, userFile.userID] }
          .order { [$1.size.sum().desc(), $0.id.asc()] },
        sql: #"SELECT "user"."name", SUM("uf"."size") FROM "user" "#
          + #"LEFT JOIN "user_file" AS "uf" ON ("user"."id" = "uf"."user_id") "#
          + #"GROUP BY "user"."id", "uf"."user_id" ORDER BY SUM("uf"."size") DESC, "user"."id" ASC"#,
        rows: 3
      )
    )
    cases.append(
      QrCase(
        "an alias that needs quoting",
        db.from(UserFile.self).join(File.self, as: #"the "f""#) { $0.fileID == $1.id }.select { $1.path },
        sql: #"SELECT "the ""f"""."path" FROM "user_file" "#
          + #"JOIN "file" AS "the ""f""" ON ("user_file"."file_id" = "the ""f"""."id")"#,
        rows: 3
      )
    )
    return cases
  }
}

// MARK: - `fetchCount` (`03` §6.2 rule 10) and subqueries (rule 14)

extension QrFixture {
  /// The queries `fetchCount` counts in its short form: whole records, with nothing but joins, `where` and `order`.
  var shortCountCases: [QrCase] {
    let uf = QrSQL.uf
    var cases: [QrCase] = []
    cases.append(
      QrCase(
        "whole records",
        db.from(UserFile.self),
        sql: #"SELECT \#(uf) FROM "user_file""#,
        count: #"SELECT COUNT(*) FROM "user_file""#,
        rows: 3
      )
    )
    cases.append(
      QrCase(
        "whole records with order",
        db.from(UserFile.self).where { $0.size > 6 }.order(\.size, .desc).order { [$0.count.asc()] },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE ("user_file"."size" > ?) "#
          + #"ORDER BY "user_file"."size" DESC, "user_file"."count" ASC"#,
        count: #"SELECT COUNT(*) FROM "user_file" WHERE ("user_file"."size" > ?)"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "after a left join",
        db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID },
        sql: #"SELECT \#(QrSQL.user) FROM "user" \#(QrSQL.leftJoinUserFile)"#,
        count: #"SELECT COUNT(*) FROM "user" \#(QrSQL.leftJoinUserFile)"#,
        rows: 4
      )
    )
    cases.append(
      QrCase(
        "selectAll with where and order",
        db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.selectAll().where { $1.path == "/a" }
          .order { [$1.path.asc()] },
        sql: #"SELECT \#(uf), \#(QrSQL.file) FROM "user_file" \#(QrSQL.joinFile) "#
          + #"WHERE ("file"."path" = ?) ORDER BY "file"."path" ASC"#,
        count: #"SELECT COUNT(*) FROM "user_file" \#(QrSQL.joinFile) WHERE ("file"."path" = ?)"#,
        rows: 2
      )
    )
    return cases
  }

  /// The queries `fetchCount` wraps: every projection, `group`, `having`, `distinct`, `limit` and `offset`.
  var wrappedCountCases: [QrCase] {
    let uf = QrSQL.uf
    let sum = QrSQL.sumSize
    var cases: [QrCase] = []
    cases.append(
      QrCase(
        "an aggregate over no matching row",
        db.from(UserFile.self).select { $0.size.sum() }.where { $0.size < 0 },
        sql: #"SELECT \#(sum) FROM "user_file" WHERE ("user_file"."size" < ?)"#,
        count: #"SELECT COUNT(*) FROM (SELECT \#(sum) FROM "user_file" WHERE ("user_file"."size" < ?))"#,
        rows: 1
      )
    )
    cases.append(
      QrCase(
        "an aggregate with a having that is false",
        db.from(UserFile.self).select { $0.size.sum() }.having { $0.size.sum() > 1000 },
        sql: #"SELECT \#(sum) FROM "user_file" HAVING (\#(sum) > ?)"#,
        count: #"SELECT COUNT(*) FROM (SELECT \#(sum) FROM "user_file" HAVING (\#(sum) > ?))"#,
        rows: 0
      )
    )
    cases.append(
      QrCase(
        "an aggregate with a having that is true",
        db.from(UserFile.self).select { $0.size.sum() }.having { $0.size.sum() > 10 },
        sql: #"SELECT \#(sum) FROM "user_file" HAVING (\#(sum) > ?)"#,
        count: #"SELECT COUNT(*) FROM (SELECT \#(sum) FROM "user_file" HAVING (\#(sum) > ?))"#,
        rows: 1
      )
    )
    // The binders are 6 and then 20: the other order counts no group.
    cases.append(
      QrCase(
        "group with having",
        db.from(UserFile.self).select { ($0.userID, $0.size.sum()) }.where { $0.size > 6 }.group { [$0.userID] }
          .having { $0.size.sum() < 20 },
        sql: #"SELECT "user_file"."user_id", \#(sum) FROM "user_file" WHERE ("user_file"."size" > ?) "#
          + #"GROUP BY "user_file"."user_id" HAVING (\#(sum) < ?)"#,
        count: #"SELECT COUNT(*) FROM (SELECT "user_file"."user_id", \#(sum) FROM "user_file" "#
          + #"WHERE ("user_file"."size" > ?) GROUP BY "user_file"."user_id" HAVING (\#(sum) < ?))"#,
        rows: 1
      )
    )
    cases.append(
      QrCase(
        "a distinct projection",
        db.from(UserFile.self).select(\.userID).distinct(),
        sql: #"SELECT DISTINCT "user_file"."user_id" FROM "user_file""#,
        count: #"SELECT COUNT(*) FROM (SELECT DISTINCT "user_file"."user_id" FROM "user_file")"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "distinct whole records",
        db.from(UserFile.self).distinct(),
        sql: #"SELECT DISTINCT \#(uf) FROM "user_file""#,
        count: #"SELECT COUNT(*) FROM (SELECT DISTINCT \#(uf) FROM "user_file")"#,
        rows: 3
      )
    )
    cases.append(
      QrCase(
        "limit",
        db.from(UserFile.self).limit(2),
        sql: #"SELECT \#(uf) FROM "user_file" LIMIT ?"#,
        count: #"SELECT COUNT(*) FROM (SELECT \#(uf) FROM "user_file" LIMIT ?)"#,
        rows: 2
      )
    )
    cases.append(
      QrCase(
        "offset",
        db.from(UserFile.self).offset(1),
        sql: #"SELECT \#(uf) FROM "user_file" LIMIT -1 OFFSET ?"#,
        count: #"SELECT COUNT(*) FROM (SELECT \#(uf) FROM "user_file" LIMIT -1 OFFSET ?)"#,
        rows: 2
      )
    )
    // The binders are 20, 3 and 0: every other order of the three values counts 0 or 3 rows.
    cases.append(
      QrCase(
        "where, limit and offset",
        db.from(UserFile.self).where { $0.size > 20 }.limit(3).offset(0),
        sql: #"SELECT \#(uf) FROM "user_file" WHERE ("user_file"."size" > ?) LIMIT ? OFFSET ?"#,
        count: #"SELECT COUNT(*) FROM (SELECT \#(uf) FROM "user_file" WHERE ("user_file"."size" > ?) "#
          + "LIMIT ? OFFSET ?)",
        rows: 1
      )
    )
    // Two selected columns of each name inside the wrapper (§6.2 rule 10).
    cases.append(
      QrCase(
        "a self-join selectAll with distinct",
        db.from(Attributes.self)
          .join(Attributes.self, as: "other") { $0.userFileID == $1.userFileID && $0.id != $1.id }
          .selectAll()
          .distinct(),
        sql: #"SELECT DISTINCT \#(QrSQL.attributes), "other"."id", "other"."user_file_id", "other"."key", "#
          + #""other"."value" FROM "attributes" \#(QrSQL.selfJoin)"#,
        count: #"SELECT COUNT(*) FROM (SELECT DISTINCT \#(QrSQL.attributes), "other"."id", "#
          + #""other"."user_file_id", "other"."key", "other"."value" FROM "attributes" \#(QrSQL.selfJoin))"#,
        rows: 2
      )
    )
    return cases
  }

  /// `Subquery` and `in(_:)` (§6.2 rule 14).
  var subqueryCases: [QrCase] {
    let uf = QrSQL.uf
    let adas = db.from(User.self).select(\.id).where { $0.name.like("a%") }.subquery
    var cases: [QrCase] = []
    // The binders are 6, "a%" and 1: with the two numbers exchanged no row matches.
    cases.append(
      QrCase(
        "in(_:) between two predicates",
        db.from(UserFile.self).where { $0.size > 6 }.where { $0.userID.in(adas) }.where { $0.count > 1 },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE ((("user_file"."size" > ?) AND ("user_file"."user_id" IN "#
          + #"(SELECT "user"."id" FROM "user" WHERE ("user"."name" LIKE ?)))) AND ("user_file"."count" > ?))"#,
        count: #"SELECT COUNT(*) FROM "user_file" WHERE ((("user_file"."size" > ?) AND "#
          + #"("user_file"."user_id" IN (SELECT "user"."id" FROM "user" WHERE ("user"."name" LIKE ?)))) "#
          + #"AND ("user_file"."count" > ?))"#,
        rows: 1
      )
    )
    cases.append(
      QrCase(
        "notIn(_:)",
        db.from(UserFile.self).where { $0.userID.notIn(adas) },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE ("user_file"."user_id" NOT IN "#
          + #"(SELECT "user"."id" FROM "user" WHERE ("user"."name" LIKE ?)))"#,
        rows: 1
      )
    )
    cases.append(
      QrCase(
        "in(_:) on an optional column",
        db.from(SpNode.self).where { $0.parentID.in(SpNode.all().select(\.id).where { $0.name == "root" }.subquery) },
        sql: #"SELECT "sp_node"."id", "sp_node"."parent_id", "sp_node"."name" FROM "sp_node" WHERE "#
          + #"("sp_node"."parent_id" IN (SELECT "sp_node"."id" FROM "sp_node" WHERE ("sp_node"."name" = ?)))"#,
        rows: 0
      )
    )
    // The binders are 4 and then 1: the largest size among the counts above 1 is 10.
    cases.append(
      QrCase(
        "a subquery as a scalar",
        db.from(UserFile.self).where { $0.count < 4 }
          .where { $0.size == UserFile.all().select { $0.size.max() }.where { $0.count > 1 }.subquery },
        sql: #"SELECT \#(uf) FROM "user_file" WHERE (("user_file"."count" < ?) AND ("user_file"."size" = "#
          + #"(SELECT MAX("user_file"."size") FROM "user_file" WHERE ("user_file"."count" > ?))))"#,
        rows: 1
      )
    )
    return cases
  }

  /// Every query of `QueryRenderingTests`.
  var catalogue: [QrCase] {
    tableRows + clauseCases + shortCountCases + wrappedCountCases + subqueryCases
  }
}
