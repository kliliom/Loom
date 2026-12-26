// The chains of `JoinChainTests` (`03-query-dsl.md` §11): for 0, 1, 2, 3 and 4 joins, one expression that joins, then
// applies `where`, `order { }`, `group(by:)`, `having` and `limit`, then each form of `select`, then each of `fetch`,
// `fetchOne`, `fetchCount`, `observe` and, for single values, `subquery`. Every result is assigned to a constant with a written
// type, so a wrong inferred query type or row type fails the build.
//
// `TypeCheckerBudgetTests` type-checks this file under the budget of §6.5 (200 ms an expression), on its own with the
// model files of `Models`: it imports `Foundation` and `Loom` only and uses no other declaration of the test target.
// Every closure keeps to §6.5 rule 28, at most five comparisons written with operators.
//
// The functions repeat one template on purpose: a helper that built a part of a chain would split the expression.
// `JoinChainTests` runs them on a seeded database and checks what they return; `QueryObservationTests` subscribes to
// the observation of each.

import Foundation
import Loom

/// What one chain produced.
struct JoinChainOutcome<Row: Sendable> {
  /// `statement().sql` of the query.
  var sql: String
  /// `fetch()`.
  var rows: [Row]
  /// `fetchOne()`.
  var one: Row?
  /// `fetchCount()`.
  var count: Int
  /// `observe()`: the deduplicating observation where `Row` is `Equatable`, the plain one for a tuple row
  /// (`07-observation.md` §3.3). Creating it registers nothing; `QueryObservationTests` subscribes to it.
  var observation: ValueObservation<[Row]>
  /// `subquery`, for the chains whose row is a single value.
  var subquery: (any LoomCore.Expression)?
}

@DatabaseActor
enum JoinChains {
  // MARK: No joins

  /// No joins, no `select`: whole `From` records.
  static func records0(on db: Database) async throws -> JoinChainOutcome<UserFile> {
    let query: Query<UserFile, UserFile> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
    let rows: [UserFile] = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .fetch()
    let one: UserFile? = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .fetchCount()
    let observation: ValueObservation<[UserFile]> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// No joins, `select(\.a)`.
  static func column0(on db: Database) async throws -> JoinChainOutcome<Int> {
    let query: Query<UserFile, Int> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select(\.size)
    let rows: [Int] = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetch()
    let one: Int? = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetchCount()
    let observation: ValueObservation<[Int]> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .observe()
    let subquery: Subquery<Int> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .subquery
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: subquery
    )
  }

  /// No joins, `select(\.a, \.b)`.
  static func columns0(on db: Database) async throws -> JoinChainOutcome<(Int, Int)> {
    let query: Query<UserFile, (Int, Int)> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
    let rows: [(Int, Int)] = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetch()
    let one: (Int, Int)? = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetchCount()
    let observation: ValueObservation<[(Int, Int)]> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// No joins, `select { e }`.
  static func expression0(on db: Database) async throws -> JoinChainOutcome<Int> {
    let query: Query<UserFile, Int> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select { $0.size + $0.count }
    let rows: [Int] = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select { $0.size + $0.count }
      .fetch()
    let one: Int? = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select { $0.size + $0.count }
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select { $0.size + $0.count }
      .fetchCount()
    let observation: ValueObservation<[Int]> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select { $0.size + $0.count }
      .observe()
    let subquery: Subquery<Int> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select { $0.size + $0.count }
      .subquery
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: subquery
    )
  }

