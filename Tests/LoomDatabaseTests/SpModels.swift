// swift-format-ignore-file
//
// Models of the Phase 3 part of the test plans of `01`, `02`, `05`, `09` and `10` (`13-roadmap.md` §2): the suites
// `IdentifierWriteTests`, `ModelWriteTests`, `RelationshipFindTests`, `SeedWriteTests` and `DatabaseWriteTests`.

import Foundation
import Loom

// MARK: Self-reference (`02` §11 `selfReferenceSpellings`, `05` §11 `selfReferencingToMany`)

@Table("sp_node")
struct SpNode {
  typealias RawID = Int
  var id: SpNode.ID
  var parentID: SpNode.ID?
  var name: String
  var children: [SpNode]
}

// MARK: A model named `Owner` (`01` §6.8 rule 7, §11 `modelNamedOwner`), with a cascading child (`05` §11)

enum SpNames {
  @Table("sp_owner")
  struct Owner {
    typealias RawID = Int
    var id: ID
    var name: String
    var pets: [SpNames.Pet]
  }

  @Table("sp_pet")
  struct Pet {
    typealias RawID = Int
    var id: ID
    @Column(onDelete: .cascade) var ownerID: SpNames.Owner.ID
    var mood: Mood
    var owner: SpNames.Owner?
  }
}

// MARK: Shared keys (`02` §6.9, §11 `sharedKeyIsAForeignKey`; `05` §11 `sharedKeyToOne`)

@Table("sp_file_meta")
struct SpFileMeta {
  var id: File.ID
  var note: String
  var file: File?
}

// MARK: UUID key spellings (`02` §6.3 rule 5, §11 `uuidKeyDefaultFollowsSpelling`)

@Table("sp_qualified_uuid")
struct SpQualifiedUUID {
  typealias RawID = Foundation.UUID
  var id: ID
  var label: String
}

@Table("sp_aliased_key")
struct SpAliasedKey {
  typealias Key = UUID
  typealias RawID = Key
  var id: ID
  var label: String
}

@Table("sp_bare_uuid")
struct SpBareUUID {
  var id: UUID
  var label: String
}

@Table("sp_token_key")
struct SpTokenKey {
  @Column(primaryKey: true) var token: UUID
  var label: String
}

// MARK: `references: .none` (`02` §11 `referencesNoneStillLoadsToOne`)

@Table("sp_soft_link")
struct SpSoftLink {
  typealias RawID = Int
  var id: ID
  @Column(references: .none) var fileID: File.ID
  @Column(references: .none) var collectorID: SpCollector.ID?
  var file: File?
}

@Table("sp_collector")
struct SpCollector {
  typealias RawID = Int
  var id: ID
  var links: [SpSoftLink]
}

// MARK: Views whose declared key is not unique (`02` §6.13 rule 2, §11 `duplicateKeyReturnsFirst`)

/// One row per `user_file` row, keyed by the file: two rows per key once a file is used twice.
@View("sp_v_file_rows")
struct SpFileRows {
  var id: File.ID
  var size: Int
  static let definition: ViewDefinition = .sql(#"SELECT "file_id" AS "id", "size" FROM "user_file""#)
}

/// The same mistake in a second view type: the fault is logged once per type.
@View("sp_v_file_counts")
struct SpFileCounts {
  var id: File.ID
  var count: Int
  static let definition: ViewDefinition = .sql(#"SELECT "file_id" AS "id", "count" FROM "user_file""#)
}

/// A third one, read only through `find(ids:)`.
@View("sp_v_file_sizes")
struct SpFileSizes {
  var id: File.ID
  var size: Int
  static let definition: ViewDefinition = .sql(#"SELECT "file_id" AS "id", "size" FROM "user_file""#)
}
