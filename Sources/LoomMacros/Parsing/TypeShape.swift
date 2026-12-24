import SwiftSyntax

/// What the macros read from the spelling of a type. Everything here is textual: the plugin sees
/// syntax and resolves no names (`01-models-and-macros.md` §6.7).
enum TypeShape {
  /// The type as written, without surrounding trivia.
  static func text(_ type: TypeSyntax) -> String {
    type.trimmedDescription
  }

  /// The type's tokens without any trivia, the form two spellings are compared in.
  static func normalized(_ node: some SyntaxProtocol) -> String {
    node.tokens(viewMode: .sourceAccurate).map(\.text).joined()
  }

  /// `T` for `T?`, `T!`, `Optional<T>` and `Swift.Optional<T>`; `nil` for every other type.
  static func optionalWrapped(_ type: TypeSyntax) -> TypeSyntax? {
    if let optional = type.as(OptionalTypeSyntax.self) {
      return optional.wrappedType.trimmed
    }
    if let optional = type.as(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
      return optional.wrappedType.trimmed
    }
    return singleGenericArgument(of: type, named: "Optional")
  }

  /// `X` for `[X]`, `Array<X>` and `Swift.Array<X>`; `nil` for every other type.
  static func arrayElement(_ type: TypeSyntax) -> TypeSyntax? {
    if let array = type.as(ArrayTypeSyntax.self) {
      return array.element.trimmed
    }
    return singleGenericArgument(of: type, named: "Array")
  }

  private static func singleGenericArgument(of type: TypeSyntax, named name: String) -> TypeSyntax? {
    let clause: GenericArgumentClauseSyntax?
    if let identifier = type.as(IdentifierTypeSyntax.self), identifier.name.text == name {
      clause = identifier.genericArgumentClause
    } else if let member = type.as(MemberTypeSyntax.self), member.name.text == name,
      normalized(member.baseType) == "Swift"
    {
      clause = member.genericArgumentClause
    } else {
      clause = nil
    }
    guard let arguments = clause?.arguments, arguments.count == 1, let first = arguments.first else { return nil }
    return first.argument.trimmed
  }

  /// `true` for a type written as a name, simple or dotted: what a record type looks like.
  static func isNominal(_ type: TypeSyntax) -> Bool {
    type.is(IdentifierTypeSyntax.self) || type.is(MemberTypeSyntax.self)
  }

  /// `X` when the type is written `X.ID`, where `X` is one or more dotted identifiers.
  static func identifierOwner(_ type: TypeSyntax) -> String? {
    guard let member = type.as(MemberTypeSyntax.self), member.name.text == "ID",
      member.genericArgumentClause == nil, isDottedName(member.baseType)
    else { return nil }
    return normalized(member.baseType)
  }

  private static func isDottedName(_ type: TypeSyntax) -> Bool {
    if let identifier = type.as(IdentifierTypeSyntax.self) {
      return identifier.genericArgumentClause == nil
    }
    if let member = type.as(MemberTypeSyntax.self) {
      return member.genericArgumentClause == nil && isDottedName(member.baseType)
    }
    return false
  }

  /// `true` when the type, or a type written inside it, begins with the unqualified identifier
  /// `name` (`OwningRecord`, `OwningRecord.ID?`, `[OwningRecord]`, `JSON<OwningRecord.Meta>`).
  static func mentionsUnqualified(_ name: String, in type: TypeSyntax) -> Bool {
    for token in type.tokens(viewMode: .sourceAccurate) where token.text == name {
      if token.parent?.is(IdentifierTypeSyntax.self) == true { return true }
    }
    return false
  }

  /// The node's text with every `Self` token replaced by `name` (`01` §6.8 rule 6).
  static func replacingSelf(in node: some SyntaxProtocol, with name: String) -> String {
    SelfReplacer(name: name).rewrite(node.trimmed).description
  }

  /// A written type or expression in both forms the expansion needs.
  static func copied(_ node: some SyntaxProtocol, model name: String) -> CopiedText {
    CopiedText(node.trimmedDescription, nested: replacingSelf(in: node, with: name))
  }
}

private final class SelfReplacer: SyntaxRewriter {
  private let name: String

  init(name: String) {
    self.name = name
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ token: TokenSyntax) -> TokenSyntax {
    token.tokenKind == .keyword(.Self) ? token.with(\.tokenKind, .identifier(name)) : token
  }
}
