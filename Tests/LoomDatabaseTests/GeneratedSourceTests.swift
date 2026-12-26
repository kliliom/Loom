import Foundation
import Testing

/// `03-query-dsl.md` §6.9 rule 44: `Query2` to `Query5` live in one generated file that is checked
/// in. Regenerating it must give the file in the repository, byte for byte.
@Suite struct GeneratedSourceTests {
  // The generator is a script the test starts as a process: not possible on an iOS simulator.
  #if os(macOS)
  @Test func joinedQueriesRegenerateByteForByte() throws {
    // Tests/LoomDatabaseTests/GeneratedSourceTests.swift -> the package root.
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let script = root.appendingPathComponent(".bin/generate-joined-queries.swift")
    let checkedIn = try Data(contentsOf: root.appendingPathComponent("Sources/Loom/Query/JoinedQueries.swift"))

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["swift", script.path, "--print"]
    process.currentDirectoryURL = root
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    // Read before waiting: the output is larger than a pipe's buffer.
    let generated = output.fileHandleForReading.readDataToEndOfFile()
    let diagnostics = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    try #require(
      process.terminationStatus == 0,
      "the generator failed: \(String(decoding: diagnostics, as: UTF8.self))"
    )
    #expect(!generated.isEmpty)
    #expect(
      generated == checkedIn,
      "Sources/Loom/Query/JoinedQueries.swift is out of date; run `swift .bin/generate-joined-queries.swift`"
    )
  }
  #endif
}
