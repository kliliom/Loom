import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// One pass over every part of `03-query-dsl.md`: each clause, projection, join, execution method and
/// bulk write once, on the running example. The suites named in `03` §11 cover each part in depth.
@DatabaseActor
@Suite struct QuerySmokeTests {
  static let uf =
    #""user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#

  @Test func rendering() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))

    #expect(
      normalizedSQL(db.from(UserFile.self).where { $0.size > 1024 }.statement().sql)
        == #"SELECT \#(Self.uf) FROM "user_file" WHERE ("user_file"."size" > ?)"#
    )
    let projected = db.from(UserFile.self).select(\.size, \.count).where { $0.userID == user.id }
    #expect(
      normalizedSQL(projected.statement().sql)
        == #"SELECT "user_file"."size", "user_file"."count" FROM "user_file" WHERE ("user_file"."user_id" = ?)"#
    )
    let grouped = db.from(UserFile.self).select { ($0.userID, $0.size.sum()) }.group { [$0.userID] }
      .having { $0.size.sum() > 10 }
    #expect(
      normalizedSQL(grouped.statement().sql)
        == #"SELECT "user_file"."user_id", SUM("user_file"."size") FROM "user_file" "#
        + #"GROUP BY "user_file"."user_id" HAVING (SUM("user_file"."size") > ?)"#
    )
    let paged = db.from(UserFile.self).order(\.size, .desc).order(\.id).limit(20).offset(40)
    #expect(
      normalizedSQL(paged.statement().sql)
        == #"SELECT \#(Self.uf) FROM "user_file" ORDER BY "user_file"."size" DESC, "user_file"."id" ASC "#
        + "LIMIT ? OFFSET ?"
    )
    let three = db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $2.key == nil && $1.path.like("a%") }
      .select { ($0.id, $1.path, $2.value) }
    let typed: Query3<UserFile, File, Attributes?, (UserFile.ID, String, String?)> = three
    #expect(
      normalizedSQL(typed.statement().sql)
        == #"SELECT "user_file"."id", "file"."path", "attributes"."value" FROM "user_file" "#
        + #"JOIN "file" ON ("user_file"."file_id" = "file"."id") "#
        + #"LEFT JOIN "attributes" ON ("user_file"."id" = "attributes"."user_file_id") "#
        + #"WHERE (("attributes"."key" IS NULL) AND ("file"."path" LIKE ?))"#
    )
    let selfJoin = db.from(Attributes.self)
      .join(Attributes.self, as: "other") { $0.userFileID == $1.userFileID && $0.id != $1.id }
      .select { ($0.key, $1.key) }
    #expect(
      normalizedSQL(selfJoin.statement().sql)
        == #"SELECT "attributes"."key", "other"."key" FROM "attributes" JOIN "attributes" AS "other" ON "#
        + #"(("attributes"."user_file_id" = "other"."user_file_id") AND ("attributes"."id" <> "other"."id"))"#
    )
    let inSubquery = db.from(UserFile.self).where {
      $0.userID.in(db.from(User.self).select(\.id).where { $0.name.like("a%") }.subquery)
    }
    #expect(
      normalizedSQL(inSubquery.statement().sql)
        == #"SELECT \#(Self.uf) FROM "user_file" WHERE ("user_file"."user_id" IN "#
        + #"(SELECT "user"."id" FROM "user" WHERE ("user"."name" LIKE ?)))"#
    )
    let named = db.from(User.self).leftJoin(UserFile.self) { $0.id.eq($1.userID) }
      .where { $1.size.lt(10).or($1.id.isNull()) }
    #expect(
      normalizedSQL(named.statement().sql)
        == #"SELECT "user"."id", "user"."name" FROM "user" LEFT JOIN "user_file" ON "#
        + #"("user"."id" = "user_file"."user_id") WHERE (("user_file"."size" < ?) OR ("user_file"."id" IS NULL))"#
    )
    let folded = db.from(UserFile.self).where { $0.size > 1024 }.where { $0.count > 0 }.where { $0.size < 4096 }
    #expect(
      normalizedSQL(folded.statement().sql)
        == #"SELECT \#(Self.uf) FROM "user_file" WHERE ((("user_file"."size" > ?) AND "#
        + #"("user_file"."count" > ?)) AND ("user_file"."size" < ?))"#
    )
    #expect(
      folded.statement().sql
        == db.from(UserFile.self).where { $0.size > 1024 && $0.count > 0 && $0.size < 4096 }.statement().sql
    )
    let between = db.from(UserFile.self).where { $0.size.between(1, 100) && $0.size.is(5) }
    #expect(
      normalizedSQL(between.statement().sql)
        == #"SELECT \#(Self.uf) FROM "user_file" WHERE "#
        + #"(("user_file"."size" BETWEEN ? AND ?) AND ("user_file"."size" IS ?))"#
    )
  }

  @Test func execution() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    // Whole records with relationships: 1 + 2 statements in one deferred transaction.
    let (userFiles, recording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).order(\.size).fetch()
    }
    #expect(userFiles.map(\.size) == [5, 10, 30])
    #expect(userFiles[1].file == rows.files[0])
    #expect(userFiles[1].attributes == Array(rows.attributes[0...1]))
    #expect(recording.count == 5)
    #expect(recording.first == "BEGIN DEFERRED TRANSACTION" && recording.last == "COMMIT TRANSACTION")

    let bare = try await db.from(UserFile.self).excludingRelationships().order(\.size).fetch()
    #expect(bare[1].file == nil && bare[1].attributes.isEmpty)

    let sizes: [Int] = try await db.from(UserFile.self).select(\.size).order(\.size).fetch()
    #expect(sizes == [5, 10, 30])
    let pairs: [(Int, Int)] = try await db.from(UserFile.self).select(\.size, \.count).order(\.size).fetch()
    #expect(pairs.map(\.0) == [5, 10, 30] && pairs.map(\.1) == [4, 2, 1])
    let sums = try await db.from(UserFile.self).select { ($0.userID, $0.size.sum(), $0.count.max()) }
      .group { [$0.userID] }
      .order { [$0.userID.asc()] }
      .fetch()
    #expect(sums.count == 2)
    #expect(sums[0].0 == rows.users[0].id && sums[0].1 == 15 && sums[0].2 == 4)

    let first = try await db.from(UserFile.self).select(\.size).order(\.size).limit(20).offset(2).fetchOne()
    #expect(first == 30)
    #expect(try await db.from(UserFile.self).where { $0.size > 5 }.fetchCount() == 2)
    #expect(try await db.from(UserFile.self).select { $0.size.sum() }.fetchCount() == 1)
    #expect(try await db.from(UserFile.self).limit(2).fetchCount() == 2)

    let joined: [(User, UserFile?)] = try await db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .selectAll()
      .order { [$0.id.asc(), $1.size.asc()] }
      .fetch()
    #expect(joined.count == 4)
    #expect(joined[0].1?.size == 5 && joined[3].0 == rows.users[2] && joined[3].1 == nil)

    #expect(await Support.error { _ = try await UserFile.all().fetch() } as? LoomORMError == .unboundQuery)
    #expect(try await UserFile.all().fetchCount(on: db) == 3)

    let raw = try await db.fetch(
      #"SELECT \#(User.selectList, mode: .raw) FROM "user" WHERE \#(User.columns.name == "ada")"#,
      as: User.self
    )
    #expect(raw == [rows.users[0]])
    let tuples = try await db.fetch(#"SELECT "name", "id" FROM "user" ORDER BY "id""#, as: (String, Int).self)
    #expect(tuples.map(\.0) == ["ada", "grace", "edsger"])
  }

  @Test func bulkWrites() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let user = rows.users[0]

    let (updated, recording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where { $0.userID == user.id }.update {
        $0.set(\.count, to: $0.count + 1)
        $0.set(\.size, to: 0)
      }
    }
    #expect(updated == 2)
    #expect(
      recording.map(normalizedSQL)
        == [
          #"UPDATE "user_file" SET "count" = ("user_file"."count" + ?), "size" = ? "#
            + #"WHERE ("user_file"."user_id" = ?)"#
        ]
    )
    #expect(try await db.from(UserFile.self).select(\.count).order(\.id).fetch().sorted() == [1, 3, 5])

    #expect(
      await Support.error { _ = try await db.from(UserFile.self).delete() } as? LoomORMError
        == .unsupported("bulk delete without a predicate; pass allRows: true")
    )
    #expect(
      await Support.error { _ = try await db.from(UserFile.self).update(\.id, to: UserFile.ID(), allRows: true) }
        as? LoomORMError == .unsupported("bulk update assigns the primary-key column id")
    )
    #expect(try await db.from(Attributes.self).where { $0.key.like("col%") }.delete() == 2)
    #expect(try await db.from(Attributes.self).delete(allRows: true) == 1)
  }
}
