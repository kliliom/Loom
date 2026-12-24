import XCTest

@testable import LoomMacros

/// The table and column naming algorithm (`01-models-and-macros.md` §6.2).
final class NamingTests: XCTestCase {
  /// The names of a model and its columns as the expansion writes them.
  func testNamesInAnExpansion() {
    let expansion = expand(
      ##"""
      @Table
      struct HTMLSnippet {
        var id: Int
        var htmlURL: String
        var URLString: String
        var size2x: Int
        var a: Int
        var ABC: Int
        var `default`: Int
      }
      """##
    )
    assertContains(expansion, #"static let tableName: String = "html_snippet""#)
    assertContains(
      expansion,
      #"static let columnNames: [String] = ["id", "html_url", "url_string", "size2x", "a", "abc", "default"]"#
    )
    assertContains(expansion, #"static let columns: Columns = Columns(qualifier: "html_snippet")"#)
    assertContains(expansion, ##"#""html_snippet"."id" = ?"#"##)
  }

  func testSnakeCase() {
    let expected = [
      "UserFile": "user_file",
      "HTMLSnippet": "html_snippet",
      "URLString": "url_string",
      "userID": "user_id",
      "htmlURL": "html_url",
      "size2x": "size2x",
      "id": "id",
      "a": "a",
      "ABC": "abc",
      "createdAt": "created_at",
      "User": "user",
      "previousFileID": "previous_file_id",
      "snake_case": "snake_case",
    ]
    for (name, sqlName) in expected {
      XCTAssertEqual(Naming.snakeCase(name), sqlName, name)
    }
  }

  func testBackticksAreNotPartOfAName() {
    XCTAssertEqual(Naming.snakeCase(Naming.withoutBackticks("`default`")), "default")
    XCTAssertEqual(Naming.snakeCase(Naming.withoutBackticks("`isDefault`")), "is_default")
  }

  func testNameValidation() {
    for name in ["user", "excluded", "sqlite", "loom_meta", "a b", "Ünïcode"] {
      XCTAssertTrue(Naming.isValidSQLName(name), name)
    }
    for name in ["", "sqlite_master", "_loom_meta", "a\u{0}b", "SQLITE_x", "_LOOM_x"] {
      XCTAssertFalse(Naming.isValidSQLName(name), name)
    }
  }
}
