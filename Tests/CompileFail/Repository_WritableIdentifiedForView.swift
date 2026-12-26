// expect-error: type 'CustomerEventRepository' does not conform to protocol 'WritableIdentifiedRepository'
// expect-error: type 'CustomerEventRepository.Entity' (aka 'CustomerEvent') does not conform to protocol 'IdentifiedTableRecord'
// expect-error: type 'CustomerEventRepository.Entity' (aka 'CustomerEvent') does not conform to protocol 'TableRecord'
//
// `06-repositories.md` §11, §3.6, requirement 4: `WritableIdentifiedRepository` adopted for a view.
// The named protocols carry `where Entity:` constraints, so the compiler checks the adoption.

import Foundation
import Loom

@Table
struct Attributes {
  typealias RawID = Int
  var id: ID
  var key: String
  var value: String
}

@View("customer_event")
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)
}

@Repository(CustomerEvent.self)
struct CustomerEventRepository: WritableIdentifiedRepository {}
