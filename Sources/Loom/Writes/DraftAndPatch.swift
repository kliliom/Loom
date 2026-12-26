import LoomCore

/// The partial-update type `@Table` generates as `Patch`.
///
/// A patch is a value: build it with `init()` and assign `Field`s, or let
/// `Database.update(_:_:)` build one for you from a closure. `assignments` is what the ORM
/// renders into `UPDATE "t" SET <column> = ?, … WHERE <pk> RETURNING …`.
public protocol PatchProtocol: Sendable {
  /// The table record this patch updates.
  associatedtype OwningRecord: TableRecord

  /// An empty patch: every field `.unset`.
  init()

  /// `(quotedColumn, binder)` pairs for every `.set` field, in column declaration order.
  ///
  /// `column` is the double-quoted, unqualified SQL column name (`"user_id"`). `binder` binds the
  /// value already converted to its storage representation (`@Column(as:)`), so the renderer
  /// treats every pair the same way.
  var assignments: [(column: String, binder: Database.ManagedBinder)] { get }

  /// `true` when no field is set. Default implementation: `assignments.isEmpty`.
  var isEmpty: Bool { get }
}

extension PatchProtocol {
  /// `true` when no field is set, which is when `assignments` is empty.
  public var isEmpty: Bool { assignments.isEmpty }
}

/// The insert type `@Table` generates as `Draft`.
///
/// Exists so that `db.insert(UserFile.Draft(…))` can infer the entity: Swift cannot infer `T`
/// from an argument typed `T.Draft`, but it can infer `D` from `D` and reach the table through
/// `D.OwningRecord`.
public protocol DraftProtocol: Sendable {
  /// The table record this draft inserts. `OwningRecord.Draft` is `Self`.
  associatedtype OwningRecord: TableRecord where OwningRecord.Draft == Self
}
