import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

/// What `@Table` and `@View` share: both parse the struct into a `ModelDeclaration` and print it
/// with the two emitters.
///
/// The compiler runs the member role and the extension role separately, each on the whole
/// declaration. The member role reports the diagnostics; the extension role parses again and
/// stays silent, so nothing is reported twice. A model with an error expands to nothing in both.
protocol ModelMacro: MemberMacro, ExtensionMacro {
  static var kind: ModelDeclaration.Kind { get }
}

extension ModelMacro {
  /// The expansions are written in the layout of the specs; `BasicFormat` would break their
  /// one-line bodies apart.
  public static var formatMode: FormatMode { .disabled }

  public static func expansion(
    of node: AttributeSyntax,
    providingMembersOf declaration: some DeclGroupSyntax,
    conformingTo protocols: [TypeSyntax],
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    guard let structure = declaration.as(StructDeclSyntax.self) else {
      context.diagnose(LoomDiagnostic.notAStruct(kind.attributeName).at(node))
      return []
    }
    let parser = ModelParser(
      kind: kind,
      attribute: node,
      declaration: structure,
      qualifiedName: qualifiedName(of: structure, in: context)
    )
    let model = parser.parse()
    for diagnostic in parser.diagnostics {
      context.diagnose(diagnostic)
    }
    guard let model else { return [] }
    return MemberEmitter(model: model).members().map { DeclSyntax(stringLiteral: $0) }
  }

  public static func expansion(
    of node: AttributeSyntax,
    attachedTo declaration: some DeclGroupSyntax,
    providingExtensionsOf type: some TypeSyntaxProtocol,
    conformingTo protocols: [TypeSyntax],
    in context: some MacroExpansionContext
  ) throws -> [ExtensionDeclSyntax] {
    guard let structure = declaration.as(StructDeclSyntax.self) else { return [] }
    let parser = ModelParser(
      kind: kind,
      attribute: node,
      declaration: structure,
      qualifiedName: type.trimmedDescription
    )
    guard let model = parser.parse() else { return [] }
    let addsEquatable = protocols.contains { written in
      let name = TypeShape.normalized(written)
      return name == "Equatable" || name == "Swift.Equatable"
    }
    return ExtensionEmitter(model: model, addsEquatable: addsEquatable).extensions().compactMap {
      DeclSyntax(stringLiteral: $0).as(ExtensionDeclSyntax.self)
    }
  }

  /// The model's name as the extensions spell it, built from the types the declaration is
  /// nested in. The extension role gets the same name from the compiler.
  private static func qualifiedName(of structure: StructDeclSyntax, in context: some MacroExpansionContext) -> String {
    var components = [Naming.withoutBackticks(structure.name.text)]
    for enclosing in context.lexicalContext {
      if let type = enclosing.asProtocol(NamedDeclSyntax.self), enclosing.asProtocol(DeclGroupSyntax.self) != nil {
        components.append(type.name.text)
      } else if let enclosing = enclosing.as(ExtensionDeclSyntax.self) {
        components.append(enclosing.extendedType.trimmedDescription)
      }
    }
    return components.reversed().joined(separator: ".")
  }
}

/// `@Table`: a table-backed model (`01-models-and-macros.md` §3.5).
public struct TableMacro: ModelMacro {
  static let kind = ModelDeclaration.Kind.table
}

/// `@View`: a view-backed, read-only model (`01-models-and-macros.md` §3.5).
public struct ViewMacro: ModelMacro {
  static let kind = ModelDeclaration.Kind.view
}
