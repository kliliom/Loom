import LoomCore

/// One named, append-only schema change.
public struct Migration: Sendable {
  /// What a migration runs: a closure on `DatabaseActor` that changes the schema and the data
  /// through the ``MigrationContext`` it receives. An error it throws rolls the migration back.
  public typealias Body = @DatabaseActor @Sendable (MigrationContext) async throws -> Void
  /// The name the migration log records once the migration has committed. It identifies the
  /// migration for good: never change it after it has shipped.
  public let name: String
  /// The change itself. The migrator runs it once per database, inside the migration's own
  /// exclusive transaction, and never on a fresh install.
  public let body: Body
  /// `name` must be non-empty and must not start with `_loom_`, which is reserved for the
  /// migrator's own log rows and step names (precondition).
  public init(_ name: String, _ body: @escaping Body) {
    precondition(!name.isEmpty, "A migration name must not be empty.")
    precondition(!name.hasPrefix("_loom_"), "A migration name must not start with \"_loom_\".")
    self.name = name
    self.body = body
  }
}
