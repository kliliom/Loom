import SwiftDiagnostics
import SwiftSyntax

/// Member classification: column, transient, to-one or to-many (`01-models-and-macros.md` §6.1,
/// `05-relationships.md` §4.4).
extension ModelParser {
  func classifyProperties() {
    for index in stored.indices {
      stored[index].role = role(of: index)
    }
    for (index, sibling) in pendingVia {
      let name = Naming.withoutBackticks(sibling.text)
      let match = stored.indices.first { $0 != index && stored[$0].bareName == name && stored[$0].isColumn }
      if let match, case .toOne(let target, _) = stored[index].role {
        stored[index].role = .toOne(target: target, foreignKey: stored[match].name)
      } else {
        report(.viaNotFound(name, model: self.name), at: sibling)
        stored[index].role = nil
      }
    }
    for index in stored.indices {
      checkDeclaration(of: index)
    }
  }

  private func relationArguments(_ attribute: AttributeSyntax?) -> (via: ExprSyntax?, inverse: ExprSyntax?) {
    guard let attribute, case .argumentList(let list) = attribute.arguments else { return (nil, nil) }
    var result: (via: ExprSyntax?, inverse: ExprSyntax?) = (nil, nil)
    for argument in list where !Literals.isNil(argument.expression) {
      switch argument.label?.text {
      case "via": result.via = argument.expression
      case "inverse": result.inverse = argument.expression
      default: continue
      }
    }
    return result
  }

  /// The rules of `05` §4.4 in order; the first that matches decides.
  private func role(of index: Int) -> StoredProperty.Role? {
    let property = stored[index]
    let relation = property.relationAttribute
    let typeText = TypeShape.text(property.type)

    // Rules 1 and 2.
    if property.transientAttribute != nil || property.columnAttribute != nil {
      if let relation {
        report(kind == .view ? .onView(target: relationTarget(of: property)) : .conflictingAttributes, at: relation)
        return nil
      }
      return property.transientAttribute != nil ? .transient : .column
    }
    let arguments = relationArguments(relation)

    // Rule 3.
    if let element = TypeShape.arrayElement(property.type) {
      let elementText = TypeShape.text(element)
      if kind == .view {
        report(.onView(target: elementText), at: relation.map(Syntax.init) ?? Syntax(property.nameToken))
        return nil
      }
      if let via = arguments.via {
        report(.viaOnToMany(type: typeText), at: via)
        return nil
      }
      guard let inverse = arguments.inverse else { return .toMany(element: elementText, inverse: nil) }
      guard let keyPath = inverse.as(KeyPathExprSyntax.self), let root = keyPath.root,
        Literals.singlePropertyKeyPath(inverse) != nil
      else {
        report(.keyPathShape(model: name), at: inverse)
        return nil
      }
      if TypeShape.normalized(root) != TypeShape.normalized(element) {
        report(
          .inverseRoot(element: elementText, property: property.bareName),
          at: root,
          fixIts: [replaceRoot(root, with: elementText)]
        )
        return nil
      }
      return .toMany(element: elementText, inverse: inverse.trimmedDescription)
    }

    if let wrapped = property.optionalWrapped {
      // Rule 4.
      if let element = TypeShape.arrayElement(wrapped) {
        report(.optionalArray(element: TypeShape.text(element)), at: property.type)
        return nil
      }
      let target = TypeShape.text(wrapped)
      if let inverse = arguments.inverse {
        report(kind == .view ? .onView(target: target) : .inverseOnToOne(type: typeText), at: inverse)
        return nil
      }
      // Rule 5.
      if let via = arguments.via {
        if kind == .view {
          report(.onView(target: target), at: relation.map(Syntax.init) ?? Syntax(property.nameToken))
          return nil
        }
        guard let keyPath = via.as(KeyPathExprSyntax.self), let root = keyPath.root,
          let sibling = Literals.singlePropertyKeyPath(via)?.property
        else {
          report(.keyPathShape(model: name), at: via)
          return nil
        }
        if !isOwnType(TypeShape.normalized(root)) {
          report(.viaRoot(model: name), at: root, fixIts: [replaceRoot(root, with: name)])
          return nil
        }
        pendingVia.append((index, sibling))
        return .toOne(target: target, foreignKey: sibling.text)
      }
      // Rules 6 and 7.
      let candidates = TypeShape.isNominal(wrapped) ? siblings(of: index, typedWithIDOf: wrapped) : []
      if !candidates.isEmpty, kind == .view {
        report(.onView(target: target), at: relation.map(Syntax.init) ?? Syntax(property.nameToken))
        return nil
      }
      if candidates.count == 1 {
        return .toOne(target: target, foreignKey: stored[candidates[0]].name)
      }
      if candidates.count > 1 {
        let names = candidates.map { stored[$0].bareName }
        report(
          .ambiguousToOne(property: property.bareName, candidates: names, target: target, model: name),
          at: property.nameToken,
          fixIts: candidates.map { addVia(stored[$0].name, to: property) }
        )
        return nil
      }
      // Rule 8.
      if let relation {
        report(kind == .view ? .onView(target: target) : .notARelationship, at: relation)
        return nil
      }
      return .column
    }

    // Rule 9, which does not apply to views.
    if kind == .table, TypeShape.isNominal(property.type),
      let sibling = siblings(of: index, typedWithIDOf: property.type).first
    {
      let optional = OptionalTypeSyntax(wrappedType: property.type.trimmed)
        .with(\.leadingTrivia, property.type.leadingTrivia)
        .with(\.trailingTrivia, property.type.trailingTrivia)
      report(
        .nonOptionalToOne(
          property: property.bareName,
          target: typeText,
          sibling: stored[sibling].bareName,
          siblingType: TypeShape.text(stored[sibling].type)
        ),
        at: property.nameToken,
        fixIts: [
          FixIt(
            message: LoomFixIt(message: "make '\(property.bareName)' optional", id: "relation.nonOptionalToOne"),
            changes: [.replace(oldNode: Syntax(property.type), newNode: Syntax(optional))]
          )
        ]
      )
      return nil
    }
    // Rule 10.
    if let relation {
      report(kind == .view ? .onView(target: typeText) : .notARelationship, at: relation)
      return nil
    }
    return .column
  }

