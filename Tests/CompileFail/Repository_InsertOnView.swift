// expect-error: referencing instance method 'insert' on 'Repository' requires that 'CustomerEventRepository.Entity' (aka 'CustomerEvent') conform to 'TableRecord'
//
// `06-repositories.md` §11, §3.4, requirement 2: `insert` on a view repository. The insert methods
// are in the extension `where Entity: TableRecord`, and a `@View` is never a `TableRecord`.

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
struct CustomerEventRepository {}

func add(to events: CustomerEventRepository) async throws {
  _ = try await events.insert(CustomerEvent(name: "a"))
}
