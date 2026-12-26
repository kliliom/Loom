import Foundation
import LoomCore

/// A cold asynchronous sequence of fetch results that re-runs after each commit touching the
/// region the fetch read.
///
/// Each iterator is an independent subscription: creating the value registers nothing;
/// `makeAsyncIterator()` does. The first element is the current result. Later elements are
/// delivered after commits, one per coalesced batch, and an iterator never returns an element
/// equal to the one it returned before (unless duplicates are included). The sequence ends
/// normally when the consuming task is cancelled, the iterator is dropped, or the database is
/// closed, also when it was closed before the subscription started. It ends with an error
/// when the fetch throws.
///
/// A slow consumer sees the latest value only; intermediate values are skipped.
///
/// Do not await an observation inside `read {}`, `write {}` or `transaction {}` of the same
/// database: `next()` throws `LoomORMError.unsupported` there (the fetch it waits for cannot
/// start before that scope ends). A `Task {}` created inside such a scope counts as inside it
/// until the scope has ended, because it inherits the scope's task-locals. Consume an
/// observation in a task created outside the scope, or in a `Task.detached`.
public struct ValueObservation<Value: Sendable>: AsyncSequence, Sendable {
  /// The fetched value.
  public typealias Element = Value
  /// The fetch error that ends the sequence.
  public typealias Failure = any Error

  /// The database the fetch runs on. `nil` for an observation built from an unbound query
  /// without `on:`; such an observation fails with `LoomORMError.unboundQuery` on first `next()`.
  public let database: Database?

  /// The fetch to run initially and after each relevant commit. Runs inside a deferred
  /// transaction on `DatabaseActor` with region recording on. Must not write.
  ///
  /// `relationships` is the region the relationship loads of a by-id fetch read, recorded
  /// apart from the row statement (§6.9 rule 34); `nil` for every other fetch.
  let fetch: @DatabaseActor @Sendable (Database) async throws -> (value: Value, relationships: DatabaseRegion?)

  /// Decides whether a refetched value is suppressed. `nil` means every refetch is delivered.
  let isDuplicate: (@Sendable (Value, Value) -> Bool)?

  /// The rowid restriction `observe(_:id:)` asks for when the key is the rowid; `nil`
  /// otherwise. Every fetch decides anew whether it is in force (§6.9 rule 34).
  let rowFilter: RowFilter?

  init(
    database: Database?,
    fetch: @escaping @DatabaseActor @Sendable (Database) async throws -> (value: Value, relationships: DatabaseRegion?),
    isDuplicate: (@Sendable (Value, Value) -> Bool)?,
    rowFilter: RowFilter? = nil
  ) {
    self.database = database
    self.fetch = fetch
    self.isDuplicate = isDuplicate
    self.rowFilter = rowFilter
  }

  /// One subscription. Owns the subscription's stream and remembers the value it returned last,
  /// which `next()` compares with the value it takes from the stream, so that it never returns
  /// two equal values in a row unless duplicates are included.
  public struct AsyncIterator: AsyncIteratorProtocol {
    /// `nil` once the subscription is over; releasing it unregisters the observer.
    var stream: AsyncThrowingStream<Value, any Error>.Iterator?
    let database: Database?
    let isDuplicate: (@Sendable (Value, Value) -> Bool)?
    var last: Value?

    /// Returns the next value, `nil` after cancellation or close, or throws the fetch error.
    /// Throws `LoomORMError.unsupported` when awaited inside a transaction scope of the same
    /// database, and `LoomORMError.unboundQuery` when the observation has no database. After
    /// `nil` or an error the subscription is over and every later call returns `nil`.
    ///
    /// Nonisolated: the transaction check and the duplicate comparison run on the global
    /// executor, whichever actor the `for try await` loop is on.
    public mutating func next() async throws -> Value? {
      guard stream != nil else {
        return nil
      }
      // Inside a transaction scope of the same database the fetch that produces the value
      // waits at the gate for the scope that would be waiting for the value.
      if let database, await database.isInTransaction {
        stream = nil
        throw LoomORMError.unsupported("ValueObservation awaited inside a transaction on the same database")
      }
      do {
        while let value = try await stream?.next() {
          // The stream's one-element buffer can replace a value nobody read by one equal to
          // the value read last; the producer's comparison cannot see that.
          if let isDuplicate, let last, isDuplicate(last, value) {
            continue
          }
          last = value
          return value
        }
      } catch {
        stream = nil
        throw error
      }
      stream = nil
      return nil
    }
  }

  /// Registers an observer and starts the initial fetch. Each call is a new subscription.
  public func makeAsyncIterator() -> AsyncIterator {
    guard let database else {
      let failed = AsyncThrowingStream<Value, any Error> { $0.finish(throwing: LoomORMError.unboundQuery) }
      return AsyncIterator(stream: failed.makeAsyncIterator(), database: nil, isDuplicate: nil)
    }

    let (stream, continuation) = AsyncThrowingStream<Value, any Error>.makeStream(
      bufferingPolicy: .bufferingNewest(1)
    )
    let id = UUID()
    let observation = self
    let warningSink = LoomLog.sink

    // Detached, like every task of Loom's own: a plain `Task {}` would inherit the task-locals
    // of the code that subscribes, LoomCore's transaction token among them (§6.1 rule 4).
    let registration = Task.detached(priority: .userInitiated) {
      await ObservationTestGate.pass(.registration, database)
      await ObservationService.register(
        observation,
        id: id,
        continuation: continuation,
        warningSink: warningSink,
        on: database
      )
    }
    // Installed after the registration task exists, because it cancels that task. A stream
    // the producer has ended meanwhile calls the handler with `.cancelled` when it is
    // released; that path finds nothing to remove and creates nothing (§6.1 rules 1 and 5).
    continuation.onTermination = { reason in
      guard case .cancelled = reason else {
        return
      }
      registration.cancel()
      Task.detached(priority: .userInitiated) {
        await ObservationTestGate.pass(.unregistration, database)
        await ObservationService.unregister(id, on: database)
      }
    }
    return AsyncIterator(stream: stream.makeAsyncIterator(), database: database, isDuplicate: isDuplicate)
  }
}

extension ValueObservation {
  /// Returns a copy that delivers every refetch, even when the value is unchanged.
  public func includingDuplicates() -> ValueObservation<Value> {
    ValueObservation(database: database, fetch: fetch, isDuplicate: nil, rowFilter: rowFilter)
  }

  /// Returns a copy that suppresses a refetched value when `isDuplicate(last, new)` is `true`.
  /// For values that are not `Equatable`, such as arrays of tuples:
  ///
  /// ```swift
  /// let sizes = db.from(UserFile.self).select(\.size, \.count).observe()
  ///   .removingDuplicates { $0.elementsEqual($1, by: ==) }
  /// ```
  public func removingDuplicates(
    by isDuplicate: @escaping @Sendable (Value, Value) -> Bool
  ) -> ValueObservation<Value> {
    ValueObservation(database: database, fetch: fetch, isDuplicate: isDuplicate, rowFilter: rowFilter)
  }
}
