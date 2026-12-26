import Foundation
import Loom
import LoomCore
import LoomTesting
import Testing

/// `NullSemanticsTests` of `03-query-dsl.md` §11 (§3.6, requirements 3 and 7): rendering and rows of `== nil`,
/// `!= nil`, `nil ==`, `.isNull()`, `.is(nil)`, `.is(value)`, `.is(optionalValue)` and `== optionalValue`, each at
/// the top level of a predicate, inside `&&` and under `!`.
///
/// The rows are those of `PqSupport.insertItems`: `nick` is `x, NULL, z, NULL, x` and `score` is
/// `5, NULL, 20, 10, 10` for the ids 1 to 5; `size` is `5, 10, 15, 20, 10`, so `size > 5` leaves out id 1.
@DatabaseActor
@Suite struct NullSemanticsTests {
  private static let nick = #""pq_item"."nick""#
  private static let score = #""pq_item"."score""#

  private func open() async throws -> Database {
    let db = try await PqSupport.open()
    _ = try await PqSupport.insertItems(on: db)
    return db
  }

  private func text(_ query: Query<PqItem, PqItem>) -> String {
    normalizedSQL(query.statement().sql)
  }

  private func ids(_ query: Query<PqItem, PqItem>) async throws -> [PqItem.ID] {
    try await query.select(\.id).order(\.id).fetch()
  }

  private func actors(_ query: Query<AuditEntry, AuditEntry>) async throws -> [String] {
    try await query.select(\.actor).order(\.id).fetch()
  }

  /// The statement of `db.from(PqItem.self)` with one predicate.
  private func select(where predicate: String) -> String {
    "SELECT \(PqSupport.item) FROM \"pq_item\" WHERE \(predicate)"
  }

  /// One predicate three ways: alone, as either operand of `&&`, and under `!`.
  ///
  /// - Parameters:
  ///   - predicate: its normalised text.
  ///   - matched: the ids it matches.
  ///   - negated: the ids `NOT predicate` matches, which is not the complement when the predicate is NULL for a row.
  private func check<E: LoomCore.Expression>(
    on db: Database,
    renders predicate: String,
    matches matched: [PqItem.ID],
    negated: [PqItem.ID],
    sourceLocation: SourceLocation = #_sourceLocation,
    _ build: (PqItem.Columns) -> E
  ) async throws where E.ExpressionValue == Bool {
    let plain = db.from(PqItem.self).where(build)
    #expect(text(plain) == select(where: predicate), sourceLocation: sourceLocation)
    #expect(try await ids(plain) == matched, sourceLocation: sourceLocation)
    #expect(try await plain.fetchCount() == matched.count, sourceLocation: sourceLocation)

    let larger = #"("pq_item"."size" > ?)"#
    let right = db.from(PqItem.self).where { $0.size > 5 && build($0) }
    #expect(text(right) == select(where: "(\(larger) AND \(predicate))"), sourceLocation: sourceLocation)
    #expect(try await ids(right) == matched.filter { $0 != 1 }, sourceLocation: sourceLocation)
    let left = db.from(PqItem.self).where { build($0) && $0.size > 5 }
    #expect(text(left) == select(where: "(\(predicate) AND \(larger))"), sourceLocation: sourceLocation)
    #expect(try await ids(left) == matched.filter { $0 != 1 }, sourceLocation: sourceLocation)

    let not = db.from(PqItem.self).where { !build($0) }
    #expect(text(not) == select(where: "(NOT \(predicate))"), sourceLocation: sourceLocation)
    #expect(try await ids(not) == negated, sourceLocation: sourceLocation)

    // Requirement 3: never `= NULL` or `<> NULL`.
    for query in [plain, right, left, not] {
      let sql = text(query)
      #expect(!sql.contains("= NULL") && !sql.contains("<> NULL"), sourceLocation: sourceLocation)
    }
  }

  // MARK: The `nil` literal

