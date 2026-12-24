// swift-format-ignore-file
//
// The models of `Tests/LoomTests/Fixtures/Conformances.swift`, declared with the real macros. Each input is the text
// quoted above the hand-written expansion of the same name there.

import Foundation
import Loom

@Table
struct Hashed: Hashable {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table
struct CaseBlind: Equatable {
  typealias RawID = Int
  var id: ID
  var name: String
  static func == (lhs: CaseBlind, rhs: CaseBlind) -> Bool { lhs.name.lowercased() == rhs.name.lowercased() }
}

@Table
struct CaseBlindElsewhere {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table
struct CaseBlindUnstated {
  typealias RawID = Int
  var id: ID
  var name: String
  static func == (lhs: CaseBlindUnstated, rhs: CaseBlindUnstated) -> Bool {
    lhs.name.lowercased() == rhs.name.lowercased()
  }
}

@Table
struct IdentifiablePlain {
  typealias RawID = Int
  var id: ID
}

@Table
struct IdentifiableInherited: Identifiable {
  typealias RawID = Int
  var id: ID
}

@Table
struct IdentifiableSameFile {
  typealias RawID = Int
  var id: ID
}

extension IdentifiableSameFile: Identifiable {}

@Table
struct IdentifiableOtherFile {
  typealias RawID = Int
  var id: ID
}
