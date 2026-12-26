import SwiftDiagnostics
import XCTest

/// `@Repository` expansions and diagnostics (`06-repositories.md` §4, §8, §11).
final class RepositoryMacroTests: XCTestCase {
  private static let databaseNote = "'database' is declared by the type; @Repository did not generate it"
  private static let initNote = "'init(database:)' is declared by the type; @Repository did not generate it"

  // MARK: Expansion

  /// The expansion of `06` §4. The type states no repository protocol, so the compiler asks for the
  /// `Repository` conformance.
  func testFinalClass() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      final class UserFileRepository {
        func large(minSize: Int) async throws -> [UserFile] {
          try await all().where { $0.size >= minSize }.order(\\.size, .desc).fetch()
        }
      }
      """,
      """
      final class UserFileRepository {
        func large(minSize: Int) async throws -> [UserFile] {
          try await all().where { $0.size >= minSize }.order(\\.size, .desc).fetch()
        }

        typealias Entity = UserFile

        let database: Database

        init(database: Database) {
          self.database = database
        }
      }

      extension UserFileRepository: Loom.Repository {}
      """
    )
  }

  /// §4: "A struct repository expands the same way with `let database` and a memberwise-compatible
  /// `init`."
  func testStruct() {
    assertExpansion(
      """
      @Repository(CustomerEvent.self)
      struct CustomerEventRepository {
      }
      """,
      """
      struct CustomerEventRepository {

        typealias Entity = CustomerEvent

        let database: Database

        init(database: Database) {
          self.database = database
        }
      }

