// expect-error: has no member 'column'
// expect-error: has no member 'defaultSQLStorageType'
//
// `02-identifiers.md` §11, §6.9 rule 4: a column typed `Membership.ID`. A composite id is not
// `Bindable`; the two diagnostics are those of `01-models-and-macros.md` §6.3.

import Foundation
import Loom

@Table
struct Membership {
  @Column(primaryKey: true) var userID: Int
  @Column(primaryKey: true) var groupID: Int
  var role: String
}

@Table
struct MembershipNote {
  typealias RawID = Int
  var id: ID
  @Column(references: .none) var membershipID: Membership.ID
  var text: String
}
