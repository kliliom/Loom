import Foundation
import Loom
import LoomCore
import LoomTesting
import Testing

/// `QuerySendabilityTests` of `03-query-dsl.md` §11 (§3.1, §6.1 rule 2, §6.8 rule 38): a query keeps the results
/// of its clause closures and never the closures, so it is `Sendable` whatever they captured.
///
/// That this file compiles in Swift 6 mode is part of the test: `PqBox` is a class that is not `Sendable`, and the
/// queries built from closures that capture one are sent to detached tasks.
@DatabaseActor
@Suite struct QuerySendabilityTests {
  private func requireSendable<T: Sendable>(_ value: T) -> T { value }

  /// A query built from closures that capture a non-`Sendable` object is passed to a detached task and fetched
  /// there.
  @Test func queryBuiltFromNonSendableCapturesIsFetchedInADetachedTask() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let box = PqBox(threshold: 5, prefix: "/a", descending: true)

    let query = db.from(UserFile.self)
      .where { $0.size > box.threshold }
      .order { [box.descending ? $0.size.desc() : $0.size.asc()] }
    let task = Task.detached { try await query.fetch() }
    let fetched = try await task.value
    #expect(fetched.map(\.id) == [rows.userFiles[2].id, rows.userFiles[0].id])
    // The values were read when the closures ran: a later change of the object does not reach the query.
    box.threshold = 1000
    box.descending = false
    let again = try await Task.detached { try await query.fetch() }.value
    #expect(again == fetched)

    // Every clause that takes a closure, on a joined query, with a projection.
    box.threshold = 5
    let joined = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id && $1.path.like(box.prefix + "%") }
      .where { $0.size > box.threshold && $1.path == box.prefix }
      .group { box.descending ? [$1.path, $0.userID] : [$0.userID, $1.path] }
      .having { userFile, _ in userFile.size.sum() > box.threshold }
      .order { userFile, _ in [box.descending ? userFile.size.sum().desc() : userFile.size.sum().asc()] }
      .select { ($1.path, $0.size.sum(), $0.id.count() + box.threshold) }
    let sent = requireSendable(joined)
    let sums = try await Task.detached { try await sent.fetch() }.value
    #expect(sums.count == 2)
    #expect(sums[0] == ("/a", 10, 6))
    #expect(sums[1] == ("/a", 30, 6))
    let count = try await Task.detached { try await sent.fetchCount() }.value
    #expect(count == 2)

    // A single-value projection, its subquery, and an unbound query sent with the database.
    let sizes = db.from(UserFile.self).select { $0.size + box.threshold }.where { $0.count < box.threshold }
    let subquery = requireSendable(
      db.from(User.self).select(\.id).where { $0.name.like("ad\(box.prefix.last ?? "a")") }.subquery
    )
    let unbound = UserFile.all().where { $0.userID.in(subquery) && $0.size >= box.threshold }.order(\.size)
    let results = try await Task.detached {
      (try await sizes.order(\.size).fetch(), try await unbound.fetch(on: db), try await unbound.fetchOne(on: db))
    }.value
    #expect(results.0 == [10, 15, 35])
    #expect(results.1.map(\.id) == [rows.userFiles[1].id, rows.userFiles[0].id])
    #expect(results.2?.id == rows.userFiles[1].id)
  }

  /// The five query types and what they are made of are `Sendable`.
  @Test func everyQueryTypeIsSendable() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let box = PqBox(threshold: 0)
    let one = requireSendable(db.from(UserFile.self).where { $0.size > box.threshold })
    let two = requireSendable(one.join(File.self) { $0.fileID == $1.id })
    let three = requireSendable(two.leftJoin(Attributes.self) { $0.id == $2.userFileID })
    let four = requireSendable(three.join(User.self) { $0.userID == $3.id })
    let five = requireSendable(four.leftJoin(Attributes.self, as: "other") { $0.id == $4.userFileID })
    let tuples = requireSendable(five.selectAll())
    let anyQuery: any QueryProtocol<UserFile, UserFile> = requireSendable(five)
    let ordering = requireSendable(UserFile.columns.size.desc(nulls: .last))
    _ = requireSendable(one.storage)
    _ = requireSendable(ordering)

    let counts = try await Task.detached {
      [
        try await one.fetchCount(), try await two.fetchCount(), try await three.fetchCount(),
        try await four.fetchCount(), try await five.fetchCount(), try await tuples.fetchCount(),
        try await anyQuery.fetchCount(),
      ]
    }.value
    #expect(counts == [0, 0, 0, 0, 0, 0, 0])
  }

  /// The object a clause closure captured is released when the clause method returns: the query holds the
  /// expression the closure returned and nothing of the closure.
  @Test func capturedObjectIsReleasedWhenTheClauseMethodReturns() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    weak var released: PqBox?
    let query: Query<UserFile, UserFile>
    do {
      let box = PqBox(threshold: 5)
      released = box
      query = db.from(UserFile.self).where { $0.size > box.threshold }
      #expect(released != nil)
    }
    // The query is alive and the object is gone.
    #expect(released == nil)
    #expect(try await query.order(\.size).fetch().map(\.id) == [rows.userFiles[0].id, rows.userFiles[2].id])

    // The same for every clause that takes a closure, on each of them alone and on a joined, projected query.
    weak var first: PqBox?
    weak var second: PqBox?
    let built = Self.build(on: db, keeping: &first, and: &second)
    #expect(first == nil)
    #expect(second == nil)
    let sums = try await Task.detached { try await built.fetch() }.value
    #expect(sums.count == 2)
    #expect(sums[0] == ("/a", 10))
    #expect(sums[1] == ("/a", 30))
  }

  /// A query whose every closure captured one of two objects that exist only inside this function.
  private static func build(
    on db: Database,
    keeping first: inout PqBox?,
    and second: inout PqBox?
  ) -> Query2<UserFile, File, (String, Int?)> {
    let box = PqBox(threshold: 5, prefix: "/a", descending: false)
    let other = PqBox(threshold: 1)
    first = box
    second = other
    return db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id && $1.path == box.prefix }
      .where { userFile, _ in userFile.size > box.threshold && userFile.count >= other.threshold }
      .group { other.descending ? [$1.path, $0.userID] : [$0.userID, $1.path] }
      .having { userFile, _ in userFile.size.sum() > other.threshold }
      .order { userFile, _ in [box.descending ? userFile.size.sum().desc() : userFile.size.sum().asc()] }
      .select { ($1.path, (box.descending ? $0.count : $0.size).sum()) }
  }
}