  private func relationTarget(of property: StoredProperty) -> String {
    let unwrapped = property.unwrapped
    return TypeShape.text(TypeShape.arrayElement(unwrapped) ?? unwrapped)
  }

  /// The stored properties, other than `index` and other than transients, whose written type is
  /// `X.ID` or its optional for the written type `X` of `target`.
  private func siblings(of index: Int, typedWithIDOf target: TypeSyntax) -> [Int] {
    let wanted = TypeShape.normalized(target) + ".ID"
    return stored.indices.filter { other in
      other != index && stored[other].transientAttribute == nil
        && TypeShape.normalized(stored[other].unwrapped) == wanted
    }
  }

  private func replaceRoot(_ root: TypeSyntax, with name: String) -> FixIt {
    let replacement = TypeSyntax(IdentifierTypeSyntax(name: .identifier(name)))
      .with(\.leadingTrivia, root.leadingTrivia)
      .with(\.trailingTrivia, root.trailingTrivia)
    return FixIt(
      message: LoomFixIt(message: "replace the root with '\(name)'", id: "relation.keyPathRoot"),
      changes: [.replace(oldNode: Syntax(root), newNode: Syntax(replacement))]
    )
  }

  private func addVia(_ sibling: String, to property: StoredProperty) -> FixIt {
    let text = "@Relation(via: \\\(name).\(sibling))"
    let declaration = property.declaration
    let attribute = AttributeSyntax(
      atSign: .atSignToken(leadingTrivia: declaration.leadingTrivia),
      attributeName: IdentifierTypeSyntax(name: .identifier("Relation")),
      leftParen: .leftParenToken(),
      arguments: .argumentList([
        LabeledExprSyntax(
          label: .identifier("via"),
          colon: .colonToken(trailingTrivia: .space),
          expression: ExprSyntax("\\\(raw: name).\(raw: sibling)")
        )
      ]),
      rightParen: .rightParenToken(trailingTrivia: .space)
    )
    var replacement = declaration.with(\.leadingTrivia, [])
    replacement.attributes = AttributeListSyntax([.attribute(attribute)] + Array(replacement.attributes))
    return FixIt(
      message: LoomFixIt(message: "add '\(text)'", id: "relation.ambiguousToOne"),
      changes: [.replace(oldNode: Syntax(declaration), newNode: Syntax(replacement))]
    )
  }

  /// What a classified property may and may not declare: `let`, initial values, defaults.
  private func checkDeclaration(of index: Int) {
    let property = stored[index]
    guard let role = property.role else { return }
    switch role {
    case .toOne, .toMany:
      if property.isLet {
        report(.mustBeVar, at: property.declaration.bindingSpecifier)
        stored[index].role = nil
        return
      }
      guard let initializer = property.initializer else { return }
      let canonical: Bool
      if case .toOne = role {
        canonical = initializer.is(NilLiteralExprSyntax.self)
      } else {
        canonical = initializer.as(ArrayExprSyntax.self)?.elements.isEmpty == true
      }
      if !canonical {
        report(.relationInitializer, at: initializer)
        stored[index].role = nil
      }
    case .column, .transient:
      if property.isLet, property.initializer != nil {
        report(.letWithInitialValue(property.bareName), at: property.nameToken)
        stored[index].role = nil
        return
      }
      if case .transient = role, property.initializer == nil, property.optionalWrapped == nil {
        report(.transientNeedsDefault(property.bareName), at: property.nameToken)
        stored[index].role = nil
      }
    }
  }
}
