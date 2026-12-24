import SwiftSyntax

/// Reads macro arguments as syntax. The plugin cannot evaluate expressions, so every argument is
/// a literal (`01-models-and-macros.md` §3.5).
enum Literals {
  /// The value of a string literal without interpolation.
  static func string(_ expression: ExprSyntax) -> String? {
    expression.as(StringLiteralExprSyntax.self)?.representedLiteralValue
  }

  static func bool(_ expression: ExprSyntax) -> Bool? {
    guard let literal = expression.as(BooleanLiteralExprSyntax.self) else { return nil }
    return literal.literal.tokenKind == .keyword(.true)
  }

  static func isNil(_ expression: ExprSyntax) -> Bool {
    expression.is(NilLiteralExprSyntax.self)
  }

  /// The values of an array of string literals.
  static func stringArray(_ expression: ExprSyntax) -> [String]? {
    guard let array = expression.as(ArrayExprSyntax.self) else { return nil }
    var values: [String] = []
    for element in array.elements {
      guard let value = string(element.expression) else { return nil }
      values.append(value)
    }
    return values
  }

  /// A case of one of the argument enums, written `.name`, `Enum.name` or `Loom.Enum.name`, with
  /// the arguments of its payload when it has one.
  static func enumCase(
    _ expression: ExprSyntax,
    of enumName: String
  ) -> (name: String, arguments: LabeledExprListSyntax?)? {
    if let call = expression.as(FunctionCallExprSyntax.self) {
      guard let name = caseName(call.calledExpression, of: enumName), call.trailingClosure == nil else { return nil }
      return (name, call.arguments)
    }
    guard let name = caseName(expression, of: enumName) else { return nil }
    return (name, nil)
  }

  private static func caseName(_ expression: ExprSyntax, of enumName: String) -> String? {
    guard let access = expression.as(MemberAccessExprSyntax.self) else { return nil }
    if let base = access.base {
      let written = TypeShape.normalized(base)
      guard written == enumName || written == "Loom." + enumName else { return nil }
    }
    return access.declName.baseName.text
  }

  /// The type of a `Type.self` argument, as written.
  static func metatype(_ expression: ExprSyntax) -> ExprSyntax? {
    guard let access = expression.as(MemberAccessExprSyntax.self),
      access.declName.baseName.tokenKind == .keyword(.self), let base = access.base
    else { return nil }
    return base.trimmed
  }

  /// A key-path literal `\Root.property` or `\.property` with exactly one property component.
  static func singlePropertyKeyPath(_ expression: ExprSyntax) -> (root: TypeSyntax?, property: TokenSyntax)? {
    guard let keyPath = expression.as(KeyPathExprSyntax.self), keyPath.components.count == 1,
      let component = keyPath.components.first,
      let property = component.component.as(KeyPathPropertyComponentSyntax.self),
      property.genericArgumentClause == nil
    else { return nil }
    return (keyPath.root?.trimmed, property.declName.baseName)
  }
}
