// expect-error: type 'IDBag' does not conform to the 'Sendable' protocol
//
// `02-identifiers.md` §11 (`acceptsSendableCollections`): `find(_:ids:)` with a collection type that
// is not `Sendable`. The ids cross to `DatabaseActor`, so the parameter is
// `some Collection<T.ID> & Sendable`.

import Foundation
import Loom

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
}

final class Counter {
  var reads = 0
}

struct IDBag: Collection {
  var ids: [User.ID]
  var counter = Counter()

  var startIndex: Int { ids.startIndex }
  var endIndex: Int { ids.endIndex }
  subscript(position: Int) -> User.ID { ids[position] }
  func index(after i: Int) -> Int { ids.index(after: i) }
}

func users(db: Database, in bag: IDBag) async throws -> [User] {
  try await db.find(User.self, ids: bag)
}