  /// `col == nil`, `nil == col` and `.isNull()` render `IS NULL`; `col != nil`, `nil != col` and `.isNotNull()`
  /// render `IS NOT NULL`.
  @Test func nilLiteralRendersIsNull() async throws {
    let db = try await open()
    defer { db.close() }
    let isNull = "(\(Self.nick) IS NULL)"
    let isNotNull = "(\(Self.nick) IS NOT NULL)"

    try await check(on: db, renders: isNull, matches: [2, 4], negated: [1, 3, 5]) { $0.nick == nil }
    try await check(on: db, renders: isNull, matches: [2, 4], negated: [1, 3, 5]) { nil == $0.nick }
    try await check(on: db, renders: isNull, matches: [2, 4], negated: [1, 3, 5]) { $0.nick.isNull() }
    try await check(on: db, renders: isNotNull, matches: [1, 3, 5], negated: [2, 4]) { $0.nick != nil }
    try await check(on: db, renders: isNotNull, matches: [1, 3, 5], negated: [2, 4]) { nil != $0.nick }
    try await check(on: db, renders: isNotNull, matches: [1, 3, 5], negated: [2, 4]) { $0.nick.isNotNull() }

    // An optional integer column.
    try await check(on: db, renders: "(\(Self.score) IS NULL)", matches: [2], negated: [1, 3, 4, 5]) {
      $0.score == nil
    }
    try await check(on: db, renders: "(\(Self.score) IS NOT NULL)", matches: [1, 3, 4, 5], negated: [2]) {
      $0.score != nil
    }

    // A column that is not optional: the same rendering, and no row.
    let name = #""pq_item"."name""#
    try await check(on: db, renders: "(\(name) IS NULL)", matches: [], negated: [1, 2, 3, 4, 5]) { $0.name == nil }
    try await check(on: db, renders: "(\(name) IS NULL)", matches: [], negated: [1, 2, 3, 4, 5]) { nil == $0.name }
    try await check(on: db, renders: "(\(name) IS NOT NULL)", matches: [1, 2, 3, 4, 5], negated: []) {
      $0.name != nil
    }
    try await check(on: db, renders: "(\(name) IS NULL)", matches: [], negated: [1, 2, 3, 4, 5]) { $0.name.isNull() }
  }

  // MARK: `is` and `isNot`

  /// `.is(nil)`, `.is(value)` and `.is(optionalValue)` render `(col IS ?)` whatever the value is; `nil` matches
  /// the NULL rows. `IS` is never NULL, so `NOT` gives the complement.
  @Test func isBindsItsValueAndNilMatchesTheNullRows() async throws {
    let db = try await open()
    defer { db.close() }
    let isValue = "(\(Self.nick) IS ?)"

    try await check(on: db, renders: isValue, matches: [2, 4], negated: [1, 3, 5]) { $0.nick.is(nil) }
    try await check(on: db, renders: isValue, matches: [1, 5], negated: [2, 3, 4]) { $0.nick.is("x") }

    let absent: String? = nil
    let present: String? = "z"
    try await check(on: db, renders: isValue, matches: [2, 4], negated: [1, 3, 5]) { $0.nick.is(absent) }
    try await check(on: db, renders: isValue, matches: [3], negated: [1, 2, 4, 5]) { $0.nick.is(present) }

    // An optional integer column, and a column that is not optional (its argument is not optional either).
    let noScore: Int? = nil
    let ten: Int? = 10
    let isScore = "(\(Self.score) IS ?)"
    try await check(on: db, renders: isScore, matches: [2], negated: [1, 3, 4, 5]) { $0.score.is(nil) }
    try await check(on: db, renders: isScore, matches: [2], negated: [1, 3, 4, 5]) { $0.score.is(noScore) }
    try await check(on: db, renders: isScore, matches: [4, 5], negated: [1, 2, 3]) { $0.score.is(ten) }
    try await check(on: db, renders: isScore, matches: [3], negated: [1, 2, 4, 5]) { $0.score.is(20) }
    try await check(on: db, renders: #"("pq_item"."size" IS ?)"#, matches: [2, 5], negated: [1, 3, 4]) {
      $0.size.is(10)
    }

    // `isNot`: `NULL IS NOT 'x'` is true, so the NULL rows match.
    let isNotValue = "(\(Self.nick) IS NOT ?)"
    try await check(on: db, renders: isNotValue, matches: [1, 3, 5], negated: [2, 4]) { $0.nick.isNot(nil) }
    try await check(on: db, renders: isNotValue, matches: [1, 3, 5], negated: [2, 4]) { $0.nick.isNot(absent) }
    try await check(on: db, renders: isNotValue, matches: [2, 3, 4], negated: [1, 5]) { $0.nick.isNot("x") }

    // `IS` between two expressions of one value type: `NULL IS NULL` is true for id 2.
    let both = db.from(PqItem.self).where { $0.score.is($0.score) }
    #expect(text(both) == select(where: "(\(Self.score) IS \(Self.score))"))
    #expect(try await ids(both) == [1, 2, 3, 4, 5])
    #expect(try await ids(db.from(PqItem.self).where { $0.score == $0.score }) == [1, 3, 4, 5])
  }

  // MARK: `==` with a value that is `nil` at run time

