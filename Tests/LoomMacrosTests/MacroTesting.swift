import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest

@testable import LoomMacros

/// The macros as the compiler sees them. `equatable: false` stands for a type that states
/// `Equatable` itself: the compiler then leaves the protocol out of `conformingTo:`. `repository: false`
/// stands in the same way for a type that states `Repository` itself. A capability protocol in the
/// inheritance clause (`WritableIdentifiedRepository`) does not: Swift 6.4 still passes `Repository`.
func loomMacros(equatable: Bool = true, repository: Bool = true) -> [String: MacroSpec] {
  let equatableConformance: [TypeSyntax] = equatable ? ["Equatable"] : []
  let table: [TypeSyntax] = ["Record", "TableRecord", "Identified", "IdentifiedTableRecord"]
  let view: [TypeSyntax] = ["Record", "ViewRecord", "Identified"]
  return [
    "Table": MacroSpec(type: TableMacro.self, conformances: table + equatableConformance),
    "View": MacroSpec(type: ViewMacro.self, conformances: view + equatableConformance),
    "Column": MacroSpec(type: ColumnMacro.self),
    "Transient": MacroSpec(type: TransientMacro.self),
    "Relation": MacroSpec(type: RelationMacro.self),
    "Index": MacroSpec(type: IndexMacro.self),
    "Unique": MacroSpec(type: IndexMacro.self),
    "Repository": MacroSpec(type: RepositoryMacro.self, conformances: repository ? ["Repository"] : []),
  ]
}

/// `assertMacroExpansion` with Loom's macros and the package's two-space indentation.
func assertExpansion(
  _ source: String,
  _ expanded: String,
  diagnostics: [DiagnosticSpec] = [],
  equatable: Bool = true,
  repository: Bool = true,
  applyFixIts: [String]? = nil,
  fixedSource: String? = nil,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  assertMacroExpansion(
    source,
    expandedSource: expanded,
    diagnostics: diagnostics,
    macroSpecs: loomMacros(equatable: equatable, repository: repository),
    applyFixIts: applyFixIts,
    fixedSource: fixedSource,
    indentationWidth: .spaces(2),
    file: file,
    line: line
  )
}

/// A diagnostic of the Loom macros, by its identifier.
func diagnostic(
  _ id: String,
  _ message: String,
  line: Int,
  column: Int,
  severity: DiagnosticSeverity = .error,
  fixIts: [String] = [],
  originatorFile: StaticString = #filePath,
  originatorLine: UInt = #line
) -> DiagnosticSpec {
  DiagnosticSpec(
    id: MessageID(domain: "Loom", id: id),
    message: message,
    line: line,
    column: column,
    severity: severity,
    fixIts: fixIts.map { FixItSpec(message: $0) },
    originatorFile: originatorFile,
    originatorLine: originatorLine
  )
}

/// Expands `source` and returns the text, for tests that look for parts of an expansion.
/// Fails when the macros report a diagnostic, unless the test expects some.
func expand(
  _ source: String,
  equatable: Bool = true,
  allowingDiagnostics: Bool = false,
  file: StaticString = #filePath,
  line: UInt = #line
) -> String {
  let parsed = Parser.parse(source: source)
  let context = BasicMacroExpansionContext(
    sourceFiles: [parsed: .init(moduleName: "TestModule", fullFilePath: "test.swift")])
  let expanded = parsed.expand(
    macroSpecs: loomMacros(equatable: equatable),
    contextGenerator: {
      BasicMacroExpansionContext(sharingWith: context, lexicalContext: $0.allMacroLexicalContexts())
    },
    indentationWidth: .spaces(2)
  )
  if !allowingDiagnostics, !context.diagnostics.isEmpty {
    XCTFail("unexpected diagnostics: \(context.diagnostics.map(\.message))", file: file, line: line)
  }
  return expanded.description
}

func assertContains(_ text: String, _ fragment: String, file: StaticString = #filePath, line: UInt = #line) {
  XCTAssertTrue(text.contains(fragment), "missing:\n\(fragment)\n\nin:\n\(text)", file: file, line: line)
}

func assertAbsent(_ text: String, _ fragment: String, file: StaticString = #filePath, line: UInt = #line) {
  XCTAssertFalse(text.contains(fragment), "must not contain:\n\(fragment)\n\nin:\n\(text)", file: file, line: line)
}

/// The declaration that starts on the first line beginning with `head` (after its indentation),
/// up to the line that closes it at the same indentation: `struct Draft`, an extension.
func declaration(_ head: String, in text: String, file: StaticString = #filePath, line: UInt = #line) -> String {
  let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
  guard let start = lines.firstIndex(where: { $0.drop(while: { $0 == " " }).hasPrefix(head) }) else {
    XCTFail("no declaration starting with '\(head)'", file: file, line: line)
    return ""
  }
  let indentation = lines[start].prefix(while: { $0 == " " })
  let end = lines[start...].firstIndex(where: { $0 == indentation + "}" }) ?? start
  return lines[start...end].joined(separator: "\n")
}
