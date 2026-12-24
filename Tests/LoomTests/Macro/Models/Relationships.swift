// swift-format-ignore-file
//
// The models of `Tests/LoomTests/Fixtures/Relationships.swift`, declared with the real macros. Each input is the text
// quoted above the hand-written expansion of the same name there.

import Foundation
import Loom

@Table
struct Node {
  typealias RawID = Int
  var id: Node.ID
  var parentID: Node.ID?
  var name: String
  var children: [Node]
}

@Table
struct Twig {
  typealias RawID = Int
  var id: ID
  var parentID: ID?
  var rootID: Self.ID?
  var children: [Twig]
}

@Table
struct Writer {
  typealias RawID = Int
  var id: ID
  var name: String
  @Relation(inverse: \Document.authorID) var authored: [Document]
  @Relation(inverse: \Document.editorID) var edited: [Document]
}

@Table
struct Document {
  typealias RawID = Int
  var id: ID
  var authorID: Writer.ID
  var editorID: Writer.ID?
  var ownerID: User.ID
  var title: String
}

@Table
struct Reader {
  typealias RawID = Int
  var id: ID
  var authored: [Document]
  @Relation(inverse: \Document.ownerID) var owned: [Document]
}

@Table
struct Attachment {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID?
  var owner: User?
}

@Table
struct Revision {
  typealias RawID = Int
  var id: ID
  var fileID: File.ID
  var previousFileID: File.ID?
  @Relation(via: \Self.fileID) var file: File?
  @Relation(via: \Self.previousFileID) var previous: File?
}

@Table
struct SoftLink {
  typealias RawID = Int
  var id: ID
  @Column(references: .none) var fileID: File.ID
  @Column(references: .none) var userID: User.ID
  @Column(references: .none) var collectorID: Collector.ID?
  var file: File?
  @Relation(via: \Self.fileID) var usage: FileUsage?
}

@Table
struct Collector {
  typealias RawID = Int
  var id: ID
  var links: [SoftLink]
  var attributes: [Attributes]
}

@Table
struct Channel {
  typealias RawID = Int
  var id: ID
  var name: String
  var lines: [ChannelLine]
}

@Table
struct ChannelLine {
  var channelID: Channel.ID
  var text: String
}

@Table
struct Owner {
  typealias RawID = Int
  var id: ID
  var name: String
  var pets: [Pet]
}

@Table
struct Pet {
  typealias RawID = Int
  var id: ID
  @Column(onDelete: .cascade) var ownerID: Owner.ID
  var mood: Mood
  var owner: Owner?
}

@Table
struct Squad {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var groupID: Group.ID
  var notes: [MembershipNote]
}

@Table
struct KeylessChild {
  typealias RawID = Int
  var id: ID
  var keylessID: Keyless.ID
  var text: String
}
