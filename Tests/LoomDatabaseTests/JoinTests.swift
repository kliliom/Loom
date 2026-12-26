import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `03-query-dsl.md` §11 `JoinTests`: joins (§3.4, §6.9) and the decoding of left-joined records (§6.3 rule 15).
@DatabaseActor
@Suite struct JoinTests {
  static let uf =
    #""user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
  static let userLeftJoinUserFile =
    #"FROM "user" LEFT JOIN "user_file" ON ("user"."id" = "user_file"."user_id")"#
  static let userFileJoinFile = #"FROM "user_file" JOIN "file" ON ("user_file"."file_id" = "file"."id")"#

  /// The running schema and the models of `JnModels.swift`.
  static func open() async throws -> Database {
    let schema = Schema(
      tables: SpSupport.tables + [JnCard.self, JnNote.self],
      views: SpSupport.views + [JnNoteView.self]
    )
    return try await Support.memory(Migrator(migrations: [], schema: schema))
  }

  nonisolated static func sql(_ query: some QueryProtocol) -> String {
    normalizedSQL(query.statement().sql)
  }

  // MARK: Inner and left joins

  @Test func innerJoinTuples() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let query: Query2<UserFile, File, (UserFile, File)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .selectAll()
      .order { [$0.size.asc(), $1.path.asc()] }
    #expect(
      Self.sql(query)
        == #"SELECT \#(Self.uf), "file"."id", "file"."path" \#(Self.userFileJoinFile) "#
        + #"ORDER BY "user_file"."size" ASC, "file"."path" ASC"#
    )
    let pairs: [(UserFile, File)] = try await query.fetch()
    #expect(pairs.map(\.0) == [rows.userFiles[1], rows.userFiles[0], rows.userFiles[2]])
    #expect(pairs.map(\.1) == [rows.files[1], rows.files[0], rows.files[0]])

    // An inner join drops the rows of `From` without a match: the third user has no file.
    let owners: [(User, UserFile)] = try await db.from(User.self)
      .join(UserFile.self) { $0.id == $1.userID }
      .selectAll()
      .order { [$0.id.asc(), $1.size.asc()] }
      .fetch()
    #expect(owners.map(\.0) == [rows.users[0], rows.users[0], rows.users[1]])
    #expect(owners.map(\.1.size) == [5, 10, 30])

    // `join` keeps `Row`: without a `select` the rows are whole `From` records, relationships loaded (§6.3 rule 19).
    let joined: Query2<UserFile, File, UserFile> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $1.path == "/a" }
      .order(\.size)
    #expect(
      Self.sql(joined)
        == #"SELECT \#(Self.uf) \#(Self.userFileJoinFile) WHERE ("file"."path" = ?) ORDER BY "user_file"."size" ASC"#
    )
    let records: [UserFile] = try await joined.fetch()
    #expect(records.map(\.id) == [rows.userFiles[0].id, rows.userFiles[2].id])
    #expect(records.map(\.file) == [rows.files[0], rows.files[0]])
    #expect(records.map(\.attributes) == [Array(rows.attributes[0...1]), [rows.attributes[2]]])
  }

  /// §5 row 5.
  @Test func leftJoinGivesNilRecords() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let query: Query2<User, UserFile?, (User, UserFile?)> = db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .selectAll()
    #expect(Self.sql(query) == #"SELECT "user"."id", "user"."name", \#(Self.uf) \#(Self.userLeftJoinUserFile)"#)

    let pairs: [(User, UserFile?)] = try await query.order { [$0.id.asc(), $1.size.asc()] }.fetch()
    #expect(pairs.map(\.0) == [rows.users[0], rows.users[0], rows.users[1], rows.users[2]])
    #expect(pairs.map(\.1) == [rows.userFiles[1], rows.userFiles[0], rows.userFiles[2], nil])
    #expect(try await query.fetchCount() == 4)
  }

  @Test func leftJoinLiftsColumnsToOptional() async throws {
    let db = try await Self.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    _ = try await db.insert(JnCard.Draft(id: rows.users[0].id, nick: "countess", bio: nil))

    // Non-optional columns of the left-joined table read as optional in later clauses.
    let lifted: Query2<User, UserFile?, (String, Int?, UserFile.ID?)> = db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .select { ($0.name, $1.size, $1.id) }
    #expect(
      Self.sql(lifted)
        == #"SELECT "user"."name", "user_file"."size", "user_file"."id" \#(Self.userLeftJoinUserFile)"#
    )
    let values = try await lifted.order { [$0.id.asc(), $1.size.asc()] }.fetch()
    #expect(values.map(\.0) == ["ada", "ada", "grace", "edsger"])
    #expect(values.map(\.1) == [5, 10, 30, nil])
    #expect(values.map(\.2) == [rows.userFiles[1].id, rows.userFiles[0].id, rows.userFiles[2].id, nil])

    // An already-optional column keeps its type: `String?`, not `String??`.
    let nicks: Query2<User, JnCard?, String?> = db.from(User.self)
      .leftJoin(JnCard.self) { $0.id == $1.id }
      .select { $1.nick }
    #expect(try await nicks.order { user, _ in [user.id.asc()] }.fetch() == ["countess", nil, nil])

    // Inside the `on` closure of the `leftJoin` call itself the new table's columns have their declared types;
    // a table left-joined earlier is lifted there too (§6.9 rule 43).
    let chained: Query3<User, UserFile?, Attributes?, (String, String?)> = db.from(User.self)
      .leftJoin(UserFile.self) { user, userFile in
        let size: ColumnExpression<Int> = userFile.size
        return user.id == userFile.userID && size > 5
      }
      .leftJoin(Attributes.self) { _, userFile, attributes in
        let earlier: ColumnExpression<UserFile.ID?> = userFile.id
        let own: ColumnExpression<UserFile.ID> = attributes.userFileID
        return earlier == own
      }
      .select { ($0.name, $2.value) }
    #expect(
      Self.sql(chained)
        == #"SELECT "user"."name", "attributes"."value" FROM "user" "#
        + #"LEFT JOIN "user_file" ON (("user"."id" = "user_file"."user_id") AND ("user_file"."size" > ?)) "#
        + #"LEFT JOIN "attributes" ON ("user_file"."id" = "attributes"."user_file_id")"#
    )
    let names = try await chained.order { [$0.id.asc(), $2.id.asc()] }.fetch()
    #expect(names.map(\.0) == ["ada", "ada", "grace", "edsger"])
    #expect(names.map(\.1) == ["red", "round", "blue", nil])
  }

  @Test func predicatesOnLiftedColumns() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    // `== nil` on a lifted column: the rows the left join found no match for.
    let unmatched = db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .where { $1.size == nil }
      .select(\.name)
    #expect(
      Self.sql(unmatched)
        == #"SELECT "user"."name" \#(Self.userLeftJoinUserFile) WHERE ("user_file"."size" IS NULL)"#
    )
    #expect(try await unmatched.fetch() == ["edsger"])

    let matched = db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .where { $1.size != nil }
      .select(\.name)
      .distinct()
    #expect(
      Self.sql(matched)
        == #"SELECT DISTINCT "user"."name" \#(Self.userLeftJoinUserFile) WHERE ("user_file"."size" IS NOT NULL)"#
    )
    #expect(try await matched.order(\.id).fetch() == ["ada", "grace"])

    // `like` on a lifted text column.
    let like: Query2<UserFile, Attributes?, (Int, String?)> = db.from(UserFile.self)
      .leftJoin(Attributes.self) { $0.id == $1.userFileID }
      .where { $1.key.like("col%") }
      .select { ($0.size, $1.value) }
    #expect(
      Self.sql(like)
        == #"SELECT "user_file"."size", "attributes"."value" FROM "user_file" "#
        + #"LEFT JOIN "attributes" ON ("user_file"."id" = "attributes"."user_file_id") "#
        + #"WHERE ("attributes"."key" LIKE ?)"#
    )
    let colors = try await like.order(\.size).fetch()
    #expect(colors.map(\.0) == [10, 30])
    #expect(colors.map(\.1) == ["red", "blue"])
  }

  // MARK: Aliases

  /// §5 row 6.
  @Test func selfJoinWithAlias() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    let query: Query2<Attributes, Attributes, (String, String)> = db.from(Attributes.self)
      .join(Attributes.self, as: "other") { $0.userFileID == $1.userFileID && $0.id != $1.id }
      .select { ($0.key, $1.key) }
    #expect(
      Self.sql(query)
        == #"SELECT "attributes"."key", "other"."key" FROM "attributes" JOIN "attributes" AS "other" ON "#
        + #"(("attributes"."user_file_id" = "other"."user_file_id") AND ("attributes"."id" <> "other"."id"))"#
    )
    let keys = try await query.order { [$0.key.asc(), $1.key.asc()] }.fetch()
    #expect(keys.map(\.0) == ["color", "shape"])
    #expect(keys.map(\.1) == ["shape", "color"])
  }

  @Test func selectAllQualifiesAnAliasedTableWithItsAlias() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let pairs: Query2<Attributes, Attributes, (Attributes, Attributes)> = db.from(Attributes.self)
      .join(Attributes.self, as: "other") { $0.userFileID == $1.userFileID && $0.id != $1.id }
      .selectAll()
    #expect(
      Self.sql(pairs)
        == #"SELECT "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value", "#
        + #""other"."id", "other"."user_file_id", "other"."key", "other"."value" "#
        + #"FROM "attributes" JOIN "attributes" AS "other" ON "#
        + #"(("attributes"."user_file_id" = "other"."user_file_id") AND ("attributes"."id" <> "other"."id"))"#
    )
    let fetched = try await pairs.order { [$0.id.asc(), $1.id.asc()] }.fetch()
    #expect(fetched.map(\.0) == [rows.attributes[0], rows.attributes[1]])
    #expect(fetched.map(\.1) == [rows.attributes[1], rows.attributes[0]])

    // A left join with an alias: the clause, the selected columns and later clauses all use the alias.
    let aliased: Query2<User, UserFile?, (User, UserFile?)> = db.from(User.self)
      .leftJoin(UserFile.self, as: "uf") { $0.id == $1.userID }
      .selectAll()
      .where { $1.size == nil }
    #expect(
      Self.sql(aliased)
        == #"SELECT "user"."id", "user"."name", "uf"."id", "uf"."user_id", "uf"."file_id", "uf"."size", "uf"."count" "#
        + #"FROM "user" LEFT JOIN "user_file" AS "uf" ON ("user"."id" = "uf"."user_id") WHERE ("uf"."size" IS NULL)"#
    )
    let alone = try await aliased.fetch()
    #expect(alone.map(\.0) == [rows.users[2]])
    #expect(alone.map(\.1) == [nil])

    // An alias is quoted like any identifier.
    let quoted = db.from(UserFile.self)
      .join(File.self, as: #"a "file""#) { $0.fileID == $1.id }
      .select { $1.path }
    #expect(
      Self.sql(quoted)
        == #"SELECT "a ""file"""."path" FROM "user_file" "#
        + #"JOIN "file" AS "a ""file""" ON ("user_file"."file_id" = "a ""file"""."id")"#
    )
    #expect(try await quoted.order(\.size).fetch() == ["/b", "/a", "/a"])
  }

  // MARK: Several joins and clause order

  /// §5 row 18.
  @Test func twoJoins() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let query: Query3<UserFile, File, Attributes?, (UserFile.ID, String, String?)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $2.key == nil && $1.path.like("/b%") }
      .select { ($0.id, $1.path, $2.value) }
    let joins =
      #"FROM "user_file" JOIN "file" ON ("user_file"."file_id" = "file"."id") "#
      + #"LEFT JOIN "attributes" ON ("user_file"."id" = "attributes"."user_file_id")"#
    #expect(
      Self.sql(query)
        == #"SELECT "user_file"."id", "file"."path", "attributes"."value" \#(joins) "#
        + #"WHERE (("attributes"."key" IS NULL) AND ("file"."path" LIKE ?))"#
    )
    let bare = try await query.fetch()
    #expect(bare.count == 1)
    #expect(bare.first?.0 == rows.userFiles[1].id)
    #expect(bare.first?.1 == "/b")
    #expect(bare.first?.2 == nil)

    let valued = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $2.key != nil && $1.path.like("/a%") }
      .order { [$0.size.asc(), $2.id.asc()] }
      .select { ($0.id, $1.path, $2.value) }
      .fetch()
    #expect(valued.map(\.0) == [rows.userFiles[0].id, rows.userFiles[0].id, rows.userFiles[2].id])
    #expect(valued.map(\.1) == ["/a", "/a", "/a"])
    #expect(valued.map(\.2) == ["red", "round", "blue"])

    // `selectAll()` over three tables.
    let all: [(UserFile, File, Attributes?)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .selectAll()
      .order { [$0.size.asc(), $2.id.asc()] }
      .fetch()
    #expect(all.map(\.0.size) == [5, 10, 10, 30])
    #expect(all.map(\.1.path) == ["/b", "/a", "/a", "/a"])
    #expect(all.map(\.2) == [nil, rows.attributes[0], rows.attributes[1], rows.attributes[2]])
  }

  /// §6.1 rule 4: a clause over the tables already present renders the same before and after a later join.
  @Test func aClauseBeforeAJoinRendersLikeTheSameClauseAfterIt() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    let before = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.count.desc()] }
      .order(\.size, .desc)
      .limit(2)
      .offset(1)
      .distinct()
      .join(File.self) { $0.fileID == $1.id }
    let after = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { userFile, _ in userFile.size > 5 }
      .order { userFile, _ in [userFile.count.desc()] }
      .order(\.size, .desc)
      .limit(2)
      .offset(1)
      .distinct()
    #expect(
      Self.sql(before)
        == #"SELECT DISTINCT \#(Self.uf) \#(Self.userFileJoinFile) WHERE ("user_file"."size" > ?) "#
        + #"ORDER BY "user_file"."count" DESC, "user_file"."size" DESC LIMIT ? OFFSET ?"#
    )
    #expect(before.statement().sql == after.statement().sql)
    #expect(try await before.fetch().map(\.size) == [30])
    #expect(try await after.fetch().map(\.size) == [30])

    let groupedBefore = db.from(UserFile.self)
      .select { ($0.userID, $0.size.sum()) }
      .group { [$0.userID] }
      .having { $0.size.sum() > 20 }
      .join(File.self) { $0.fileID == $1.id }
    let groupedAfter = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .select { userFile, _ in (userFile.userID, userFile.size.sum()) }
      .group { userFile, _ in [userFile.userID] }
      .having { userFile, _ in userFile.size.sum() > 20 }
    #expect(
      Self.sql(groupedBefore)
        == #"SELECT "user_file"."user_id", SUM("user_file"."size") \#(Self.userFileJoinFile) "#
        + #"GROUP BY "user_file"."user_id" HAVING (SUM("user_file"."size") > ?)"#
    )
    #expect(groupedBefore.statement().sql == groupedAfter.statement().sql)
    #expect(try await groupedBefore.fetch().map(\.1) == [30])
    #expect(try await groupedAfter.fetch().map(\.1) == [30])

    // A `where` before the join and one after it fold into one `WHERE`, in call order (§6.2 rule 8).
    let folded = db.from(UserFile.self)
      .where { $0.size > 5 }
      .join(File.self) { $0.fileID == $1.id }
      .where { $1.path == "/a" }
    #expect(
      Self.sql(folded)
        == #"SELECT \#(Self.uf) \#(Self.userFileJoinFile) WHERE (("user_file"."size" > ?) AND ("file"."path" = ?))"#
    )
    #expect(try await folded.order(\.size).fetch().map(\.size) == [10, 30])
  }

  /// §3.4: `join` and `leftJoin` keep `Row`; the selection made earlier stays, and later clauses see the new table.
  @Test func aJoinAfterSelectKeepsTheSelection() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    let sizes: Query2<UserFile, File, Int> = db.from(UserFile.self)
      .select(\.size)
      .join(File.self) { $0.fileID == $1.id }
    #expect(Self.sql(sizes) == #"SELECT "user_file"."size" \#(Self.userFileJoinFile)"#)
    #expect(try await sizes.order(\.size).fetch() == [5, 10, 30])

    let filtered: Query2<UserFile, File, Int> = sizes.where { $1.path == "/a" }.order {
      [$1.path.asc(), $0.size.desc()]
    }
    #expect(
      Self.sql(filtered)
        == #"SELECT "user_file"."size" \#(Self.userFileJoinFile) WHERE ("file"."path" = ?) "#
        + #"ORDER BY "file"."path" ASC, "user_file"."size" DESC"#
    )
    #expect(try await filtered.fetch() == [30, 10])
    // The row type is still the selected value, so the single-value members exist (requirement 5).
    let subquery: Subquery<Int> = filtered.subquery
    #expect(try await db.from(UserFile.self).where { $0.size.in(subquery) }.fetchCount() == 2)

    let tuples: Query2<UserFile, Attributes?, (Int, Int)> = db.from(UserFile.self)
      .select(\.size, \.count)
      .leftJoin(Attributes.self) { $0.id == $1.userFileID }
    #expect(
      Self.sql(tuples)
        == #"SELECT "user_file"."size", "user_file"."count" FROM "user_file" "#
        + #"LEFT JOIN "attributes" ON ("user_file"."id" = "attributes"."user_file_id")"#
    )
    let fetched = try await tuples.where { $1.id == nil }.fetch()
    #expect(fetched.map(\.0) == [5])
    #expect(fetched.map(\.1) == [4])

    // An expression selection, then two joins.
    let expression: Query3<UserFile, File, User, Int> = db.from(UserFile.self)
      .select { $0.size * $0.count }
      .join(File.self) { $0.fileID == $1.id }
      .join(User.self) { $0.userID == $2.id }
      .where { $1.path == "/a" && $2.name == "ada" }
    #expect(try await expression.fetch() == [20])
  }

  // MARK: Distinct qualifiers (§6.9 rule 42)

  /// Qualifiers compare without regard to ASCII case only, as SQLite compares them: `é` and `É` are two aliases.
  @Test func aliasesDifferingOnlyInNonASCIICaseAreAccepted() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    let query = db.from(UserFile.self)
      .join(File.self, as: "é") { $0.fileID == $1.id }
      .join(File.self, as: "É") { $1.id == $2.id }
      .select { ($1.path, $2.path) }
    #expect(
      Self.sql(query)
        == #"SELECT "é"."path", "É"."path" FROM "user_file" "#
        + #"JOIN "file" AS "é" ON ("user_file"."file_id" = "é"."id") JOIN "file" AS "É" ON ("é"."id" = "É"."id")"#
    )
    let paths = try await query.order(\.size).fetch()
    #expect(paths.map(\.0) == ["/b", "/a", "/a"])
    #expect(paths.map(\.1) == ["/b", "/a", "/a"])

    // The same table under distinct aliases, and an alias next to its own table's name.
    let distinct = db.from(UserFile.self)
      .join(File.self, as: "f1") { $0.fileID == $1.id }
      .leftJoin(File.self, as: "f2") { $1.id == $2.id }
      .join(File.self) { $1.id == $3.id }
    #expect(try await distinct.fetchCount() == 3)
  }

  // Exit tests exist only where a test can start a process: not on an iOS simulator.
  #if os(macOS)
  @Test func joiningATableTwiceWithoutAnAliasTraps() async {
    // The `From` table again.
    await #expect(processExitsWith: .failure) {
      _ = Attributes.all().join(Attributes.self) { $0.userFileID == $1.userFileID }
    }
    await #expect(processExitsWith: .failure) {
      _ = Attributes.all().leftJoin(Attributes.self) { $0.userFileID == $1.userFileID }
    }
    // A joined table again.
    await #expect(processExitsWith: .failure) {
      _ = UserFile.all()
        .join(File.self) { $0.fileID == $1.id }
        .join(File.self) { $0.fileID == $2.id }
    }
    await #expect(processExitsWith: .failure) {
      _ = UserFile.all()
        .leftJoin(File.self) { $0.fileID == $1.id }
        .leftJoin(File.self) { $0.fileID == $2.id }
    }
  }

  @Test func twoAliasesDifferingOnlyInASCIICaseTrap() async {
    await #expect(processExitsWith: .failure) {
      _ = UserFile.all()
        .join(File.self, as: "f") { $0.fileID == $1.id }
        .join(File.self, as: "F") { $0.fileID == $2.id }
    }
    await #expect(processExitsWith: .failure) {
      _ = UserFile.all()
        .join(File.self, as: "other") { $0.fileID == $1.id }
        .leftJoin(User.self, as: "OTHER") { $0.userID == $2.id }
    }
  }

  /// SQLite would accept this one for the columns the two tables do not share.
  @Test func anAliasEqualToTheFromTablesNameTraps() async {
    await #expect(processExitsWith: .failure) {
      _ = UserFile.all().join(File.self, as: "user_file") { $0.fileID == $1.id }
    }
    await #expect(processExitsWith: .failure) {
      _ = UserFile.all().leftJoin(File.self, as: "User_File") { $0.fileID == $1.id }
    }
    // After another join, too.
    await #expect(processExitsWith: .failure) {
      _ = UserFile.all()
        .join(File.self) { $0.fileID == $1.id }
        .join(User.self, as: "user_file") { $0.userID == $2.id }
    }
  }

  @Test func anAliasEqualToAnEarlierJoinedTablesNameTraps() async {
    await #expect(processExitsWith: .failure) {
      _ = UserFile.all()
        .join(File.self) { $0.fileID == $1.id }
        .join(User.self, as: "file") { $0.userID == $2.id }
    }
    await #expect(processExitsWith: .failure) {
      _ = UserFile.all()
        .join(File.self) { $0.fileID == $1.id }
        .leftJoin(User.self, as: "FILE") { $0.userID == $2.id }
    }
    // A table whose name is an earlier join's alias.
    await #expect(processExitsWith: .failure) {
      _ = UserFile.all()
        .join(File.self, as: "user") { $0.fileID == $1.id }
        .join(User.self) { $0.userID == $2.id }
    }
  }

  // The text of a precondition failure is printed in debug builds only.
  #if DEBUG
  /// §3.4: the failure names the qualifier and the fix.
  @Test func theQualifierPreconditionNamesTheQualifier() async throws {
    let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
      _ = Attributes.all().join(Attributes.self) { $0.userFileID == $1.userFileID }
    }
    let output = String(decoding: try #require(result).standardErrorContent, as: UTF8.self)
    #expect(
      output.contains(
        #"Query: the qualifier "attributes" is already used in this query; "#
          + "give the join an alias with join(_:as:on:)"
      )
    )

    let aliased = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
      _ = UserFile.all()
        .join(File.self, as: "f") { $0.fileID == $1.id }
        .leftJoin(File.self, as: "F") { $0.fileID == $2.id }
    }
    let aliasedOutput = String(decoding: try #require(aliased).standardErrorContent, as: UTF8.self)
    #expect(aliasedOutput.contains(#"Query: the qualifier "F" is already used in this query; "#))
  }
  #endif
  #endif

  // MARK: Left-join decoding (§6.3 rule 15)

  /// `Attributes` has an `INTEGER PRIMARY KEY`.
  @Test func leftJoinedRecordWithARowidKey() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let pairs: [(UserFile, Attributes?)] = try await db.from(UserFile.self)
      .leftJoin(Attributes.self) { $0.id == $1.userFileID }
      .selectAll()
      .order { [$0.size.asc(), $1.id.asc()] }
      .fetch()
    #expect(pairs.map(\.0) == [rows.userFiles[1], rows.userFiles[0], rows.userFiles[0], rows.userFiles[2]])
    #expect(pairs.map(\.1) == [nil, rows.attributes[0], rows.attributes[1], rows.attributes[2]])
  }

  /// `UserFile` has a `UUID` key.
  @Test func leftJoinedRecordWithAUUIDKey() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let pairs: [(User, UserFile?)] = try await db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID && $1.size > 5 }
      .selectAll()
      .order { [$0.id.asc()] + [$1.size.asc()] }
      .fetch()
    #expect(pairs.map(\.0) == rows.users)
    #expect(pairs.map(\.1) == [rows.userFiles[0], rows.userFiles[2], nil])
  }

  /// `Membership` has a key of two columns.
  @Test func leftJoinedRecordWithACompositeKey() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let groups = try await db.insert(contentsOf: [Group.Draft(name: "staff"), Group.Draft(name: "guests")])
    let memberships = try await db.insert(contentsOf: [
      Membership.Draft(userID: rows.users[0].id, groupID: groups[0].id, role: "admin"),
      Membership.Draft(userID: rows.users[0].id, groupID: groups[1].id, role: "host"),
      Membership.Draft(userID: rows.users[2].id, groupID: groups[1].id, role: ""),
    ])

    let pairs: [(User, Membership?)] = try await db.from(User.self)
      .leftJoin(Membership.self) { $0.id == $1.userID }
      .selectAll()
      .order { [$0.id.asc(), $1.groupID.asc()] }
      .fetch()
    #expect(pairs.map(\.0) == [rows.users[0], rows.users[0], rows.users[1], rows.users[2]])
    #expect(pairs.map(\.1) == [memberships[0], memberships[1], nil, memberships[2]])
  }

  /// The test is on all columns, so a matched row is decoded whatever its nullable columns hold: its key is not NULL.
  @Test func aMatchedRowWhoseNullableColumnsAreAllNullDecodes() async throws {
    let db = try await Self.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let empty = try await db.insert(JnCard.Draft(id: rows.users[0].id, nick: nil, bio: nil))
    let half = try await db.insert(JnCard.Draft(id: rows.users[2].id, nick: nil, bio: "structured"))

    let pairs: [(User, JnCard?)] = try await db.from(User.self)
      .leftJoin(JnCard.self) { $0.id == $1.id }
      .selectAll()
      .order(\.id)
      .fetch()
    #expect(pairs.map(\.0) == rows.users)
    #expect(pairs.map(\.1) == [JnCard(id: rows.users[0].id, nick: nil, bio: nil), nil, half])
    #expect(pairs.first?.1 == empty)
  }

  /// `(From, J1?, J2)`: when `J1` is `nil` the index has moved past its columns, so `J2` starts at its own.
  @Test func anUnmatchedRecordInTheMiddleLeavesTheNextOneItsColumns() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let query: Query3<UserFile, Attributes?, File, (UserFile, Attributes?, File)> = db.from(UserFile.self)
      .leftJoin(Attributes.self) { $0.id == $1.userFileID }
      .join(File.self) { $0.fileID == $2.id }
      .selectAll()
    #expect(
      Self.sql(query)
        == #"SELECT \#(Self.uf), "attributes"."id", "attributes"."user_file_id", "attributes"."key", "#
        + #""attributes"."value", "file"."id", "file"."path" FROM "user_file" "#
        + #"LEFT JOIN "attributes" ON ("user_file"."id" = "attributes"."user_file_id") "#
        + #"JOIN "file" ON ("user_file"."file_id" = "file"."id")"#
    )
    let triples: [(UserFile, Attributes?, File)] = try await query.order { [$0.size.asc(), $1.id.asc(), $2.id.asc()] }
      .fetch()
    #expect(triples.map(\.0) == [rows.userFiles[1], rows.userFiles[0], rows.userFiles[0], rows.userFiles[2]])
    #expect(triples.map(\.1) == [nil, rows.attributes[0], rows.attributes[1], rows.attributes[2]])
    #expect(triples.map(\.2) == [rows.files[1], rows.files[0], rows.files[0], rows.files[0]])

    // Two unmatched records in a row, then a matched one.
    let wide: [(User, UserFile?, Attributes?, User)] = try await db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .leftJoin(Attributes.self) { $1.id == $2.userFileID }
      .join(User.self, as: "same") { $0.id == $3.id }
      .where { $1.id == nil && $3.name == "edsger" }
      .selectAll()
      .fetch()
    #expect(wide.count == 1)
    #expect(wide.first?.0 == rows.users[2])
    #expect(wide.first?.1 == nil)
    #expect(wide.first?.2 == nil)
    #expect(wide.first?.3 == rows.users[2])
  }

  /// The stated limit of the rule, pinned so that a change of rule shows: nothing in the columns of a keyless,
  /// all-nullable table tells a matched row of NULLs from no match.
  @Test func aKeylessAllNullableTableDecodesAValueAndGivesNilForARowOfNulls() async throws {
    let db = try await Self.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let alan = try await db.insert(User.Draft(name: "alan"))
    let (ada, grace, edsger) = (rows.users[0], rows.users[1], rows.users[2])
    _ = try await db.insert(contentsOf: [
      JnNote.Draft(userID: ada.id, text: "hello"),
      // A value in one column only.
      JnNote.Draft(userID: edsger.id, text: nil),
      JnNote.Draft(userID: nil, text: "loose"),
      // The row of NULLs.
      JnNote.Draft(userID: nil, text: nil),
    ])

    // The notes without a user match the second user: two rows, one of them made of NULLs alone.
    let matches = db.from(User.self)
      .join(JnNote.self) { $1.userID == $0.id || ($1.userID == nil && $0.name == "grace") }
    #expect(try await matches.fetchCount() == 4)
    #expect(try await matches.where { user, _ in user.name == "grace" }.fetchCount() == 2)

    let pairs: [(User, JnNote?)] = try await db.from(User.self)
      .leftJoin(JnNote.self) { $1.userID == $0.id || ($1.userID == nil && $0.name == "grace") }
      .selectAll()
      .order { [$0.id.asc(), $1.text.asc()] }
      .fetch()
    #expect(pairs.map(\.0) == [ada, grace, grace, edsger, alan])
    #expect(
      pairs.map(\.1) == [
        JnNote(userID: ada.id, text: "hello"),
        // Matched, and indistinguishable from the unmatched row of the last user.
        nil,
        JnNote(userID: nil, text: "loose"),
        JnNote(userID: edsger.id, text: nil),
        nil,
      ]
    )

    // A raw statement can select a marker beside the record's columns to tell the two apart (§6.3 rule 15).
    let marked = try await db.fetch(
      #"SELECT "user"."name", "jn_note"."rowid" IS NOT NULL FROM "user" LEFT JOIN "jn_note" "#
        + #"ON "jn_note"."user_id" = "user"."id" OR ("jn_note"."user_id" IS NULL AND "user"."name" = 'grace') "#
        + #"WHERE "jn_note"."user_id" IS NULL AND "jn_note"."text" IS NULL ORDER BY "user"."id""#,
      as: (String, Bool).self
    )
    #expect(marked.map(\.0) == ["grace", "alan"])
    #expect(marked.map(\.1) == [true, false])
  }

  /// A row that carries a value is decoded or fails; it is never reported as "no match" (requirement 19).
  @Test func aKeyedViewRowWithANullKeyThrowsInsteadOfGivingNil() async throws {
    let db = try await Self.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let grace = rows.users[1]
    _ = try await db.insert(JnNote.Draft(userID: grace.id, text: "grace"))

    let query: Query2<User, JnNoteView?, (User, JnNoteView?)> = db.from(User.self)
      .leftJoin(JnNoteView.self) { $1.text == $0.name }
      .selectAll()
      .order(\.id)
    #expect(
      Self.sql(query)
        == #"SELECT "user"."id", "user"."name", "jn_v_note"."id", "jn_v_note"."text" FROM "user" "#
        + #"LEFT JOIN "jn_v_note" ON ("jn_v_note"."text" = "user"."name") ORDER BY "user"."id" ASC"#
    )
    let pairs = try await query.fetch()
    #expect(pairs.map(\.0) == rows.users)
    #expect(pairs.map(\.1) == [nil, JnNoteView(id: grace.id, text: "grace"), nil])

    // A view row of NULLs alone, matched: `nil`, the limit of the rule for a view.
    _ = try await db.insert(JnNote.Draft(userID: nil, text: nil))
    let padded = try await db.from(User.self)
      .leftJoin(JnNoteView.self) { $1.text == $0.name || ($1.text == nil && $0.name == "edsger") }
      .selectAll()
      .order(\.id)
      .fetch()
    #expect(padded.map(\.1) == [nil, JnNoteView(id: grace.id, text: "grace"), nil])

    // A matched row with a NULL key and a value in another column.
    _ = try await db.insert(JnNote.Draft(userID: nil, text: "ada"))
    let joined = await Support.error { _ = try await query.fetch() }
    #expect((joined as? LoomError)?.core == .nullValue)
    let one = await Support.error { _ = try await query.fetchOne() }
    #expect((one as? LoomError)?.core == .nullValue)
    // As for a direct fetch of the view (`02` §6.13 rule 4).
    let direct = await Support.error { _ = try await db.from(JnNoteView.self).fetch() }
    #expect((direct as? LoomError)?.core == .nullValue)
    // The count decodes no record.
    #expect(try await query.fetchCount() == 3)

    // The raw fetch of an optional record follows the same rule.
    let statement: SQLStatement =
      #"SELECT \#(JnNoteView.selectList, mode: .raw) FROM "user" LEFT JOIN "jn_v_note" "#
      + #"ON "jn_v_note"."text" = "user"."name" ORDER BY "user"."id""#
    let raw = await Support.error { _ = try await db.fetch(statement, as: JnNoteView?.self) }
    #expect((raw as? LoomError)?.core == .nullValue)
  }

  /// §3.4, §3.7: `Optional<Record>` is `RowDecodable`, so a raw left join decodes with the rule of the DSL.
  @Test func rawFetchOfAnOptionalRecordOverALeftJoin() async throws {
    let db = try await Self.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let statement: SQLStatement =
      #"SELECT \#(UserFile.selectList, mode: .raw) FROM "user" LEFT JOIN "user_file" "#
      + #"ON "user_file"."user_id" = "user"."id" ORDER BY "user"."id", "user_file"."size""#
    let userFiles: [UserFile?] = try await db.fetch(statement, as: UserFile?.self)
    #expect(userFiles == [rows.userFiles[1], rows.userFiles[0], rows.userFiles[2], nil])

    // A matched row whose nullable columns are all NULL is decoded; a row of NULLs alone is `nil`.
    _ = try await db.insert(JnCard.Draft(id: rows.users[0].id, nick: nil, bio: nil))
    let cards = try await db.fetch(
      #"SELECT \#(JnCard.selectList, mode: .raw) FROM "user" LEFT JOIN "jn_card" "#
        + #"ON "jn_card"."id" = "user"."id" ORDER BY "user"."id""#,
      as: JnCard?.self
    )
    #expect(cards == [JnCard(id: rows.users[0].id, nick: nil, bio: nil), nil, nil])

    _ = try await db.insert(contentsOf: [
      JnNote.Draft(userID: rows.users[0].id, text: nil),
      JnNote.Draft(userID: nil, text: nil),
    ])
    let notes = try await db.fetch(
      #"SELECT \#(JnNote.selectList, mode: .raw) FROM "jn_note" ORDER BY "rowid""#,
      as: JnNote?.self
    )
    #expect(notes == [JnNote(userID: rows.users[0].id, text: nil), nil])
  }
}
