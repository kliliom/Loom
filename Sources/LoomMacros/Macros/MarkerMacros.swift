import SwiftSyntax
import SwiftSyntaxMacros

/// A macro that expands to nothing: `TableMacro` and `ViewMacro` read it from the member list.
protocol MarkerMacro: PeerMacro {}

extension MarkerMacro {
  public static func expansion(
    of node: AttributeSyntax,
    providingPeersOf declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    []
  }
}

/// `@Column`: customises one column (`01-models-and-macros.md` §3.5).
public struct ColumnMacro: MarkerMacro {}

/// `@Transient`: excludes a stored property from the table (`01-models-and-macros.md` §3.5).
public struct TransientMacro: MarkerMacro {}

/// `@Relation`: resolves relationship inference (`05-relationships.md` §3).
public struct RelationMacro: MarkerMacro {}
