import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `03-query-dsl.md` §11 `QueryRenderingTests`: the texts of §5 and of §6.2. A query is compared through
/// `normalizedSQL(statement().sql)`; what only executes (the bulk writes, `fetchCount`, `fetchOne`) is run against
/// the seeded database of `QrFixture` and compared through the recording.
///
/// Row 13 of §5 does not compile and is a `CompileFailTests` fixture.
@DatabaseActor
@Suite struct QueryRenderingTests {
  /// Compares the statement of every case, and its count text where it has one.
  private func check(_ cases: [QrCase], on db: Database) async throws {
    for testCase in cases {
      #expect(QrFixture.sql(testCase.query) == testCase.sql, "\(testCase.name)")
      guard let countSQL = testCase.countSQL else {
        continue
      }
      let (count, recording) = try await QrFixture.recordedCount(testCase.query, on: db)
      #expect(recording.map(normalizedSQL) == [countSQL], "\(testCase.name)")
      #expect(count == testCase.rows, "\(testCase.name)")
    }
  }

  // MARK: §5

  /// §5 rows 1 to 7, 10, 14 to 16, 18 and 23 to 26, and the two renderings of `fetchCount` in rows 11, 12 and 20
  /// to 22: each count is the one statement of its recording.
  @Test func tableRows() async throws {
    let fixture = try await QrFixture.open()
    defer { fixture.db.close() }
    let cases = fixture.tableRows
    #expect(
      cases.map(\.name)
        == [1, 2, 3, 4, 5, 6, 7, 10, 11, 12, 14, 15, 16, 18, 20, 21, 22, 23, 24, 25, 26].map { "row \($0)" }
    )
    let counted = cases.filter { $0.countSQL != nil }.map(\.name)
    #expect(counted == ["row 5", "row 11", "row 12", "row 20", "row 21", "row 22"])
    try await check(cases, on: fixture.db)
  }

  /// §5 rows 8, 9, 17 and 19, the bulk writes: the recording of each is its one statement.
  @Test func bulkWriteRows() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let user = fixture.user

    let (row8, recording8) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where { $0.userID == user.id }.update {
        $0.set(\.count, to: $0.count + 1)
        $0.set(\.size, to: 0)
      }
    }
    #expect(
      recording8.map(normalizedSQL)
        == [
          #"UPDATE "user_file" SET "count" = ("user_file"."count" + ?), "size" = ? "#
            + #"WHERE ("user_file"."user_id" = ?)"#
        ]
    )
    #expect(row8 == 2)

    let (row9, recording9) = try await db.recordingExecutedSQL {
      try await db.from(Attributes.self).where { $0.key.like("tmp%") }.delete()
    }
    #expect(recording9.map(normalizedSQL) == [#"DELETE FROM "attributes" WHERE ("attributes"."key" LIKE ?)"#])
    #expect(row9 == 0)

    let (row17, recording17) = try await db.recordingExecutedSQL {
      try await db.from(AuditEntry.self).where { $0.revision > 0 }.update(\.actor, to: "system")
    }
    #expect(
      recording17.map(normalizedSQL)
        == [
          #"UPDATE "audit_log" SET "actor" = ?, "revision" = ("audit_log"."revision" + 1) "#
            + #"WHERE ("audit_log"."revision" > ?)"#
        ]
    )
    #expect(row17 == 2)

    let (row19, recording19) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self)
        .where { $0.fileID.in(db.from(File.self).where { $0.path.like("b%") }.select(\.id).subquery) }
        .delete()
    }
    #expect(
      recording19.map(normalizedSQL)
        == [
          #"DELETE FROM "user_file" WHERE ("user_file"."file_id" IN "#
            + #"(SELECT "file"."id" FROM "file" WHERE ("file"."path" LIKE ?)))"#
        ]
    )
    #expect(row19 == 0)
  }

  // MARK: Clause order (requirement 1, §6.1 rule 4)

  /// `select.where` and `where.select` render identically, and so does every other order of the clauses.
  @Test func clauseOrderIndependence() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))

    let selectFirst = db.from(UserFile.self).select(\.size, \.count).where { $0.userID == user.id }
    let whereFirst = db.from(UserFile.self).where { $0.userID == user.id }.select(\.size, \.count)
    #expect(selectFirst.statement().sql == whereFirst.statement().sql)
    #expect(
      QrFixture.sql(whereFirst)
        == #"SELECT "user_file"."size", "user_file"."count" FROM "user_file" WHERE ("user_file"."user_id" = ?)"#
    )

    // Every clause once, written in the order of the statement and in the reverse order.
    let forwards = db.from(UserFile.self).distinct().select { ($0.userID, $0.size.sum()) }.where { $0.size > 1 }
      .group { [$0.userID] }
      .having { $0.size.sum() > 10 }
      .order(\.userID)
      .limit(5)
      .offset(1)
    let backwards = db.from(UserFile.self).offset(1).limit(5).order(\.userID).having { $0.size.sum() > 10 }
      .group { [$0.userID] }
      .where { $0.size > 1 }
      .select { ($0.userID, $0.size.sum()) }
      .distinct()
    #expect(forwards.statement().sql == backwards.statement().sql)
    #expect(
      QrFixture.sql(backwards)
        == #"SELECT DISTINCT "user_file"."user_id", \#(QrSQL.sumSize) FROM "user_file" "#
        + #"WHERE ("user_file"."size" > ?) GROUP BY "user_file"."user_id" HAVING (\#(QrSQL.sumSize) > ?) "#
        + #"ORDER BY "user_file"."user_id" ASC LIMIT ? OFFSET ?"#
    )

    // §6.1 rule 4: a clause over the tables already present renders the same before and after a later join.
    let before = db.from(UserFile.self).where { $0.size > 1 }.order(\.size).select(\.size)
      .join(File.self) { $0.fileID == $1.id }
    let after = db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.select(\.size).order(\.size)
      .where { userFile, _ in userFile.size > 1 }
    #expect(before.statement().sql == after.statement().sql)
    #expect(
      QrFixture.sql(before)
        == #"SELECT "user_file"."size" FROM "user_file" \#(QrSQL.joinFile) WHERE ("user_file"."size" > ?) "#
        + #"ORDER BY "user_file"."size" ASC"#
    )

    // A clause method returns a new value and leaves its receiver as it was.
    let base = db.from(UserFile.self)
    _ = base.where { $0.size > 1 }.limit(1).distinct()
    #expect(QrFixture.sql(base) == #"SELECT \#(QrSQL.uf) FROM "user_file""#)
    // `excludingRelationships()` is not part of the text.
    #expect(base.excludingRelationships().statement().sql == base.statement().sql)
  }

  // MARK: Several calls of one clause (§6.2 rule 8)

  /// Two and three `where` calls render rows 25 and 26, the text of `&&` in one closure, and bind their values in
  /// call order.
  @Test func severalWhereCalls() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let uf = QrSQL.uf

    let two = db.from(UserFile.self).where { $0.size > 1024 }.where { $0.count > 0 }
    #expect(
      QrFixture.sql(two)
        == #"SELECT \#(uf) FROM "user_file" WHERE (("user_file"."size" > ?) AND ("user_file"."count" > ?))"#
    )
    #expect(
      two.statement().sql == db.from(UserFile.self).where { $0.size > 1024 && $0.count > 0 }.statement().sql
    )
    let three = two.where { $0.size < 4096 }
    #expect(
      QrFixture.sql(three)
        == #"SELECT \#(uf) FROM "user_file" WHERE "#
        + #"((("user_file"."size" > ?) AND ("user_file"."count" > ?)) AND ("user_file"."size" < ?))"#
    )
    #expect(
      three.statement().sql
        == db.from(UserFile.self).where { $0.size > 1024 && $0.count > 0 && $0.size < 4096 }.statement().sql
    )
    #expect(two.statement().binders.count == 2 && three.statement().binders.count == 3)

    // Binders in call order: of the six orders of 7, 1 and 20 only this one matches a row, the first user file
    // (size 10, count 2).
    let split = db.from(UserFile.self).where { $0.size > 7 }.where { $0.count > 1 }.where { $0.size < 20 }
    let single = db.from(UserFile.self).where { $0.size > 7 && $0.count > 1 && $0.size < 20 }
    #expect(split.statement().sql == three.statement().sql)
    #expect(try await split.fetch().map(\.id) == [fixture.rows.userFiles[0].id])
    #expect(try await single.fetch().map(\.id) == [fixture.rows.userFiles[0].id])
    #expect(try await split.fetchCount() == 1)

    // A disjunction keeps its own parentheses inside the fold: ((a OR b) AND c).
    let disjunction = db.from(UserFile.self).where { $0.size > 20 || $0.count == 4 }.where { $0.size < 4096 }
    #expect(
      QrFixture.sql(disjunction)
        == #"SELECT \#(uf) FROM "user_file" WHERE "#
        + #"((("user_file"."size" > ?) OR ("user_file"."count" = ?)) AND ("user_file"."size" < ?))"#
    )
    #expect(
      try await disjunction.order(\.size).fetch().map(\.id)
        == [fixture.rows.userFiles[1].id, fixture.rows.userFiles[2].id]
    )

    // A `where` before a join and one after it fold into one WHERE; the bulk writes and `fetchCount` render the
    // same WHERE text (covered by `tableRows` and `fetchCountRenderings`).
    let aroundJoin = db.from(UserFile.self).where { $0.size > 6 }.join(File.self) { $0.fileID == $1.id }
      .where { $1.path.like("/a%") }
    #expect(
      QrFixture.sql(aroundJoin)
        == #"SELECT \#(uf) FROM "user_file" \#(QrSQL.joinFile) "#
        + #"WHERE (("user_file"."size" > ?) AND ("file"."path" LIKE ?))"#
    )
    #expect(
      aroundJoin.statement().sql
        == db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
        .where { $0.size > 6 && $1.path.like("/a%") }
        .statement().sql
    )
    try await check(fixture.clauseCases, on: db)
  }

  /// Two `having` calls render `HAVING ((…) AND (…))`, and two `group(by:)` calls one `GROUP BY` with the terms of
  /// both in call order.
  @Test func severalHavingAndGroupCalls() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let grouped = db.from(UserFile.self).select { ($0.userID, $0.size.sum()) }.group { [$0.userID] }

    let having = grouped.having { $0.size.sum() > 10 }.having { $0.size.sum() < 100 }
    #expect(
      QrFixture.sql(having)
        == #"SELECT "user_file"."user_id", \#(QrSQL.sumSize) FROM "user_file" GROUP BY "user_file"."user_id" "#
        + #"HAVING ((SUM("user_file"."size") > ?) AND (SUM("user_file"."size") < ?))"#
    )
    #expect(
      having.statement().sql
        == grouped.having { $0.size.sum() > 10 && $0.size.sum() < 100 }.statement().sql
    )
    // Binders in call order: sums above 20 and below 40 are grace's 30; the other order matches no group.
    let rows = try await grouped.having { $0.size.sum() > 20 }.having { $0.size.sum() < 40 }.fetch()
    #expect(rows.count == 1)
    #expect(rows.first?.0 == fixture.rows.users[1].id && rows.first?.1 == 30)

    let groups = db.from(UserFile.self).select { $0.size.sum() }.group { [$0.userID] }.group { [$0.fileID] }
    #expect(
      QrFixture.sql(groups)
        == #"SELECT \#(QrSQL.sumSize) FROM "user_file" GROUP BY "user_file"."user_id", "user_file"."file_id""#
    )
    #expect(
      groups.statement().sql
        == db.from(UserFile.self).select { $0.size.sum() }.group { [$0.userID, $0.fileID] }.statement().sql
    )
    // Both forms of `order` append as well.
    let ordered = db.from(UserFile.self).order(\.size, .desc).order { [$0.count.asc(), $0.id.desc()] }.order(\.id)
    #expect(
      QrFixture.sql(ordered)
        == #"SELECT \#(QrSQL.uf) FROM "user_file" ORDER BY "user_file"."size" DESC, "user_file"."count" ASC, "#
        + #""user_file"."id" DESC, "user_file"."id" ASC"#
    )
  }

  // MARK: LIMIT and OFFSET (§6.2 rules 9 and 11)

  /// `offset` without `limit` renders `LIMIT -1 OFFSET ?`, and the counts of `limit` and `offset` are bound.
  @Test func offsetWithoutLimit() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let ordered = db.from(UserFile.self).select(\.size).order(\.size)
    let head = #"SELECT "user_file"."size" FROM "user_file" ORDER BY "user_file"."size" ASC"#

    let offset = ordered.offset(1)
    #expect(QrFixture.sql(offset) == head + " LIMIT -1 OFFSET ?")
    #expect(offset.statement().binders.count == 1)
    #expect(try await offset.fetch() == [10, 30])

    #expect(QrFixture.sql(ordered.limit(2)) == head + " LIMIT ?")
    #expect(QrFixture.sql(ordered.limit(2).offset(1)) == head + " LIMIT ? OFFSET ?")
    #expect(ordered.limit(2).offset(1).statement().binders.count == 2)
    // The limit is bound before the offset, in whichever order the clauses were written.
    #expect(try await ordered.offset(1).limit(2).fetch() == [10, 30])
    #expect(try await ordered.limit(1).offset(2).fetch() == [30])
    // The text does not change with the counts.
    #expect(ordered.limit(20).offset(40).statement().sql == ordered.limit(1).offset(0).statement().sql)
    // A later call replaces the count of an earlier one.
    #expect(try await ordered.limit(1).limit(2).offset(5).offset(0).fetch() == [5, 10])
  }

  /// `fetchOne` renders its limit as the literal `1`, replaces the query's limit, keeps the offset bound, and
  /// leaves the query value as it was.
  @Test func fetchOneTexts() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let head = #"SELECT \#(QrSQL.user) FROM "user" ORDER BY "user"."id" ASC"#
    let plain = db.from(User.self).order(\.id)
    let limited = plain.limit(5)
    let skipping = plain.offset(3)
    let paged = plain.limit(20).offset(2)

    let (first, unlimited) = try await db.recordingExecutedSQL { try await plain.fetchOne() }
    #expect(unlimited.map(normalizedSQL) == [head + " LIMIT 1"])
    #expect(unlimited.first?.hasSuffix("LIMIT 1") == true)
    #expect(unlimited.first?.contains("?") == false)
    #expect(first == fixture.rows.users[0])

    let (_, withLimit) = try await db.recordingExecutedSQL { try await limited.fetchOne() }
    #expect(withLimit == unlimited)

    let (none, withOffset) = try await db.recordingExecutedSQL { try await skipping.fetchOne() }
    #expect(withOffset.map(normalizedSQL) == [head + " LIMIT 1 OFFSET ?"])
    #expect(withOffset.first?.hasSuffix("LIMIT 1 OFFSET ?") == true)
    #expect(withOffset.first.map(SpSupport.placeholders) == 1)
    #expect(none == nil)

    let (third, withBoth) = try await db.recordingExecutedSQL { try await paged.fetchOne() }
    #expect(withBoth == withOffset)
    #expect(third == fixture.rows.users[2])

    // The query values still render their own limits.
    #expect(QrFixture.sql(plain) == head)
    #expect(QrFixture.sql(limited) == head + " LIMIT ?")
    #expect(QrFixture.sql(skipping) == head + " LIMIT -1 OFFSET ?")
    #expect(QrFixture.sql(paged) == head + " LIMIT ? OFFSET ?")

    // §6.2 rule 11, the query of the rule: the SELECT of a record fetch that loads relationships.
    let (_, loading) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).order(\.id).limit(20).offset(2).fetchOne()
    }
    #expect(loading.first == "BEGIN DEFERRED TRANSACTION" && loading.last == "COMMIT TRANSACTION")
    #expect(
      loading.dropFirst().first.map(normalizedSQL)
        == #"SELECT \#(QrSQL.uf) FROM "user_file" ORDER BY "user_file"."id" ASC LIMIT 1 OFFSET ?"#
    )
  }

  // MARK: Aliases (§3.4)

  /// `join(_:as:)` renders `"table" AS "alias"` and qualifies every column of that namespace with the alias.
  @Test func aliasRendering() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    try await check(fixture.aliasCases, on: db)

    // The alias reaches every clause that sees the namespace, the `on` closure of a later join included.
    let chain = db.from(UserFile.self)
      .join(File.self, as: "f") { $0.fileID == $1.id }
      .leftJoin(Attributes.self, as: "a") { $1.path.like("/a%") && $0.id == $2.userFileID }
      .where { $1.path != "" && $2.key == nil }
      .having { _, file, _ in file.path.count() > 0 }
      .group { [$1.path, $2.key] }
      .order { [$1.path.desc(), $2.key.asc()] }
      .select { ($1.path, $2.key) }
    #expect(
      QrFixture.sql(chain)
        == #"SELECT "f"."path", "a"."key" FROM "user_file" "#
        + #"JOIN "file" AS "f" ON ("user_file"."file_id" = "f"."id") "#
        + #"LEFT JOIN "attributes" AS "a" ON (("f"."path" LIKE ?) AND ("user_file"."id" = "a"."user_file_id")) "#
        + #"WHERE (("f"."path" <> ?) AND ("a"."key" IS NULL)) GROUP BY "f"."path", "a"."key" "#
        + #"HAVING (COUNT("f"."path") > ?) ORDER BY "f"."path" DESC, "a"."key" ASC"#
    )
    // An unaliased join has no AS and qualifies with the table name; `From` never has an alias.
    #expect(
      QrFixture.sql(db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.select { $1.path })
        == #"SELECT "file"."path" FROM "user_file" \#(QrSQL.joinFile)"#
    )
  }

  // MARK: fetchCount (§6.2 rule 10)

  /// The short rendering for whole records with and without `where`, after a join, after `selectAll()` and with
  /// `order`; the wrapped one for `select(\.a)`, `select { aggregate }`, `group`, `having`, `distinct`, `limit` and
  /// `offset`. The counts show the binders of the inner statement in order: the cases with several values count
  /// what they do only in that order.
  @Test func fetchCountRenderings() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }

    let short = fixture.shortCountCases
    #expect(short.allSatisfy { $0.countSQL?.hasPrefix("SELECT COUNT(*) FROM \"") == true })
    #expect(short.allSatisfy { $0.countSQL?.contains("ORDER BY") == false })
    try await check(short, on: db)

    let wrapped = fixture.wrappedCountCases
    // The wrapper holds the statement of `fetch()`, character for character.
    #expect(wrapped.allSatisfy { $0.countSQL == "SELECT COUNT(*) FROM (\($0.sql))" })
    try await check(wrapped, on: db)
    for testCase in fixture.catalogue where testCase.countSQL?.hasPrefix("SELECT COUNT(*) FROM (") == true {
      #expect(testCase.countSQL == "SELECT COUNT(*) FROM (\(testCase.sql))", "\(testCase.name)")
    }

    // An unbound query counts on the database it is given.
    let (count, recording) = try await db.recordingExecutedSQL { try await UserFile.all().fetchCount(on: db) }
    #expect(count == 3)
    #expect(recording.map(normalizedSQL) == [#"SELECT COUNT(*) FROM "user_file""#])
  }

  // MARK: Subqueries (§6.2 rule 14)

  /// A `Subquery` renders `(SELECT …)` with its binders at its place among those of the statement around it.
  @Test func subqueryRendering() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    try await check(fixture.subqueryCases, on: db)

    let inner = db.from(User.self).select(\.id).where { $0.name.like("a%") }
    let subquery: Subquery<User.ID> = inner.subquery
    var builder = SQLBuilder()
    subquery.append(to: &builder)
    let rendered = builder.makeStatement()
    #expect(normalizedSQL(rendered.sql) == "(\(QrFixture.sql(inner)))")
    #expect(rendered.binders.count == 1)

    // `Subquery(_:)` over a raw statement renders the same way.
    let raw = Subquery<Int>(#"SELECT max("size") FROM "user_file" WHERE "count" < \#(4)"#)
    let largest = db.from(UserFile.self).where { $0.size == raw }
    #expect(
      QrFixture.sql(largest)
        == #"SELECT \#(QrSQL.uf) FROM "user_file" WHERE "#
        + #"("user_file"."size" = (SELECT max("size") FROM "user_file" WHERE "count" < ?))"#
    )
    #expect(try await largest.fetch().map(\.id) == [fixture.rows.userFiles[2].id])

    // Binder order through the rows: 6, then the subquery's "a%", then 1 (the first user file alone).
    let around = db.from(UserFile.self).where { $0.size > 6 }.where { $0.userID.in(subquery) }
      .where { $0.count > 1 }
    #expect(around.statement().binders.count == 3)
    #expect(try await around.fetch().map(\.id) == [fixture.rows.userFiles[0].id])
    // A subquery holds the statement it was made from: a clause added to the query afterwards is not in it.
    #expect(QrFixture.sql(inner.limit(1)) != QrFixture.sql(inner))
    #expect(try await db.from(UserFile.self).where { $0.userID.notIn(subquery) }.fetchCount() == 1)
  }

  /// `in(_:)` renders `(needle IN (SELECT …))`, with one pair of parentheses around the SELECT.
  @Test func inSubqueryParentheses() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let subquery = db.from(User.self).select(\.id).where { $0.name.like("a%") }.subquery
    let texts = [
      db.from(UserFile.self).where { $0.userID.in(subquery) }.statement().sql,
      db.from(UserFile.self).where { $0.userID.notIn(subquery) }.statement().sql,
      db.from(SpNode.self).where { $0.parentID.in(SpNode.all().select(\.id).subquery) }.statement().sql,
      db.from(SpNode.self).where { $0.parentID.notIn(SpNode.all().select(\.id).subquery) }.statement().sql,
    ].map(normalizedSQL)
    for text in texts {
      #expect(text.contains("IN (SELECT "))
      // No doubled parenthesis anywhere: LoomCore's `in(subquery:)` would render `IN ((SELECT …))`.
      #expect(!text.contains("(("))
    }
    #expect(
      texts[0]
        == #"SELECT \#(QrSQL.uf) FROM "user_file" WHERE ("user_file"."user_id" IN "#
        + #"(SELECT "user"."id" FROM "user" WHERE ("user"."name" LIKE ?)))"#
    )
    #expect(texts[1].contains(#""user_file"."user_id" NOT IN (SELECT "user"."id""#))
    #expect(
      texts[2]
        == #"SELECT "sp_node"."id", "sp_node"."parent_id", "sp_node"."name" FROM "sp_node" WHERE "#
        + #"("sp_node"."parent_id" IN (SELECT "sp_node"."id" FROM "sp_node"))"#
    )
  }
}
