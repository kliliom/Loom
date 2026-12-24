import Foundation
import XCTest

/// The hand-written expansions of `Tests/LoomTests/Fixtures` against the macros.
///
/// Each fixture model quotes its input in a comment and follows it with the expansion written
/// out by hand, which `LoomTests` compiles and runs. This suite expands every quoted input and
/// compares the result with the text below it, line by line. Blank lines and the fixture's
/// `// Member expansion:` marker are not compared; everything else is, including indentation.
final class FixtureExpansionTests: XCTestCase {
  private struct Model {
    var name: String
    var input: String
    var expected: String
  }

  /// The files whose models the macros produce. `HandWritten.swift` holds the two expansions
  /// changed by hand and is not compared.
  private static let files = [
    "RunningExample.swift", "KeyForms.swift", "Relationships.swift", "SchemaFeatures.swift", "Conformances.swift",
  ]

  private static var fixtures: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("LoomTests/Fixtures")
  }

  private func models(in file: String) throws -> [Model] {
    let text = try String(contentsOf: Self.fixtures.appendingPathComponent(file), encoding: .utf8)
    var result: [Model] = []
    for segment in text.components(separatedBy: "/* Input:\n\n").dropFirst() {
      let parts = segment.components(separatedBy: "\n*/\n")
      XCTAssertEqual(parts.count, 2, "\(file): an input comment must be followed by its expansion")
      guard parts.count == 2 else { continue }
      let head = parts[1].prefix(while: { $0 != "\n" })
      let words = head.split(whereSeparator: { $0 == " " || $0 == ":" })
      let name = words.drop(while: { $0 != "struct" }).dropFirst().first.map(String.init) ?? "?"
      result.append(Model(name: name, input: parts[0], expected: parts[1]))
    }
    return result
  }

  private func comparedLines(_ text: String) -> [String] {
    text.split(separator: "\n", omittingEmptySubsequences: false)
      .map { line in
        var line = String(line)
        while line.hasSuffix(" ") { line.removeLast() }
        return line
      }
      .filter { !$0.isEmpty && $0 != "  // Member expansion:" }
  }

  func testEveryFixtureIsTheExpansionOfItsInput() throws {
    var compared = 0
    for file in Self.files {
      for model in try models(in: file) {
        // The compiler leaves `Equatable` out of `conformingTo:` for a type that states it.
        let equatable = model.expected.contains("extension \(model.name): Equatable {}")
        let actual = comparedLines(expand(model.input, equatable: equatable))
        let expected = comparedLines(model.expected)
        compared += 1
        if actual == expected { continue }
        if let directory = ProcessInfo.processInfo.environment["LOOM_FIXTURE_DIFF_DIR"] {
          // For reading a difference with `diff`: both texts as compared.
          let base = URL(fileURLWithPath: directory)
          try actual.joined(separator: "\n").write(
            to: base.appendingPathComponent("\(model.name).macro"),
            atomically: true,
            encoding: .utf8
          )
          try expected.joined(separator: "\n").write(
            to: base.appendingPathComponent("\(model.name).fixture"),
            atomically: true,
            encoding: .utf8
          )
        }
        let common = zip(actual, expected).prefix(while: { $0 == $1 }).count
        let got = actual.dropFirst(common).prefix(3).joined(separator: "\n")
        let want = expected.dropFirst(common).prefix(3).joined(separator: "\n")
        XCTFail(
          "\(file) \(model.name): differs at compared line \(common + 1) "
            + "(\(actual.count) lines, expected \(expected.count))\nmacro:\n\(got)\nfixture:\n\(want)"
        )
      }
    }
    XCTAssertEqual(compared, 53)
  }
}
