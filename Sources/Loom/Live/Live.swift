import LoomCore
import Observation

/// The latest snapshot of one row, refreshed after every commit that affects it.
///
/// Read properties through dynamic member lookup (`live.size`) or through `value`. Both are
/// tracked by the Observation framework, so SwiftUI views and `withObservationTracking`
/// re-evaluate when a refresh changes the row. There are no setters: write through the database
/// (`_ = try await live.database.update(live.id) { $0.size = .set(5) }`) and the commit refreshes
/// the object.
///
/// `value`, `isDeleted`, `id` and `database` are members of `Live` itself and win over entity
/// properties of the same name: for an entity with a `value` column, `live.value` is the
/// snapshot and `live.value.value` the column.
///
/// Off the main actor, read through `value`: `await live.value.size`. The dynamic member form
/// does not compile there, because a key path cannot cross to the main actor (§6.7 rule 26).
@Observable
@MainActor
@dynamicMemberLookup
public final class Live<Entity: Identified>: Identifiable {
  /// The most recent snapshot. After deletion, the last snapshot before the delete.
  public private(set) var value: Entity

  /// `true` once a commit deleted the row. Returns to `false` if a row with the same key is
  /// inserted again while this object is alive.
  public private(set) var isDeleted: Bool = false

  /// The key this object tracks. Never changes; reading it is not an observed access.
  public nonisolated let id: Entity.ID

  /// The database this object is refreshed from, held strongly: a database with a live object
  /// stays open until `close()` is called or the last such object is released.
  public nonisolated let database: Database

  /// Forwards reads to `value`.
  public subscript<V>(dynamicMember keyPath: KeyPath<Entity, V>) -> V { value[keyPath: keyPath] }

  // Phase 1 (`08-live-objects.md` §3.2) declares the object only. `LiveRegistry` and the
  // `Database.live(…)` entry points arrive with Phase 6; nothing in Loom calls `init` or
  // `apply` before then.

  init(value: Entity, database: Database) {
    self.value = value
    self.id = value.id
    self.database = database
  }

  /// Applied by `LiveRegistry`. `nil` marks deletion; a snapshot equal to `value` assigns nothing.
  ///
  /// The Observation framework compares nothing, so every assignment notifies. `value` is
  /// assigned only when the snapshot differs and `isDeleted` only when it flips (§6.5 rule 21).
  func apply(_ snapshot: Entity?) {
    guard let snapshot else {
      if !isDeleted { isDeleted = true }
      return
    }
    if isDeleted { isDeleted = false }
    if snapshot != value { value = snapshot }
  }
}
