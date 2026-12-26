import LoomCore

/// Something that renders to a `SQLStatement`. Unbound queries conform: `QueryProtocol`
/// refines it.
public protocol SQLRenderable: Sendable {
  /// The statement, with its bound values.
  func statement() -> SQLStatement
}