  /// No joins, `select { (e0, e1, …) }`.
  static func tuple0(on db: Database) async throws -> JoinChainOutcome<(UserFile.ID, Int?)> {
    let query: Query<UserFile, (UserFile.ID, Int?)> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $0.size.max()) }
    let rows: [(UserFile.ID, Int?)] = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $0.size.max()) }
      .fetch()
    let one: (UserFile.ID, Int?)? = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $0.size.max()) }
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $0.size.max()) }
      .fetchCount()
    let observation: ValueObservation<[(UserFile.ID, Int?)]> = db.from(UserFile.self)
      .where { $0.size > 5 }
      .order { [$0.size.desc()] }
      .group { [$0.id] }
      .having { $0.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $0.size.max()) }
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  // MARK: One join

  /// One join, no `select`: whole `From` records.
  static func records1(on db: Database) async throws -> JoinChainOutcome<UserFile> {
    let query: Query2<UserFile, File, UserFile> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
    let rows: [UserFile] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetch()
    let one: UserFile? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetchCount()
    let observation: ValueObservation<[UserFile]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// One join, `select(\.a)`.
  static func column1(on db: Database) async throws -> JoinChainOutcome<Int> {
    let query: Query2<UserFile, File, Int> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
    let rows: [Int] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetch()
    let one: Int? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetchCount()
    let observation: ValueObservation<[Int]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .observe()
    let subquery: Subquery<Int> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .subquery
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: subquery
    )
  }

  /// One join, `select(\.a, \.b)`.
  static func columns1(on db: Database) async throws -> JoinChainOutcome<(Int, Int)> {
    let query: Query2<UserFile, File, (Int, Int)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
    let rows: [(Int, Int)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetch()
    let one: (Int, Int)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetchCount()
    let observation: ValueObservation<[(Int, Int)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// One join, `select { e }`.
  static func expression1(on db: Database) async throws -> JoinChainOutcome<String> {
    let query: Query2<UserFile, File, String> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $1.path }
    let rows: [String] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $1.path }
      .fetch()
    let one: String? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $1.path }
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $1.path }
      .fetchCount()
    let observation: ValueObservation<[String]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $1.path }
      .observe()
    let subquery: Subquery<String> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $1.path }
      .subquery
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: subquery
    )
  }

  /// One join, `select { (e0, e1, …) }`.
  static func tuple1(on db: Database) async throws -> JoinChainOutcome<(UserFile.ID, String)> {
    let query: Query2<UserFile, File, (UserFile.ID, String)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path) }
    let rows: [(UserFile.ID, String)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path) }
      .fetch()
    let one: (UserFile.ID, String)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path) }
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path) }
      .fetchCount()
    let observation: ValueObservation<[(UserFile.ID, String)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path) }
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// One join, `selectAll()`.
  static func all1(on db: Database) async throws -> JoinChainOutcome<(UserFile, File)> {
    let query: Query2<UserFile, File, (UserFile, File)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
    let rows: [(UserFile, File)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetch()
    let one: (UserFile, File)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetchCount()
    let observation: ValueObservation<[(UserFile, File)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $0.size > 5 && $1.path.like("/%") }
      .order { [$0.size.desc(), $1.path.asc()] }
      .group { [$0.id, $1.id] }
      .having { userFile, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  // MARK: Two joins

  /// Two joins, no `select`: whole `From` records.
  static func records2(on db: Database) async throws -> JoinChainOutcome<UserFile> {
    let query: Query3<UserFile, File, Attributes?, UserFile> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
    let rows: [UserFile] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetch()
    let one: UserFile? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetchCount()
    let observation: ValueObservation<[UserFile]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// Two joins, `select(\.a)`.
  static func column2(on db: Database) async throws -> JoinChainOutcome<Int> {
    let query: Query3<UserFile, File, Attributes?, Int> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
    let rows: [Int] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetch()
    let one: Int? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetchCount()
    let observation: ValueObservation<[Int]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .observe()
    let subquery: Subquery<Int> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .subquery
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: subquery
    )
  }

  /// Two joins, `select(\.a, \.b)`.
  static func columns2(on db: Database) async throws -> JoinChainOutcome<(Int, Int)> {
    let query: Query3<UserFile, File, Attributes?, (Int, Int)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
    let rows: [(Int, Int)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetch()
    let one: (Int, Int)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetchCount()
    let observation: ValueObservation<[(Int, Int)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// Two joins, `select { e }`.
  static func expression2(on db: Database) async throws -> JoinChainOutcome<String?> {
    let query: Query3<UserFile, File, Attributes?, String?> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $2.value }
    let rows: [String?] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $2.value }
      .fetch()
    let one: (String?)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $2.value }
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $2.value }
      .fetchCount()
    let observation: ValueObservation<[String?]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $2.value }
      .observe()
    let subquery: Subquery<String?> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $2.value }
      .subquery
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: subquery
    )
  }

  /// Two joins, `select { (e0, e1, …) }`.
  static func tuple2(on db: Database) async throws -> JoinChainOutcome<(UserFile.ID, String, String?)> {
    let query: Query3<UserFile, File, Attributes?, (UserFile.ID, String, String?)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value) }
    let rows: [(UserFile.ID, String, String?)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value) }
      .fetch()
    let one: (UserFile.ID, String, String?)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value) }
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value) }
      .fetchCount()
    let observation: ValueObservation<[(UserFile.ID, String, String?)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value) }
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// Two joins, `selectAll()`.
  static func all2(on db: Database) async throws -> JoinChainOutcome<(UserFile, File, Attributes?)> {
    let query: Query3<UserFile, File, Attributes?, (UserFile, File, Attributes?)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
    let rows: [(UserFile, File, Attributes?)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetch()
    let one: (UserFile, File, Attributes?)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetchCount()
    let observation: ValueObservation<[(UserFile, File, Attributes?)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .where { $0.size > 5 && $2.key != "none" }
      .order { [$0.size.desc(), $2.id.asc()] }
      .group { [$0.id, $2.id] }
      .having { userFile, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  // MARK: Three joins

  /// Three joins, no `select`: whole `From` records.
  static func records3(on db: Database) async throws -> JoinChainOutcome<UserFile> {
    let query: Query4<UserFile, File, Attributes?, User, UserFile> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
    let rows: [UserFile] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetch()
    let one: UserFile? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetchCount()
    let observation: ValueObservation<[UserFile]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// Three joins, `select(\.a)`.
  static func column3(on db: Database) async throws -> JoinChainOutcome<Int> {
    let query: Query4<UserFile, File, Attributes?, User, Int> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
    let rows: [Int] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetch()
    let one: Int? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetchCount()
    let observation: ValueObservation<[Int]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .observe()
    let subquery: Subquery<Int> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .subquery
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: subquery
    )
  }

  /// Three joins, `select(\.a, \.b)`.
  static func columns3(on db: Database) async throws -> JoinChainOutcome<(Int, Int)> {
    let query: Query4<UserFile, File, Attributes?, User, (Int, Int)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
    let rows: [(Int, Int)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetch()
    let one: (Int, Int)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetchCount()
    let observation: ValueObservation<[(Int, Int)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// Three joins, `select { e }`.
  static func expression3(on db: Database) async throws -> JoinChainOutcome<String> {
    let query: Query4<UserFile, File, Attributes?, User, String> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $3.name }
    let rows: [String] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $3.name }
      .fetch()
    let one: String? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $3.name }
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $3.name }
      .fetchCount()
    let observation: ValueObservation<[String]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $3.name }
      .observe()
    let subquery: Subquery<String> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $3.name }
      .subquery
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: subquery
    )
  }

  /// Three joins, `select { (e0, e1, …) }`.
  static func tuple3(on db: Database) async throws -> JoinChainOutcome<(UserFile.ID, String, String?, String)> {
    let query: Query4<UserFile, File, Attributes?, User, (UserFile.ID, String, String?, String)> = db.from(
      UserFile.self
    )
    .join(File.self) { $0.fileID == $1.id }
    .leftJoin(Attributes.self) { $0.id == $2.userFileID }
    .join(User.self) { $0.userID == $3.id }
    .where { $0.size > 5 && $3.name != "none" }
    .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
    .group { [$0.id, $2.id, $3.id] }
    .having { userFile, _, _, _ in userFile.count.sum() > 0 }
    .limit(10)
    .select { ($0.id, $1.path, $2.value, $3.name) }
    let rows: [(UserFile.ID, String, String?, String)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value, $3.name) }
      .fetch()
    let one: (UserFile.ID, String, String?, String)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value, $3.name) }
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value, $3.name) }
      .fetchCount()
    let observation: ValueObservation<[(UserFile.ID, String, String?, String)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value, $3.name) }
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// Three joins, `selectAll()`.
  static func all3(on db: Database) async throws -> JoinChainOutcome<(UserFile, File, Attributes?, User)> {
    let query: Query4<UserFile, File, Attributes?, User, (UserFile, File, Attributes?, User)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
    let rows: [(UserFile, File, Attributes?, User)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetch()
    let one: (UserFile, File, Attributes?, User)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetchCount()
    let observation: ValueObservation<[(UserFile, File, Attributes?, User)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .where { $0.size > 5 && $3.name != "none" }
      .order { [$0.size.desc(), $2.id.asc(), $3.name.asc()] }
      .group { [$0.id, $2.id, $3.id] }
      .having { userFile, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  // MARK: Four joins

  /// Four joins, no `select`: whole `From` records.
  static func records4(on db: Database) async throws -> JoinChainOutcome<UserFile> {
    let query: Query5<UserFile, File, Attributes?, User, UserProfile?, UserFile> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
    let rows: [UserFile] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetch()
    let one: UserFile? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .fetchCount()
    let observation: ValueObservation<[UserFile]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// Four joins, `select(\.a)`.
  static func column4(on db: Database) async throws -> JoinChainOutcome<Int> {
    let query: Query5<UserFile, File, Attributes?, User, UserProfile?, Int> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
    let rows: [Int] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetch()
    let one: Int? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .fetchCount()
    let observation: ValueObservation<[Int]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .observe()
    let subquery: Subquery<Int> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size)
      .subquery
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: subquery
    )
  }

  /// Four joins, `select(\.a, \.b)`.
  static func columns4(on db: Database) async throws -> JoinChainOutcome<(Int, Int)> {
    let query: Query5<UserFile, File, Attributes?, User, UserProfile?, (Int, Int)> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
    let rows: [(Int, Int)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetch()
    let one: (Int, Int)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .fetchCount()
    let observation: ValueObservation<[(Int, Int)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select(\.size, \.count)
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// Four joins, `select { e }`.
  static func expression4(on db: Database) async throws -> JoinChainOutcome<String?> {
    let query: Query5<UserFile, File, Attributes?, User, UserProfile?, String?> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $4.bio }
    let rows: [String?] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $4.bio }
      .fetch()
    let one: (String?)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $4.bio }
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $4.bio }
      .fetchCount()
    let observation: ValueObservation<[String?]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $4.bio }
      .observe()
    let subquery: Subquery<String?> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { $4.bio }
      .subquery
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: subquery
    )
  }

  /// Four joins, `select { (e0, e1, …) }`.
  static func tuple4(on db: Database) async throws -> JoinChainOutcome<(UserFile.ID, String, String?, String, String?)>
  {
    let query:
      Query5<UserFile, File, Attributes?, User, UserProfile?, (UserFile.ID, String, String?, String, String?)> =
        db.from(UserFile.self)
        .join(File.self) { $0.fileID == $1.id }
        .leftJoin(Attributes.self) { $0.id == $2.userFileID }
        .join(User.self) { $0.userID == $3.id }
        .leftJoin(UserProfile.self) { $3.id == $4.id }
        .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
        .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
        .group { [$0.id, $2.id, $4.id] }
        .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
        .limit(10)
        .select { ($0.id, $1.path, $2.value, $3.name, $4.bio) }
    let rows: [(UserFile.ID, String, String?, String, String?)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value, $3.name, $4.bio) }
      .fetch()
    let one: (UserFile.ID, String, String?, String, String?)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value, $3.name, $4.bio) }
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value, $3.name, $4.bio) }
      .fetchCount()
    let observation: ValueObservation<[(UserFile.ID, String, String?, String, String?)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .select { ($0.id, $1.path, $2.value, $3.name, $4.bio) }
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  /// Four joins, `selectAll()`.
  static func all4(on db: Database) async throws -> JoinChainOutcome<(UserFile, File, Attributes?, User, UserProfile?)>
  {
    let query:
      Query5<UserFile, File, Attributes?, User, UserProfile?, (UserFile, File, Attributes?, User, UserProfile?)> =
        db.from(UserFile.self)
        .join(File.self) { $0.fileID == $1.id }
        .leftJoin(Attributes.self) { $0.id == $2.userFileID }
        .join(User.self) { $0.userID == $3.id }
        .leftJoin(UserProfile.self) { $3.id == $4.id }
        .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
        .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
        .group { [$0.id, $2.id, $4.id] }
        .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
        .limit(10)
        .selectAll()
    let rows: [(UserFile, File, Attributes?, User, UserProfile?)] = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetch()
    let one: (UserFile, File, Attributes?, User, UserProfile?)? = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetchOne()
    let count: Int = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .fetchCount()
    let observation: ValueObservation<[(UserFile, File, Attributes?, User, UserProfile?)]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .join(User.self) { $0.userID == $3.id }
      .leftJoin(UserProfile.self) { $3.id == $4.id }
      .where { $0.size > 5 && ($4.id == nil || $4.bio != "none") }
      .order { [$0.size.desc(), $2.id.asc(), $4.bio.asc()] }
      .group { [$0.id, $2.id, $4.id] }
      .having { userFile, _, _, _, _ in userFile.count.sum() > 0 }
      .limit(10)
      .selectAll()
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }

  // MARK: A left join from the other side

  /// `(User, UserFile?)?`: the row of `fetchOne()` after a left join and `selectAll()`.
  static func usersWithFiles(on db: Database) async throws -> JoinChainOutcome<(User, UserFile?)> {
    let query: Query2<User, UserFile?, (User, UserFile?)> = db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .where { $0.name != "grace" && ($1.size == nil || $1.size > 0) }
      .order { [$0.id.asc(), $1.size.asc()] }
      .limit(10)
      .selectAll()
    let rows: [(User, UserFile?)] = try await db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .where { $0.name != "grace" && ($1.size == nil || $1.size > 0) }
      .order { [$0.id.asc(), $1.size.asc()] }
      .limit(10)
      .selectAll()
      .fetch()
    let one: (User, UserFile?)? = try await db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .where { $0.name != "grace" && ($1.size == nil || $1.size > 0) }
      .order { [$0.id.asc(), $1.size.asc()] }
      .limit(10)
      .selectAll()
      .fetchOne()
    let count: Int = try await db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .where { $0.name != "grace" && ($1.size == nil || $1.size > 0) }
      .order { [$0.id.asc(), $1.size.asc()] }
      .limit(10)
      .selectAll()
      .fetchCount()
    let observation: ValueObservation<[(User, UserFile?)]> = db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .where { $0.name != "grace" && ($1.size == nil || $1.size > 0) }
      .order { [$0.id.asc(), $1.size.asc()] }
      .limit(10)
      .selectAll()
      .observe()
    return JoinChainOutcome(
      sql: query.statement().sql,
      rows: rows,
      one: one,
      count: count,
      observation: observation,
      subquery: nil
    )
  }
}