      extension CustomerEventRepository: Loom.Repository {}
      """
    )
  }

  /// The declaration of `06` §4: a capability protocol in the inheritance clause. The compiler still
  /// asks for `Repository` (checked with Swift 6.4 and `-dump-macro-expansions`), so the extension of
  /// §4 is there.
  func testStatedCapabilityProtocolKeepsTheExtension() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      final class UserFileRepository: WritableIdentifiedRepository {
      }
      """,
      """
      final class UserFileRepository: WritableIdentifiedRepository {

        typealias Entity = UserFile

        let database: Database

        init(database: Database) {
          self.database = database
        }
      }

      extension UserFileRepository: Loom.Repository {}
      """
    )
  }

  /// A type that states `Repository` itself: the compiler passes no protocol to the extension role,
  /// and the macro adds the members and no extension.
  func testStatedRepositoryGetsNoExtension() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      final class UserFileRepository: Repository {
      }
      """,
      """
      final class UserFileRepository: Repository {

        typealias Entity = UserFile

        let database: Database

        init(database: Database) {
          self.database = database
        }
      }
      """,
      repository: false
    )
  }

  /// The entity is written as the argument writes it, also when it is nested.
  func testNestedEntity() {
    let expanded = expand(
      """
      @Repository(Outer.Tag.self)
      struct TagRepository {
      }
      """
    )
    assertContains(expanded, "  typealias Entity = Outer.Tag\n")
  }

  // MARK: Members the type declares (§4 rule 2)

  func testClassDeclaresLetDatabase() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      final class UserFileRepository {
        let database: Database
      }
      """,
      """
      final class UserFileRepository {
        let database: Database

        typealias Entity = UserFile

        init(database: Database) {
          self.database = database
        }
      }

      extension UserFileRepository: Loom.Repository {}
      """,
      diagnostics: [diagnostic("repository.memberDeclared", Self.databaseNote, line: 3, column: 7, severity: .note)]
    )
  }

  /// A struct may declare `database` as a `var`: the protocol asks for a getter only.
  func testStructDeclaresVarDatabase() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      struct UserFileRepository {
        var database: Database
      }
      """,
      """
      struct UserFileRepository {
        var database: Database

        typealias Entity = UserFile

        init(database: Database) {
          self.database = database
        }
      }

      extension UserFileRepository: Loom.Repository {}
      """,
      diagnostics: [diagnostic("repository.memberDeclared", Self.databaseNote, line: 3, column: 7, severity: .note)]
    )
  }

  func testDeclaresInitializer() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      final class UserFileRepository {
        init(database: Database) {
          self.database = database
        }
      }
      """,
      """
      final class UserFileRepository {
        init(database: Database) {
          self.database = database
        }

        typealias Entity = UserFile

        let database: Database
      }

      extension UserFileRepository: Loom.Repository {}
      """,
      diagnostics: [diagnostic("repository.memberDeclared", Self.initNote, line: 3, column: 3, severity: .note)]
    )
  }

  /// With both members declared the macro adds the typealias and the conformance, and one note each.
  func testDeclaresDatabaseAndInitializer() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      struct UserFileRepository {
        let database: Database
        let clock: Clock
        init(database: Database) {
          self.database = database
          self.clock = Clock()
        }
      }
      """,
      """
      struct UserFileRepository {
        let database: Database
        let clock: Clock
        init(database: Database) {
          self.database = database
          self.clock = Clock()
        }

        typealias Entity = UserFile
      }

      extension UserFileRepository: Loom.Repository {}
      """,
      diagnostics: [
        diagnostic("repository.memberDeclared", Self.databaseNote, line: 3, column: 7, severity: .note),
        diagnostic("repository.memberDeclared", Self.initNote, line: 5, column: 3, severity: .note),
      ]
    )
  }

  /// A computed `database` and one written in backticks are the type's own too.
  func testComputedAndBacktickedDatabaseCount() {
    let computed = """
      @Repository(UserFile.self)
      struct UserFileRepository {
        let container: Container
        var database: Database { container.database }
      }
      """
    let backticked = """
      @Repository(UserFile.self)
      struct UserFileRepository {
        let `database`: Database
      }
      """
    for source in [computed, backticked] {
      let expanded = expand(source, allowingDiagnostics: true)
      assertAbsent(expanded, "  let database: Database\n\n")
      assertContains(expanded, "  init(database: Database) {")
    }
  }

  /// Another initializer does not stand for `init(database:)`.
  func testOtherInitializerDoesNotCount() {
    let expanded = expand(
      """
      @Repository(UserFile.self)
      struct UserFileRepository {
        init(database: Database, clock: Clock) {
          self.database = database
        }
        init(_ database: Database) {
          self.database = database
        }
      }
      """
    )
    assertContains(expanded, "  let database: Database\n")
    assertContains(expanded, "  init(database: Database) {\n    self.database = database\n  }\n")
  }

  // MARK: Access level (§4 rule 1)

  func testPublicPropagates() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      public final class UserFileRepository {
      }
      """,
      """
      public final class UserFileRepository {

        public typealias Entity = UserFile

        public let database: Database

        public init(database: Database) {
          self.database = database
        }
      }

      extension UserFileRepository: Loom.Repository {}
      """
    )
  }

  func testPackagePropagates() {
    let expanded = expand(
      """
      @Repository(UserFile.self)
      package struct UserFileRepository {
      }
      """
    )
    assertContains(expanded, "  package typealias Entity = UserFile\n")
    assertContains(expanded, "  package let database: Database\n")
    assertContains(expanded, "  package init(database: Database) {\n")
  }

  /// "For a `private` or `fileprivate` type the members get no modifier."
  func testPrivateTypeGetsNoModifier() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      private struct UserFileRepository {
      }
      """,
      """
      private struct UserFileRepository {

        typealias Entity = UserFile

        let database: Database

        init(database: Database) {
          self.database = database
        }
      }

      extension UserFileRepository: Loom.Repository {}
      """
    )
  }

  func testFileprivateAndInternalTypesGetNoModifier() {
    for modifier in ["fileprivate ", "internal ", ""] {
      let expanded = expand(
        """
        @Repository(UserFile.self)
        \(modifier)final class UserFileRepository {
        }
        """
      )
      assertContains(expanded, "\n  typealias Entity = UserFile\n")
      assertContains(expanded, "\n  let database: Database\n")
      assertContains(expanded, "\n  init(database: Database) {\n")
    }
  }

  // MARK: Sendable (§4 rule 6)

  /// A repository with mutable state declares `@unchecked Sendable`; the macro expands it like any
  /// other and writes no `Sendable` conformance of its own.
  func testUncheckedSendableClassWithVarExpands() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      final class UserFileRepository: @unchecked Sendable {
        private var cache: [UserFile.ID: UserFile] = [:]
      }
      """,
      """
      final class UserFileRepository: @unchecked Sendable {
        private var cache: [UserFile.ID: UserFile] = [:]

        typealias Entity = UserFile

        let database: Database

        init(database: Database) {
          self.database = database
        }
      }

      extension UserFileRepository: Loom.Repository {}
      """
    )
  }

  // MARK: Diagnostics (§4 rules 3 to 5, §8)

  func testNonFinalClassIsAnError() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      class UserFileRepository {
      }
      """,
      """
      class UserFileRepository {
      }
      """,
      diagnostics: [
        diagnostic(
          "repository.notFinal",
          "@Repository requires 'final' (repositories are Sendable and must not be subclassed)",
          line: 1,
          column: 1
        )
      ]
    )
  }

  func testActorIsAnError() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      actor UserFileRepository {
      }
      """,
      """
      actor UserFileRepository {
      }
      """,
      diagnostics: [
        diagnostic(
          "repository.actor",
          "repositories must be a final class or a struct; database work already runs on DatabaseActor",
          line: 1,
          column: 1
        )
      ]
    )
  }

  func testEnumIsAnError() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      enum UserFileRepository {
      }
      """,
      """
      enum UserFileRepository {
      }
      """,
      diagnostics: [
        diagnostic(
          "repository.kind",
          "@Repository can only be applied to a final class or a struct",
          line: 1,
          column: 1
        )
      ]
    )
  }

  func testProtocolIsAnError() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      protocol UserFileRepository {
      }
      """,
      """
      protocol UserFileRepository {
      }
      """,
      diagnostics: [
        diagnostic(
          "repository.kind",
          "@Repository can only be applied to a final class or a struct",
          line: 1,
          column: 1
        )
      ]
    )
  }

  /// The kind of the declaration is reported once and alone: no note for a declared member, and
  /// nothing from the extension role.
  func testErrorIsReportedOnceAndAlone() {
    assertExpansion(
      """
      @Repository(UserFile.self)
      public class UserFileRepository {
        let database: Database
        init(database: Database) {
          self.database = database
        }
      }
      """,
      """
      public class UserFileRepository {
        let database: Database
        init(database: Database) {
          self.database = database
        }
      }
      """,
      diagnostics: [
        diagnostic(
          "repository.notFinal",
          "@Repository requires 'final' (repositories are Sendable and must not be subclassed)",
          line: 1,
          column: 1
        )
      ]
    )
  }

  /// An argument that is not `T.self` expands to nothing. The compiler rejects these spellings
  /// itself (the macro takes `T.Type`); the diagnostic is what a syntax-only expansion reports.
  func testArgumentThatIsNotATypeIsAnError() {
    for attribute in ["@Repository", "@Repository()", "@Repository(UserFile)", "@Repository(entity: UserFile.self)"] {
      assertExpansion(
        """
        \(attribute)
        struct UserFileRepository {
        }
        """,
        """
        struct UserFileRepository {
        }
        """,
        diagnostics: [
          diagnostic(
            "repository.entity",
            "@Repository takes the entity type, as in '@Repository(UserFile.self)'",
            line: 1,
            column: 1
          )
        ]
      )
    }
  }
}
