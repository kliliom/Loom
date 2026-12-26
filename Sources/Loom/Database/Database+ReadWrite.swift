import LoomCore

extension Database {
  /// Runs `body` inside a deferred transaction, giving it one consistent snapshot of the database.
  ///
  /// When the calling task is already inside a transaction the body runs in it as it is: no
  /// savepoint is opened, because a read has nothing to roll back. Other tasks' statements wait
  /// at LoomCore's transaction gate until `body` returns, so keep bodies short and never await
  /// non-database work inside them. Use ``write(_:)`` for a body that writes.
  public func read<T: Sendable>(_ body: @DatabaseActor (Database) async throws -> T) async throws -> T {
    if isInTransaction {
      return try await body(self)
    }
    return try await transaction(kind: .deferred, body)
  }

  /// Runs `body` inside an immediate transaction, failing at `BEGIN` if another connection holds
  /// the write lock for longer than `busyTimeout`.
  ///
  /// When the calling task is already inside a transaction the call opens a savepoint instead.
  /// Returning commits; throwing rolls the scope back and rethrows. In WAL mode a `write {}`
  /// that got past `BEGIN` cannot fail on another connection's lock. In a rollback-journal
  /// mode `COMMIT` also waits for other connections' readers and can fail with `.busy` after
  /// the body ran; the transaction is then rolled back.
  public func write<T: Sendable>(_ body: @DatabaseActor (Database) async throws -> T) async throws -> T {
    try await transaction(kind: .immediate, body)
  }
}