  /// `== optionalValue` renders `(col = ?)` whatever the value is. With `nil` it binds NULL and matches nothing,
  /// and neither does its negation: `NOT NULL` is NULL.
  @Test func equalityWithARuntimeNilMatchesNothing() async throws {
    let db = try await open()
    defer { db.close() }
    let equals = "(\(Self.nick) = ?)"
    let differs = "(\(Self.nick) <> ?)"
    let absent: String? = nil
    let present: String? = "x"

    try await check(on: db, renders: equals, matches: [], negated: []) { $0.nick == absent }
    try await check(on: db, renders: equals, matches: [1, 5], negated: [3]) { $0.nick == present }
    try await check(on: db, renders: differs, matches: [], negated: []) { $0.nick != absent }
    try await check(on: db, renders: differs, matches: [3], negated: [1, 5]) { $0.nick != present }

    let noScore: Int? = nil
    let ten: Int? = 10
    try await check(on: db, renders: "(\(Self.score) = ?)", matches: [], negated: []) { $0.score == noScore }
    try await check(on: db, renders: "(\(Self.score) = ?)", matches: [4, 5], negated: [1, 3]) { $0.score == ten }
    // A column that is not optional compared with an optional value.
    let noSize: Int? = nil
    try await check(on: db, renders: #"("pq_item"."size" = ?)"#, matches: [], negated: []) { $0.size == noSize }
    try await check(on: db, renders: #"("pq_item"."size" = ?)"#, matches: [2, 5], negated: [1, 3, 4]) {
      $0.size == ten
    }

    // The text does not depend on the value (requirement 7), and where `nil` should match NULL rows `is` says so.
    let query = { (nick: String?) in db.from(PqItem.self).where { $0.nick == nick } }
    #expect(query(nil).statement().sql == query("x").statement().sql)
    #expect(try await ids(query(absent)).isEmpty)
    #expect(try await ids(db.from(PqItem.self).where { $0.nick.is(absent) }) == [2, 4])
  }

  // MARK: Written out

  /// The forms above as a caller writes them, with `&&` and `!` in the closure itself: the `nil` literal must
  /// still pick LoomCore's `SQLNull` overloads there, and no form may fold to a Swift `Bool`.
  @Test func literalFormsInsideAndAndUnderNot() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)
    let larger = #"("pq_item"."size" > ?)"#
    let isNull = "(\(Self.nick) IS NULL)"
    let isNotNull = "(\(Self.nick) IS NOT NULL)"
    let isValue = "(\(Self.nick) IS ?)"
    let equals = "(\(Self.nick) = ?)"
    let absent: String? = nil
    let present: String? = "x"

    // Inside `&&`.
    let nullAndLarger = items.where { $0.size > 5 && $0.nick == nil }
    #expect(text(nullAndLarger) == select(where: "(\(larger) AND \(isNull))"))
    #expect(try await ids(nullAndLarger) == [2, 4])
    let notNullAndLarger = items.where { $0.nick != nil && $0.size > 5 }
    #expect(text(notNullAndLarger) == select(where: "(\(isNotNull) AND \(larger))"))
    #expect(try await ids(notNullAndLarger) == [3, 5])
    let reversedAndLarger = items.where { nil == $0.nick && $0.size > 5 }
    #expect(text(reversedAndLarger) == select(where: "(\(isNull) AND \(larger))"))
    #expect(try await ids(reversedAndLarger) == [2, 4])
    let methodAndLarger = items.where { $0.size > 5 && $0.nick.isNull() }
    #expect(text(methodAndLarger) == select(where: "(\(larger) AND \(isNull))"))
    #expect(try await ids(methodAndLarger) == [2, 4])
    let isNilAndLarger = items.where { $0.size > 5 && $0.nick.is(nil) }
    #expect(text(isNilAndLarger) == select(where: "(\(larger) AND \(isValue))"))
    #expect(try await ids(isNilAndLarger) == [2, 4])
    let isValueAndLarger = items.where { $0.nick.is("x") && $0.size > 5 }
    #expect(text(isValueAndLarger) == select(where: "(\(isValue) AND \(larger))"))
    #expect(try await ids(isValueAndLarger) == [5])
    let isAbsentAndLarger = items.where { $0.size > 5 && $0.nick.is(absent) }
    #expect(text(isAbsentAndLarger) == select(where: "(\(larger) AND \(isValue))"))
    #expect(try await ids(isAbsentAndLarger) == [2, 4])
    let isPresentAndLarger = items.where { $0.size > 5 && $0.nick.is(present) }
    #expect(text(isPresentAndLarger) == text(isAbsentAndLarger))
    #expect(try await ids(isPresentAndLarger) == [5])
    let equalsAbsentAndLarger = items.where { $0.size > 5 && $0.nick == absent }
    #expect(text(equalsAbsentAndLarger) == select(where: "(\(larger) AND \(equals))"))
    #expect(try await ids(equalsAbsentAndLarger).isEmpty)
    let twoNulls = items.where { $0.nick == nil && $0.score != nil }
    #expect(text(twoNulls) == select(where: "(\(isNull) AND (\(Self.score) IS NOT NULL))"))
    #expect(try await ids(twoNulls) == [4])

