// expect-success
//
// Positive control of `08-live-objects.md` §11 (`LiveActorTests`), §6.7 rule 26: on another actor a
// `Live` is read through `value`, and `id` and `database` without `await`. The dynamic member form is
// `LiveDynamicMemberOnAnotherActor.swift`.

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
    await live.value.size
  }

  func snapshot(of live: UserFile.Live) async -> (UserFile, Bool) {
    (await live.value, await live.isDeleted)
  }

  func key(of live: Live<UserFile>) -> (UserFile.ID, Database) {
    (live.id, live.database)
  }
}

@MainActor
func sizeOnMainActor(of live: Live<UserFile>) -> Int {
  live.size + live.value.count
}

func sizeFromNowhere(of live: Live<UserFile>) async -> Int {
  await live.value.size
}
