// swift-format-ignore-file
//
// Models of `ObservationEmissionTests` (`07-observation.md` §11, `ObservationServiceTests`): the tables the running
// example lacks a constraint or a shape for.

import Foundation
import Loom

// MARK: Foreign-key actions (`cascade`, `dropped parent table`)

@Table("ob_parent")
struct ObParent {
  typealias RawID = Int
  var id: ID
  var name: String
}

/// A child whose parent's delete removes it.
@Table("ob_child")
struct ObChild {
  typealias RawID = Int
  var id: ID
  @Column(onDelete: .cascade) var parentID: ObParent.ID
  var label: String
}

@Table("ob_keeper")
struct ObKeeper {
  typealias RawID = Int
  var id: ID
  var name: String
}

/// A child whose parent's delete sets its key to NULL.
@Table("ob_ward")
struct ObWard {
  typealias RawID = Int
  var id: ID
  @Column(onDelete: .setNull) var keeperID: ObKeeper.ID?
  var label: String
}

// MARK: `REPLACE` conflicts

@Table("ob_account")
struct ObAccount {
  typealias RawID = Int
  var id: ID
  @Column(unique: true) var email: String
  var name: String
}

/// Mapped to a hand-written table whose `email` is `UNIQUE ON CONFLICT REPLACE` (`ObSupport.plainAccountDDL`); not
/// part of the schema.
@Table("ob_plain_account")
struct ObPlainAccount {
  typealias RawID = Int
  var id: ID
  var email: String
  var name: String
}

// MARK: Rowid precision and relationships (§6.9 rule 34)

/// Its relationship reads its own table.
@Table("ob_node")
struct ObNode {
  typealias RawID = Int
  var id: ObNode.ID
  var parentID: ObNode.ID?
  var name: String
  var children: [ObNode]
}

/// Its relationship reads another table.
@Table("ob_order")
struct ObOrder {
  typealias RawID = Int
  var id: ID
  var note: String
  var items: [ObOrderItem]
}

@Table("ob_order_item")
struct ObOrderItem {
  typealias RawID = Int
  var id: ID
  var orderID: ObOrder.ID
  var label: String
}

// MARK: `WITHOUT ROWID` (§6.9 rule 37)

@Table("ob_ledger", withoutRowID: true)
struct ObLedger {
  typealias RawID = Int
  var id: ID
  var note: String
}

// MARK: Views

/// A view over the running example's view `v_custom_data`.
@View("ob_v_event_name")
struct ObEventName {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "other_name" FROM "v_custom_data""#)
}

/// An identified view over `user`.
@View("ob_v_user")
struct ObUserView {
  var id: User.ID
  var name: String
  static let definition: ViewDefinition = .sql(#"SELECT "id", "name" FROM "user""#)
}

/// A value that is not `Equatable` (`db.observe` overloads).
struct ObNames: Sendable {
  var names: [String]
}
