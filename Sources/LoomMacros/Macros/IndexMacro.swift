import SwiftSyntax
import SwiftSyntaxMacros

/// `#Index` and `#Unique`: declarations in the body of a `@Table` struct that `TableMacro` reads
/// (`01-models-and-macros.md` §3.5). They expand to nothing.
///
/// Everything about the columns is checked by `TableMacro`, which sees the struct. What only
/// this macro can see is a use that no `@Table` struct encloses.
public struct IndexMacro: DeclarationMacro {
  public static func expansion(
    of node: some FreestandingMacroExpansionSyntax,
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    if !isInsideModel(context) {
      context.diagnose(LoomDiagnostic.indexOutsideTable(node.macroName.text).at(node))
    }
    return []
  }

  /// `true` when the innermost enclosing declaration is a `@Table` struct, or a `@View` struct,
  /// for which `ViewMacro` reports `views have no indexes`.
  private static func isInsideModel(_ context: some MacroExpansionContext) -> Bool {
    guard let structure = context.lexicalContext.first?.as(StructDeclSyntax.self) else { return false }
    return structure.attributes.contains { element in
      guard case .attribute(let attribute) = element else { return false }
      let name = TypeShape.normalized(attribute.attributeName)
      return ["Table", "Loom.Table", "View", "Loom.View"].contains(name)
    }
  }
}
