import SwiftCompilerPlugin
import SwiftSyntaxMacros

/// The compiler plugin behind Loom's macros. The declarations that name these types are in
/// `Sources/Loom/Macros.swift` (`01-models-and-macros.md` §3.5).
@main
struct LoomMacrosPlugin: CompilerPlugin {
  let providingMacros: [any Macro.Type] = [
    TableMacro.self,
    ViewMacro.self,
    ColumnMacro.self,
    TransientMacro.self,
    RelationMacro.self,
    IndexMacro.self,
    RepositoryMacro.self,
  ]
}
