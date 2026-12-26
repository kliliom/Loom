import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

/// `@Repository(T.self)`: makes a final class or a struct a repository for `T`
/// (`06-repositories.md` §3.7, §4).
///
/// The member role adds `typealias Entity`, `let database` and `init(database:)` and reports
/// the diagnostics; the extension role adds the `Repository` conformance and stays silent. A
/// declaration with an error expands to nothing in both.
public struct RepositoryMacro: MemberMacro, ExtensionMacro {
  /// The expansion is written in the layout of the spec.
  public static var formatMode: FormatMode { .disabled }

  public static func expansion(
    of node: AttributeSyntax,
    providingMembersOf declaration: some DeclGroupSyntax,
    conformingTo protocols: [TypeSyntax],
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    if let problem = problem(of: declaration) {
      context.diagnose(problem.at(node))
      return []
    }
    guard let entity = entity(of: node) else {
      context.diagnose(LoomDiagnostic.repositoryEntity.at(node))
      return []
    }
    let access = accessModifier(of: declaration)
    var members = ["\(access)typealias Entity = \(entity)"]
    if let declared = declaredDatabase(in: declaration) {
      context.diagnose(LoomDiagnostic.repositoryMemberDeclared("database").at(declared))
    } else {
      members.append("\(access)let database: Database")
    }
    if let declared = declaredInitializer(in: declaration) {
      context.diagnose(LoomDiagnostic.repositoryMemberDeclared("init(database:)").at(declared))
    } else {
      members.append("\(access)init(database: Database) {\n  self.database = database\n}")
    }
    return members.map { DeclSyntax(stringLiteral: $0) }
  }

  public static func expansion(
    of node: AttributeSyntax,
    attachedTo declaration: some DeclGroupSyntax,
    providingExtensionsOf type: some TypeSyntaxProtocol,
    conformingTo protocols: [TypeSyntax],
    in context: some MacroExpansionContext
  ) throws -> [ExtensionDeclSyntax] {
    // The compiler leaves `Repository` out when the type states it itself. A capability protocol
    // in the inheritance clause does not count: the extension is still asked for.
    guard problem(of: declaration) == nil, entity(of: node) != nil, !protocols.isEmpty else {
      return []
    }
    let text = "extension \(type.trimmedDescription): Loom.Repository {}"
    return [DeclSyntax(stringLiteral: text).as(ExtensionDeclSyntax.self)].compactMap { $0 }
  }

  /// The error for a declaration that cannot be a repository (§4 rules 3 to 5).
  private static func problem(of declaration: some DeclGroupSyntax) -> LoomDiagnostic? {
    if declaration.is(StructDeclSyntax.self) {
      return nil
    }
    if let classDeclaration = declaration.as(ClassDeclSyntax.self) {
      let isFinal = classDeclaration.modifiers.contains { $0.name.tokenKind == .keyword(.final) }
      return isFinal ? nil : .repositoryNotFinal
    }
    if declaration.is(ActorDeclSyntax.self) {
      return .repositoryOnActor
    }
    return .repositoryKind
  }

  /// `UserFile` for the argument `UserFile.self`.
  private static func entity(of node: AttributeSyntax) -> String? {
    guard case .argumentList(let list) = node.arguments, list.count == 1, let argument = list.first,
      argument.label == nil,
      let member = argument.expression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.tokenKind == .keyword(.self),
      let base = member.base
    else {
      return nil
    }
    return base.trimmedDescription
  }

  /// The access level of the type, for the generated members. A `private` or `fileprivate`
  /// type gets none, as in `01-models-and-macros.md` §6.4.
  private static func accessModifier(of declaration: some DeclGroupSyntax) -> String {
    for modifier in declaration.modifiers {
      switch modifier.name.tokenKind {
      case .keyword(.public), .keyword(.open): return "public "
      case .keyword(.package): return "package "
      default: continue
      }
    }
    return ""
  }

  /// The type's own `database` property, stored or computed.
  private static func declaredDatabase(in declaration: some DeclGroupSyntax) -> Syntax? {
    for member in declaration.memberBlock.members {
      guard let variable = member.decl.as(VariableDeclSyntax.self) else { continue }
      for binding in variable.bindings {
        if let pattern = binding.pattern.as(IdentifierPatternSyntax.self),
          Naming.withoutBackticks(pattern.identifier.text) == "database"
        {
          return Syntax(pattern)
        }
      }
    }
    return nil
  }

  /// The type's own `init(database:)`.
  private static func declaredInitializer(in declaration: some DeclGroupSyntax) -> Syntax? {
    for member in declaration.memberBlock.members {
      guard let initializer = member.decl.as(InitializerDeclSyntax.self) else { continue }
      let parameters = initializer.signature.parameterClause.parameters
      if parameters.count == 1, parameters.first?.firstName.text == "database" {
        return Syntax(initializer.initKeyword)
      }
    }
    return nil
  }
}
