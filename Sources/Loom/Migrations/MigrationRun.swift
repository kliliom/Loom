import Foundation
import LoomCore

/// The state of one run of `migrate`: the connection settings it found and what it changed
/// and committed (`09` §6.11).
@DatabaseActor
final class MigrationRun {
  let db: Database
  let hooks: MigratorHooks
  private let foreignKeys: Bool
  private let legacyAlterTable: Bool
  private let doubleQuotedStrings: (dml: Bool, ddl: Bool)

  /// Enforcement as the run has it now.
  private var foreignKeysEnabled: Bool
  /// The run changed a setting at some point, the rename of `rebuildTable` included.
  private(set) var changedSettings = false
  /// A step of the run committed: the fresh install, a migration or the view step.
  var committedStep = false
  var createdOrMigrated = false
  /// The migrations this run committed, in the order they ran.
  var committedMigrations: [String] = []

  /// Reads the three settings (rule 40). Nothing is changed yet.
  init(_ db: Database, hooks: MigratorHooks) async throws {
    self.db = db
    self.hooks = hooks
    foreignKeys = try await db.getForeignKeys()
    legacyAlterTable = try await db.getLegacyAlterTable()
    doubleQuotedStrings = try await db.getDoubleQuotedStringLiterals()
    foreignKeysEnabled = foreignKeys
  }

  /// `legacy_alter_table` off and both double-quoted-string flags off, each changed only
  /// where it differs.
  func applySettings() async throws {
    if legacyAlterTable {
      changedSettings = true
      try await db.setLegacyAlterTable(false)
    }
    if doubleQuotedStrings.dml || doubleQuotedStrings.ddl {
      changedSettings = true
      try await db.setDoubleQuotedStringLiterals(dml: false, ddl: false)
    }
  }

  /// Enforcement off, once, before the first pending migration (rule 17).
  func disableForeignKeys() async throws {
    guard foreignKeysEnabled else { return }
    changedSettings = true
    try await db.setForeignKeys(false)
    foreignKeysEnabled = false
  }

  /// The final rename of `rebuildTable` runs with `legacy_alter_table` on (rule 30, step 5).
  func withLegacyAlterTable(_ body: () async throws -> Void) async throws {
    changedSettings = true
    try await db.setLegacyAlterTable(true)
    do {
      try await body()
    } catch {
      // Also when the statement fails. In a cancelled task this call throws as well, and the
      // restore at the end of the run turns the setting off.
      try? await db.setLegacyAlterTable(false)
      throw error
    }
    try await db.setLegacyAlterTable(false)
  }

  /// Sets the three settings back to the values read at the start (rule 42). Each call is
  /// attempted even when an earlier one threw; the first error is returned.
  func restoreSettings() async -> (any Error)? {
    var first: (any Error)?
    do {
      try await db.setForeignKeys(foreignKeys)
    } catch {
      first = first ?? error
    }
    do {
      if let restore = hooks.restoreLegacyAlterTable {
        try await restore(db, legacyAlterTable)
      } else {
        try await db.setLegacyAlterTable(legacyAlterTable)
      }
    } catch {
      first = first ?? error
    }
    do {
      try await db.setDoubleQuotedStringLiterals(dml: doubleQuotedStrings.dml, ddl: doubleQuotedStrings.ddl)
    } catch {
      first = first ?? error
    }
    return first
  }
}

/// What one step of a migration holds besides the connection: the views that were set aside
/// (`09` §6.12).
@DatabaseActor
final class MigrationStepState {
  struct SetAsideView {
    var name: String
    var sql: String
    /// The view's `INSTEAD OF` triggers: name and original text.
    var triggers: [(name: String, sql: String)]
    /// The body dropped it with `dropView`: it is not put back.
    var dropped = false
  }

  var views: [SetAsideView] = []

  func index(ofViewNamed name: String) -> Int? {
    views.firstIndex { !$0.dropped && SQLName.equal($0.name, name) }
  }
}
