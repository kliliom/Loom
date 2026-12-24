import LoomCore

/// Brings a database to the current schema.
///
/// Phase 1 declares the type with the two step names that `LoomORMError.migrationFailed`
/// describes itself with, and nothing else. Migrations, the schema, `seed`, `migrate` and
/// `validateSchema` (`09-schema-and-migrations.md` §3.2) arrive with Phase 2.
public struct Migrator: Sendable {
  /// `"_loom_baseline"`: the name of the baseline log row, and the `name` of
  /// `.migrationFailed` when creating a fresh database fails (§8).
  public static let baselineName: String = "_loom_baseline"
  /// `"_loom_views"`: the `name` of `.migrationFailed` when the view step fails (§8).
  public static let viewsName: String = "_loom_views"
}
