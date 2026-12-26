// expect-error: non-Sendable type 'KeyPath<UserFile, Int>' cannot be sent into main actor-isolated context in call to subscript 'subscript(dynamicMember:)'
//
// `08-live-objects.md` §11 (`LiveActorTests`), §6.7 rule 26: the dynamic member form of `Live` read
// on another actor. The key path would have to cross to the main actor; code there reads through
// `value` (`Control_LiveOnAnotherActor.swift`).

import Foundation
import Loom

@Table
struct UserFile {
  typealias RawID = Int
  var id: ID
  var size: Int
  var count: Int
}

actor Statistics {
  func size(of live: Live<UserFile>) async -> Int {
    await live.size
  }
}
