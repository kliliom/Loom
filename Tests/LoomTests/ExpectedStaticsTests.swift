import Foundation
import Loom
import Testing

/// The expected static members of one model (`Support/ExpectedStatics.swift`). A member the
/// model's kind does not have is `nil`.
struct ExpectedStatics: Sendable {
  var type: any Record.Type
  var tableName: String
  var columnNames: [String]
  var selectList: String
  var hasRelationships: Bool
  var primaryKeyColumns: [String]?
  var primaryKeyPredicate: String?
  var primaryKeyIsRowID: Bool?
  var selectByIDSQL: String?
  var existsByIDSQL: String?
  var insertSQL: String?
  var insertIfAbsentSQL: String?
  /// `<column>><target type>:<nullable>` per descriptor.
  var foreignKeys: [String]?
  var isIdentifiedTable: Bool
  var versionColumn: String?
  var deleteByIDSQL: String?
  var updateSQL: String?
  var upsertSQL: String?
  var upsertUpdatesOnConflict: Bool?
}

/// Every static member of every model, compared with a value computed outside Swift. The same
/// file runs over the hand-written expansions (`LoomTests`) and over the output of the real
/// macros (`LoomMacroIntegrationTests`), so the two agree member by member, and the DDL each
/// renders is compared with one snapshot (`Support/ExpectedDDL.swift`).
@Suite struct ExpectedStaticsTests {
  @Test func everyModelIsListedOnce() {
    #expect(expectedStatics.count == 53)
    #expect(Set(expectedStatics.map(\.tableName)).count == expectedStatics.count)
  }

  @Test func recordMembers() {
    for expected in expectedStatics {
      let type = expected.type
      #expect(type.tableName == expected.tableName)
      #expect(type.columnNames == expected.columnNames, "\(expected.tableName)")
      #expect(type.selectList == expected.selectList, "\(expected.tableName)")
      #expect(type.hasRelationships == expected.hasRelationships, "\(expected.tableName)")
    }
  }

  @Test func identifiedMembers() {
    for expected in expectedStatics {
      guard let type = expected.type as? any Identified.Type else {
        #expect(expected.primaryKeyColumns == nil, "\(expected.tableName) is not Identified")
        continue
      }
      #expect(type.primaryKeyColumns == expected.primaryKeyColumns, "\(expected.tableName)")
      #expect(type.primaryKeyPredicate == expected.primaryKeyPredicate, "\(expected.tableName)")
      #expect(type.primaryKeyIsRowID == expected.primaryKeyIsRowID, "\(expected.tableName)")
      #expect(type.selectByIDSQL == expected.selectByIDSQL, "\(expected.tableName)")
      #expect(type.existsByIDSQL == expected.existsByIDSQL, "\(expected.tableName)")
    }
  }

  @Test func tableMembers() {
    for expected in expectedStatics {
      guard let type = expected.type as? any TableRecord.Type else {
        #expect(expected.insertSQL == nil, "\(expected.tableName) is not a TableRecord")
        #expect((expected.type as Any.Type) is any ViewRecord.Type)
        continue
      }
      #expect(type.insertSQL == expected.insertSQL, "\(expected.tableName)")
      #expect(type.insertIfAbsentSQL == expected.insertIfAbsentSQL, "\(expected.tableName)")
      let descriptors = type.foreignKeys.map { "\($0.column)>\($0.target):\($0.nullable)" }
      #expect(descriptors == expected.foreignKeys, "\(expected.tableName)")
      #expect(type.schema.name == expected.tableName)
      #expect(type.schema.columns.map(\.name) == expected.columnNames, "\(expected.tableName)")
      #expect(type.schema.primaryKey == expected.primaryKeyColumns ?? [], "\(expected.tableName)")
    }
  }

  @Test func identifiedTableMembers() {
    for expected in expectedStatics {
      guard let type = expected.type as? any IdentifiedTableRecord.Type else {
        #expect(expected.isIdentifiedTable == false, "\(expected.tableName) is not an IdentifiedTableRecord")
        continue
      }
      #expect(expected.isIdentifiedTable)
      #expect(type.versionColumn == expected.versionColumn, "\(expected.tableName)")
      #expect(type.deleteByIDSQL == expected.deleteByIDSQL, "\(expected.tableName)")
      #expect(type.updateSQL == expected.updateSQL, "\(expected.tableName)")
      #expect(type.upsertSQL == expected.upsertSQL, "\(expected.tableName)")
      #expect(type.upsertUpdatesOnConflict == expected.upsertUpdatesOnConflict, "\(expected.tableName)")
    }
  }

  /// `CREATE TABLE` and `CREATE INDEX` of every table, in the order of the list.
  static func renderedDDL() -> String {
    var statements: [String] = []
    for expected in expectedStatics {
      guard let type = expected.type as? any TableRecord.Type else { continue }
      do {
        statements.append(try type.schema.createTableSQL())
      } catch {
        statements.append("-- \(expected.tableName): \(error)")
      }
      statements.append(contentsOf: type.schema.createIndexSQL())
    }
    return statements.joined(separator: "\n")
  }

  @Test func schemaRendersTheSnapshot() {
    #expect(Self.renderedDDL() == expectedDDL)
  }
}