    // Under `!`.
    let notNull = items.where { !($0.nick == nil) }
    #expect(text(notNull) == select(where: "(NOT \(isNull))"))
    #expect(try await ids(notNull) == [1, 3, 5])
    let notNotNull = items.where { !($0.nick != nil) }
    #expect(text(notNotNull) == select(where: "(NOT \(isNotNull))"))
    #expect(try await ids(notNotNull) == [2, 4])
    let notReversed = items.where { !(nil == $0.nick) }
    #expect(text(notReversed) == select(where: "(NOT \(isNull))"))
    #expect(try await ids(notReversed) == [1, 3, 5])
    let notMethod = items.where { !$0.nick.isNull() }
    #expect(text(notMethod) == select(where: "(NOT \(isNull))"))
    #expect(try await ids(notMethod) == [1, 3, 5])
    let notIsNil = items.where { !$0.nick.is(nil) }
    #expect(text(notIsNil) == select(where: "(NOT \(isValue))"))
    #expect(try await ids(notIsNil) == [1, 3, 5])
    let notIsValue = items.where { !$0.nick.is("x") }
    #expect(text(notIsValue) == select(where: "(NOT \(isValue))"))
    #expect(try await ids(notIsValue) == [2, 3, 4])
    let notIsAbsent = items.where { !$0.nick.is(absent) }
    #expect(text(notIsAbsent) == select(where: "(NOT \(isValue))"))
    #expect(try await ids(notIsAbsent) == [1, 3, 5])
    let notIsPresent = items.where { !$0.nick.is(present) }
    #expect(try await ids(notIsPresent) == [2, 3, 4])
    let notEqualsAbsent = items.where { !($0.nick == absent) }
    #expect(text(notEqualsAbsent) == select(where: "(NOT \(equals))"))
    #expect(try await ids(notEqualsAbsent).isEmpty)

    // Both at once.
    let mixed = items.where { !($0.nick == nil) && !($0.score.is(10)) }
    #expect(text(mixed) == select(where: "((NOT \(isNull)) AND (NOT (\(Self.score) IS ?)))"))
    #expect(try await ids(mixed) == [1, 3])
  }

  // MARK: A representation column (`03` §5 rows 14 and 15)

  /// The two rows of `03` §5 that are about NULL, on `AuditEntry.createdAt` (`TextDate?`), with their rows.
  @Test func nullSemanticsOnARepresentationColumn() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let early = Date(timeIntervalSince1970: 86_400)
    let late = Date(timeIntervalSince1970: 3 * 86_400)
    let entries = try await db.insert(contentsOf: [
      AuditEntry.Draft(createdAt: early, payload: [:], actor: "early"),
      AuditEntry.Draft(createdAt: late, payload: [:], actor: "late"),
      AuditEntry.Draft(createdAt: late, payload: [:], actor: "never"),
    ])
    try await db.exec(raw: #"UPDATE "audit_log" SET "created_at" = NULL WHERE "actor" = 'never'"#)
    let column = #""audit_log"."created_at""#
    #expect(entries.count == 3)

    // Row 14.
    let cutoff = Date(timeIntervalSince1970: 2 * 86_400)
    let nullOrLater = db.from(AuditEntry.self).where { $0.createdAt == nil || $0.createdAt > TextDate(cutoff) }
    #expect(
      normalizedSQL(nullOrLater.statement().sql)
        == #"SELECT \#(AuditEntry.selectList) FROM "audit_log" WHERE ((\#(column) IS NULL) OR (\#(column) > ?))"#
    )
    #expect(try await actors(nullOrLater) == ["late", "never"])

    // Row 15, with `nil` and with a date.
    var maybeDate: TextDate? = nil
    let isNil = db.from(AuditEntry.self).where { $0.createdAt.is(maybeDate) }
    #expect(
      normalizedSQL(isNil.statement().sql)
        == #"SELECT \#(AuditEntry.selectList) FROM "audit_log" WHERE (\#(column) IS ?)"#
    )
    #expect(try await actors(isNil) == ["never"])
    #expect(try await actors(db.from(AuditEntry.self).where { $0.createdAt == maybeDate }).isEmpty)
    maybeDate = TextDate(early)
    let isDate = db.from(AuditEntry.self).where { $0.createdAt.is(maybeDate) }
    #expect(isDate.statement().sql == isNil.statement().sql)
    #expect(try await actors(isDate) == ["early"])
    #expect(try await actors(db.from(AuditEntry.self).where { $0.createdAt == maybeDate }) == ["early"])
    #expect(try await actors(db.from(AuditEntry.self).where { !($0.createdAt == nil) }) == ["early", "late"])
  }
}
