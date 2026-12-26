# 12 — Required LoomCore changes

## 1. Purpose

Loom needs a set of changes to LoomCore that cannot be made from outside the module: connection-level change hooks, authorizer-based read-region recording, SQLite extended result codes, a few pragma helpers, a change count, a public identifier quoter, a NULL probe on `StatementHandle`, a task-relative transaction-state query, a read-only open flag, service lifecycle fixes, NULL-safe comparison operators, typed `IN`, an associated type on `Bindable` that names a value type without its optionality, a script guard, a wrapper for `sqlite3_db_config`, readable error descriptions, decode-failure messages that no longer quote the stored value, and test instrumentation. This document is the change proposal: motivation, public API in LoomCore's style, implementation notes with insertion points, tests, PR sequence, and documentation updates.

Almost everything is additive and ships as LoomCore 1.1.0. Six items change what existing code observes and are called out in §6.9 rule 43: `close()` now shuts services down, `expr == nil` now renders `IS NULL` instead of evaluating to a Swift `false`, `execScript` rejects a transaction-ending statement before running it instead of after, `LoomError` describes itself with its message, six decode-failure messages no longer quote the stored value, and `ForeignKeyInfo.to` becomes optional. Two of them can stop code that was correct from compiling: the last one, which ordinary code meets, and one corner of the second, the comparison with `nil` of an optional nested three or more levels deep (`Int???`) outside a `Bool` context (§3.12, §6.9 rule 45). Three further changes are visible only to code that uses `directAccess` or issues raw pragmas; rule 43 lists them separately. If the recommended §3.16 ships, one more is visible to ordinary code: a task that is already cancelled no longer enters a transaction body (rule 43).

All paths are relative to `/Users/liliomk/git/kliliom/LoomCore/Sources/LoomCore/`. Line numbers refer to LoomCore `main` at `4ff7218`.

## 2. Requirements

1. MUST: existing public signatures and documented guarantees (gate, cancellation, savepoint nesting, service hook ordering) are unchanged, with the exceptions listed in §6.9.
2. MUST: hook callbacks run synchronously on `DatabaseActor` inside the SQLite call that triggers them, never re-enter the database, never take locks, and never throw.
3. MUST: the hooks and the authorizer are installed only while a registered service class opts in (`usesChangeTracking`), so databases whose services do not opt in keep today's behaviour and cost. A service that exists today does not opt in.
4. MUST: with the authorizer installed, every statement keeps its meaning. In particular `DROP TABLE`, `DROP VIEW` and table rebuilds work; only the truncate optimisation of `DELETE` is disabled.
5. MUST: no hook can fire with a dangling context, including during `sqlite3_close_v2` and after the `Database` object is deallocated.
6. MUST: region recording is task-scoped like `cached {}` and does not change the SQL executed.
7. MUST: `LoomError.sqlite` keeps returning the primary code; extended codes are a new accessor and do not require `sqlite3_extended_result_codes`.
8. MUST: `isInTransaction` answers for the calling task, not for the database as a whole, and is `true` for every task inside the scope, including a child task whose sibling holds a nested scope.
9. MUST: every path that closes the connection, including the failed-rollback path, shuts registered services down first.
10. MUST: a pragma helper never throws for a schema SQLite accepts. `foreignKeyList` in particular returns a row for `REFERENCES parent` written without a column list.
11. SHOULD: each item has its own PR with tests in LoomCore's Swift Testing style.
12. MUST: no message LoomCore composes holds a value read from a column or bound to a parameter (§3.20, §6.10 rule 50). Loom's promise about error texts (`11` requirement 7) rests on it.
13. MUST: the `nil` operators of §3.12 leave plain Swift optionals alone. In a module that imports LoomCore, a comparison with `nil` of an optional of one level (`user.name != nil`) or of two (`cache[key] != nil` for a `[String: Int?]`) compiles in every context and has the type `Bool`. The case this does not reach, an optional nested three or more levels deep outside a `Bool` context, is stated in §3.12 and listed in §6.9 rule 43.
14. MUST: every PR leaves each step of LoomCore's CI passing: `.bin/lint`, `swift build --build-tests -Xswiftc -warnings-as-errors`, `swift test`, `.bin/doc-check` and the DocC build. A PR that needs a change to one of these scripts, a new script or a new CI step carries it (§12).
15. MUST: the test instrumentation reports every statement LoomCore steps, the transaction statements it issues itself included, and does not count those among the statements prepared for the caller (§3.15, §6.7 rule 38).

## 3. Public API

### 3.1 Connection hooks (`Database+Service.swift`, new `Database+Hooks.swift`)

```swift
extension Database {
  /// One row insert, update, or delete reported by SQLite's update hook.
  public struct RowChange: Sendable, Hashable {
    public enum Operation: Sendable, Hashable { case insert, update, delete }
    public let operation: Operation
    /// Database name as SQLite reports it (`"main"`, `"temp"`, or an attached schema).
    public let database: String
    /// Unquoted table name.
    public let table: String
    /// Rowid of the affected row; for an update, the rowid after the update.
    public let rowID: Int64
  }
}

// Additions to the body of `Database.Service`. They are declared in the class, not in an
// extension: members declared in extensions cannot be overridden.
extension Database {
  open class Service {
    /// Whether this service class needs the connection hooks and the authorizer.
    ///
    /// While at least one registered service class returns `true`, LoomCore installs SQLite's
    /// update, commit and rollback hooks and an authorizer on the connection. The authorizer
    /// disables the truncate optimisation, so `DELETE FROM t` without `WHERE` deletes row by row.
    /// The default is `false`: a service that does not override this costs nothing new.
    open class var usesChangeTracking: Bool { false }

    /// Invoked for every row insert, update or delete on this connection, including autocommit
    /// statements, inside the statement that made the change. Runs on `DatabaseActor`.
    ///
    /// Not invoked for `WITHOUT ROWID` tables, `sqlite_sequence`, or a row removed because a
    /// conflict was resolved with `REPLACE` (`INSERT OR REPLACE`, `REPLACE INTO`,
    /// `UPDATE OR REPLACE`, or a constraint declared `ON CONFLICT REPLACE`); the row that
    /// replaces it is reported. Rows of a dropped table are not reported either, except in the
    /// two cases of §6.2 rule 16. A write to a
    /// virtual table is reported under the names of its shadow tables (`ft_content`,
    /// `ft_data`, …), never under the virtual table's own name. Do not issue statements from
    /// this callback. Called only while change tracking is installed.
    open func rowDidChange(_ change: Database.RowChange) {}

    /// Invoked when a physical transaction — explicit or autocommit — starts to commit.
    ///
    /// SQLite calls its commit hook before the commit is durable. If the commit then fails,
    /// ``connectionDidRollback()`` follows. For explicit transactions ``transactionDidCommit()``
    /// fires after the commit succeeded. Do not issue statements from this callback.
    open func connectionWillCommit() {}

    /// Invoked when a physical transaction is rolled back, whether explicitly, by an error, by
    /// cancellation, or by SQLite itself. Fires before ``transactionDidRollback()``.
    open func connectionDidRollback() {}

    /// Invoked after a nested ``Database/transaction(kind:_:)`` opened a `SAVEPOINT`. `depth` is 2
    /// for the first savepoint under the outermost transaction and grows by one per level.
    open func savepointDidBegin(depth: Int) {}

    /// Invoked after `RELEASE SAVEPOINT` for the scope at `depth`.
    open func savepointDidRelease(depth: Int) {}

    /// Invoked after `ROLLBACK TO SAVEPOINT` for the scope at `depth`.
    open func savepointDidRollback(depth: Int) {}
  }
}

extension Database {
  /// `true` while the hooks and the authorizer are installed on this connection.
  public var isChangeTrackingInstalled: Bool { get }
}
```

The three savepoint callbacks fire for every service regardless of `usesChangeTracking`; they are plain Swift calls from `runSavepoint`.

### 3.2 Read-region recording (new `Database+Region.swift`)

```swift
/// The tables, and where known the columns, a set of statements read.
public struct DatabaseRegion: Sendable, Hashable {
  /// Unquoted table or view name → unquoted column names. An empty set means the whole table
  /// (SQLite reports an empty column name for `COUNT(*)` and similar). A view that SQLite
  /// flattens into the statement reading it enters the region in this form (§6.3 rule 19).
  public var tables: [String: Set<String>]
  public init(tables: [String: Set<String>] = [:])
  public var isEmpty: Bool { get }
  /// Adds `other`. For a table present in both, the result is the union of the column sets,
  /// unless either set is empty: "whole table" absorbs any column set, so the result is the
  /// empty set. A plain `Set.union` would turn "whole table" into "these columns".
  public mutating func formUnion(_ other: DatabaseRegion)
  /// `true` when `change.table` is a key of `tables`. Columns are not consulted. Names are
  /// compared with `==`; SQLite does not report one table in one spelling everywhere
  /// (§6.3 rule 19), so a caller that built the region from statements written in another
  /// case than the schema puts the names into the schema's spelling first.
  public func intersects(_ change: Database.RowChange) -> Bool
}

extension Database {
  /// Runs `body` while collecting the read region of every statement prepared or re-prepared on
  /// this database inside it, including statements served from the statement cache.
  ///
  /// Scopes nest. An inner scope reports the region of the statements run inside it, and those
  /// reads are also part of the region of every enclosing scope (§6.3 rule 23). The region is
  /// derived from SQLite's authorizer at prepare time, so it reflects what the statement *can*
  /// read, not what a particular execution touched.
  ///
  /// - Throws: ``LoomCoreErrorCode/unexpectedState`` when change tracking is not installed
  ///   (no registered service class returns `true` from `usesChangeTracking`). An empty region
  ///   would be indistinguishable from "reads nothing", so the call fails instead.
  public func recordingReadRegion<T>(
    _ body: @DatabaseActor () async throws -> T
  ) async throws -> (T, DatabaseRegion)
}
```

### 3.3 Extended result codes (`Utilities/SQLiteResultCode.swift`, `Utilities/LoomError.swift`, `Utilities/Check.swift`)

```swift
/// SQLite extended result codes (`sqlite3_extended_errcode`), as a struct like ``SQLiteResultCode``.
public struct SQLiteExtendedResultCode: RawRepresentable, Hashable, Sendable, CustomDebugStringConvertible {
  public let rawValue: Int32
  public init(rawValue: Int32)

  /// The primary code (`rawValue & 0xFF`).
  public var primary: SQLiteResultCode { get }

  public static let constraintCheck = Self(rawValue: 275)          // SQLITE_CONSTRAINT_CHECK
  public static let constraintCommitHook = Self(rawValue: 531)
  public static let constraintDatatype = Self(rawValue: 3091)
  public static let constraintForeignKey = Self(rawValue: 787)
  public static let constraintFunction = Self(rawValue: 1043)
  public static let constraintNotNull = Self(rawValue: 1299)
  public static let constraintPinned = Self(rawValue: 2835)
  public static let constraintPrimaryKey = Self(rawValue: 1555)
  public static let constraintRowID = Self(rawValue: 2579)
  public static let constraintTrigger = Self(rawValue: 1811)
  public static let constraintUnique = Self(rawValue: 2067)
  public static let constraintVTab = Self(rawValue: 2323)
  public static let busyRecovery = Self(rawValue: 261)
  public static let busySnapshot = Self(rawValue: 517)
  public static let busyTimeout = Self(rawValue: 773)
  public static let lockedSharedCache = Self(rawValue: 262)
  public static let readOnlyRecovery = Self(rawValue: 264)
  public static let readOnlyCantLock = Self(rawValue: 520)
  public static let readOnlyRollback = Self(rawValue: 776)
  public static let readOnlyDBMoved = Self(rawValue: 1032)
  public static let readOnlyDirectory = Self(rawValue: 1544)
  public static let ioErrorRead = Self(rawValue: 266)
  // … the remaining IOERR_* codes as SQLite defines them
}

extension LoomError {
  /// The extended SQLite result code, when the error came from a SQLite call that had a
  /// connection to ask. `nil` for core errors and for bind-time failures raised without a
  /// connection pointer. Not part of `==` or `hash(into:)`.
  public var sqliteExtended: SQLiteExtendedResultCode? { get }
}
```

### 3.4 Pragma helpers (`Database+Pragmas.swift`)

```swift
extension Database {
  /// `PRAGMA user_version`. Loom's migrator mirrors the number of applied migrations here.
  public func getUserVersion() async throws -> Int32
  public func setUserVersion(_ version: Int32) async throws

  /// `PRAGMA data_version`. Changes when another connection commits; constant for this
  /// connection's own commits.
  public func getDataVersion() async throws -> Int64

  /// One row of `PRAGMA foreign_key_check`.
  public struct ForeignKeyCheckRow: Sendable, Hashable {
    public let table: String
    /// `nil` for `WITHOUT ROWID` tables.
    public let rowID: Int64?
    public let parent: String
    public let foreignKeyID: Int32
  }
  /// `PRAGMA foreign_key_check` for one table, or every table when `table` is `nil`. The table
  /// name is bound as a value through the table-valued form of the pragma. The rows come in
  /// the order SQLite reports them; the order of rows from different tables is not specified.
  public func foreignKeyCheck(_ table: String? = nil) async throws -> [ForeignKeyCheckRow]

  /// `PRAGMA legacy_alter_table`. While it is on, `ALTER TABLE … RENAME` does not rewrite
  /// references to the table in the bodies of triggers and views, and with `foreign_keys` off
  /// it does not rewrite `REFERENCES` clauses of other tables either. Apple's SQLite build
  /// turns it on by default; the SQLite documentation describes the behaviour with it off.
  /// The value can be changed inside a transaction and takes effect for the next statement.
  /// Setting it expires every prepared statement of the connection (§6.10 rule 46).
  public func getLegacyAlterTable() async throws -> Bool
  public func setLegacyAlterTable(_ enabled: Bool) async throws
}

extension Database.ForeignKeyInfo {
  /// Column name in the referenced table, or `nil` when the constraint was written without a
  /// parent column list (`REFERENCES parent`), which means the parent's primary key.
  /// Changed from `String` (§6.9).
  public let to: String?
}
```

`ForeignKeyInfo.to` is shown as an extension member for brevity; it is the existing stored property of the struct at `Database+Pragmas.swift:859` with a new type.

### 3.5 Change count (`Database+Exec.swift`)

```swift
extension Database {
  /// Executes `statement` like ``exec(_:)`` and returns `sqlite3_changes64()` for it.
  ///
  /// The count is read in the same synchronous stretch as the statement, so it is not affected
  /// by other tasks' writes. It is meaningful for `INSERT`, `UPDATE` and `DELETE` only: SQLite
  /// does not reset the counter for any other statement, so after a `SELECT`, a `PRAGMA` or
  /// DDL the result is the count of the last data-changing statement on the connection. Rows
  /// changed by triggers and by foreign-key actions are not counted.
  @discardableResult
  public func execReturningChangeCount(_ statement: SQLStatement) async throws -> Int
}
```

### 3.6 Identifier quoting (`Utilities/QuoteEscaping.swift`)

```swift
/// Renders `name` as a double-quoted SQL identifier, doubling embedded `"` characters.
/// The same algorithm `ColumnExpression` and `FTS5Table` use.
public func quotedSQLIdentifier(_ name: String) -> String
```

### 3.7 NULL probe (`Database/Database+Prepare.swift`)

```swift
extension StatementHandle {
  /// Whether the column at 0-based `index` of the current row is `NULL`.
  @DatabaseActor
  public func isNull(at index: Int32) -> Bool
}
```

### 3.8 Transaction state (`Database/Database.swift`)

```swift
extension Database {
  /// `true` when the calling task is inside a ``transaction(kind:_:)`` scope of this database,
  /// at any nesting depth.
  ///
  /// A child task of the scope is inside it too, also while a sibling child holds a nested
  /// scope; its operations then wait at the gate for that nested scope, but they are still
  /// part of the outer transaction. A transaction held by an unrelated task does not make
  /// this `true`; operations of the calling task wait for it at the gate as usual.
  ///
  /// An unstructured `Task {}` created inside the scope copies the scope's task-locals, so it
  /// reads `true` for as long as the scope is open, although the scope does not wait for it.
  /// Its statements run inside the transaction until then. `Task.detached` copies nothing and
  /// reads `false` (§6.5 rule 30).
  public var isInTransaction: Bool { get }
}
```

### 3.9 Read-only open (`Database+Open.swift`)

```swift
extension Database {
  /// With `readOnly: true`, opens `url` with `SQLITE_OPEN_READONLY`; writes fail with
  /// ``SQLiteResultCode/readOnly``. With `readOnly: false` it is `open(url:)`.
  public static func open(url: URL, readOnly: Bool, statementCacheCapacity: Int = 128) throws -> Database

  /// Whether the main database of this connection is read-only (`sqlite3_db_readonly`). `true`
  /// for a connection opened with `readOnly: true` and for a read-write open that SQLite
  /// downgraded because the file is write-protected.
  ///
  /// - Throws: ``LoomCoreErrorCode/databaseClosed`` after `close()`.
  public var isReadOnly: Bool { get throws }
}
```

### 3.10 Service lifecycle (`Database+Service.swift`, `Database.swift`)

```swift
extension Database {
  /// Returns the registered service of `type`, or `nil`. Unlike ``getService(_:)`` this never
  /// creates one, so it is safe to call from code that must not register a service as a side
  /// effect (accessors, `deinit` paths, a closed database).
  public func service<T: Service>(_ type: T.Type) -> T?
}
```

`close()` calls `shutdown()` on every registered service, in unspecified order, and empties the registry before it closes the handle. The failed-rollback path, which closes the connection on its own, does the same (§6.5).

### 3.11 Actor assertion (`Database/DatabaseActor.swift`)

```swift
extension DatabaseActor {
  /// Runs `operation` as `@DatabaseActor`-isolated code from a synchronous context that is
  /// already executing on the actor, trapping if it is not. The global-actor counterpart of
  /// `MainActor.assumeIsolated`.
  public static func assumeIsolated<T: Sendable>(
    _ operation: @DatabaseActor () throws -> T,
    file: StaticString = #fileID,
    line: UInt = #line
  ) rethrows -> T
}
```

### 3.12 NULL comparison (`Expressions/Expression+Null.swift`)

```swift
/// The type of a bare `nil` literal in a comparison with an expression.
public struct SQLNull: ExpressibleByNilLiteral, Sendable {
  public init(nilLiteral: ()) {}
}

extension Expression {
  /// `expr == nil` renders `(expr IS NULL)`.
  public static func == (lhs: Self, rhs: SQLNull) -> UnaryOperation<Self, Bool>
  /// `expr != nil` renders `(expr IS NOT NULL)`.
  public static func != (lhs: Self, rhs: SQLNull) -> UnaryOperation<Self, Bool>
  public static func == (lhs: SQLNull, rhs: Self) -> UnaryOperation<Self, Bool>
  public static func != (lhs: SQLNull, rhs: Self) -> UnaryOperation<Self, Bool>
}

/// Plain Swift optionals keep Swift's own `== nil`. `Optional` is an `Expression` when its
/// wrapped type is `Bindable`, so without these the operators above also apply to
/// `user.name != nil` and make it ambiguous. They are more specific than both candidates.
extension Optional where Wrapped: Bindable {
  public static func == (lhs: Wrapped?, rhs: _OptionalNilComparisonType) -> Bool
  public static func != (lhs: Wrapped?, rhs: _OptionalNilComparisonType) -> Bool
  public static func == (lhs: _OptionalNilComparisonType, rhs: Wrapped?) -> Bool
  public static func != (lhs: _OptionalNilComparisonType, rhs: Wrapped?) -> Bool
}

/// The same four for an optional of an optional, such as `cache[key]` for a `[String: Int?]`
/// and `values.first` for a `[Int?]`. The type checker does not try the overloads above for
/// such an operand, so it gets declarations of its own.
extension Optional where Wrapped: Bindable {
  public static func == (lhs: Wrapped??, rhs: _OptionalNilComparisonType) -> Bool
  public static func != (lhs: Wrapped??, rhs: _OptionalNilComparisonType) -> Bool
  public static func == (lhs: _OptionalNilComparisonType, rhs: Wrapped??) -> Bool
  public static func != (lhs: _OptionalNilComparisonType, rhs: Wrapped??) -> Bool
}
```

The eight `Optional` overloads are part of the item. `Optional` conforms to `Expression` when its wrapped type is `Bindable` (`Bindable/Bindable+Optional.swift:16`), so the operators on `Expression` are candidates for every comparison of such an optional with `nil` in a module that imports LoomCore. Each of the eight compares the outermost optional with `nil`, as Swift's own operator does: `Optional<Int?>.some(nil) != nil` is `true`. Measured on Swift 6.4.2 with this section added to LoomCore 1.0.1:

- Without the `Optional` overloads, `let hasAge = r.age != nil` for `r.age: Int?` fails with "ambiguous use of operator '!='"; the candidates are `Swift.Equatable.!=` and `LoomCore.Expression.!=`. The same holds in a `map` closure, in `print`, in a tuple, in a dictionary literal and as the subject of a `switch`, which like `let` give the comparison no `Bool` context. Where the context demands a `Bool` (`if`, `guard`, `-> Bool`, `filter`) the comparison compiles, and so does `==` on an `Equatable` wrapped type, which is why LoomCore's own tests do not notice. For a `Bindable` type that is not `Equatable`, `x == nil` and `x != nil` without a `Bool` context compile and are a `UnaryOperation` instead of a `Bool`.
- With the first four, for an optional of one level: a 43-case matrix of plain-optional comparisons (`Int?`, `String?`, `UUID?`, `Date?`, `Data?`, `Bool?`, `Double?`, optional arrays and dictionaries; in `let`, closures, `print`, string interpolation, tuples, array and dictionary literals, `assert`), the same comparisons for a `Bindable` type that is not `Equatable`, and Swift Testing's `#expect(r.age != nil)` compile and are `Bool`. `ColumnExpression<Int?>("age") == nil`, `!= nil`, `nil == column` and the same on a non-optional column are `UnaryOperation<…, Bool>`; `(age == nil) && (n > 3)` is a `BinaryOperation`; `column == optionalValue` still binds the value; LoomCore's 625 tests pass.
- The first four do not reach an optional of an optional, which is what `first` returns for a `[Int?]` and what the subscript returns for a `[String: Int?]`. With them alone, `let has = x != nil` for `x: Int??` stays ambiguous, and for a wrapped type that is not `Equatable` the comparison stays a `UnaryOperation`. The cause is in the type checker, not in the declarations: a function with the parameter list of the first four accepts an `Int??` with `Wrapped` bound to `Int?`, but for an operand that is an optional of an optional the solver's trace (`-debug-constraints`, on a reduction of these declarations) shows `Equatable.!=` and `Expression.!=` as the only choices it attempts. The second four are therefore declared over `Wrapped??`. With all eight, `x == nil`, `x != nil`, `nil == x` and `nil != x` are `Bool` for `Int??`, `UUID??`, `String??`, `Date??`, `Data??`, `Bool??`, `Double??`, the `first` of a `[Int?]`, the subscript of a `[String: Int?]` and the optional of an optional of a `Bindable` type that is not `Equatable`: in `let`, a `map` closure, `print`, string interpolation, a tuple, an array literal, a dictionary literal, the subject of a `switch` and `#expect`, and wherever a `Bool` is demanded. The 43-case matrix and the comparisons of expressions keep their results, and LoomCore's 625 tests pass.
- Three or more levels are not covered. For `x: Int???`, which is what `first` returns for a `[Int??]`, `x == nil` and `nil == x` are `Bool`, also without a `Bool` context, and `x != nil` compiles and is a `Bool` wherever the context demands one: in `if` and `guard`, with a type annotation (`let has: Bool = x != nil`), with `as Bool`, and as an operand of `&&`. Without such a context (`let has = x != nil`, `print(x != nil)`, an element of a tuple) `x != nil` and `nil != x` fail with "ambiguous use of operator '!='". For a wrapped type that is `Bindable` and not `Equatable`, `x == nil` and `x != nil` on such an optional are a `UnaryOperation` outside a `Bool` context and a `Bool` inside one. For `Int????` the same was measured for `==` and `!=` in `let`. Each further level would take four more overloads. Rule 43 lists the case.
- One comparison of a plain value has a new type. A non-optional `Bindable` value compared with `nil` outside a `Bool` context (`let b = count == nil` for `count: Int`) is the expression `count IS NULL`, a `UnaryOperation<Int, Bool>`. Without LoomCore the compiler accepts that comparison with the warning "comparing non-optional value of type 'Int' to 'nil' always returns false".

`_OptionalNilComparisonType` is the standard library's own parameter type for `Optional == nil`; it is underscored, public and part of the stable ABI. The matrix was run on Swift 6.4.2 only. LoomCore's CI toolchain (Xcode 26.4.1) was not available, and overload ranking is the compiler's, so the matrix is a test of PR 9 and has to pass there (§11 `NullComparisonTests`). The alternative designs are open question 12.

### 3.13 Typed `IN`, `LIKE` on optional text (`Expressions/InExpression.swift`, `Expressions/Expression+Like.swift`)

```swift
extension Expression where ExpressionValue: Bindable {
  /// `IN` over values of the expression's own value type.
  public func `in`(array: [ExpressionValue]) -> InExpression<ExpressionValue>
  public func notIn(array: [ExpressionValue]) -> InExpression<ExpressionValue>
  public func `in`(values: ExpressionValue...) -> InExpression<ExpressionValue>
  public func notIn(values: ExpressionValue...) -> InExpression<ExpressionValue>
  public func `in`(subquery: any Expression<ExpressionValue>) -> InExpression<ExpressionValue>
  public func notIn(subquery: any Expression<ExpressionValue>) -> InExpression<ExpressionValue>
  /// `IN` for a non-optional expression against a subquery of the optional of its value type.
  public func `in`(subquery: any Expression<ExpressionValue?>) -> InExpression<ExpressionValue?>
  public func notIn(subquery: any Expression<ExpressionValue?>) -> InExpression<ExpressionValue?>
}

extension Expression {
  /// `IN` for an optional-valued expression against non-optional values or a subquery of them.
  public func `in`<Wrapped: Bindable>(array: [Wrapped]) -> InExpression<Wrapped> where ExpressionValue == Wrapped?
  public func notIn<Wrapped: Bindable>(array: [Wrapped]) -> InExpression<Wrapped> where ExpressionValue == Wrapped?
  public func `in`<Wrapped: Bindable>(values: Wrapped...) -> InExpression<Wrapped> where ExpressionValue == Wrapped?
  public func notIn<Wrapped: Bindable>(values: Wrapped...) -> InExpression<Wrapped> where ExpressionValue == Wrapped?
  public func `in`<Wrapped: Bindable>(subquery: any Expression<Wrapped>) -> InExpression<Wrapped> where ExpressionValue == Wrapped?
  public func notIn<Wrapped: Bindable>(subquery: any Expression<Wrapped>) -> InExpression<Wrapped> where ExpressionValue == Wrapped?
}

extension Expression where ExpressionValue == String? {
  /// `LIKE` on a nullable text expression. `NULL LIKE x` is NULL, so NULL rows do not match.
  public func like<R: Expression>(_ pattern: R, escape: Character? = nil) -> LikeExpression<…>
    where R.ExpressionValue == String
  public func notLike<R: Expression>(_ pattern: R, escape: Character? = nil) -> LikeExpression<…>
    where R.ExpressionValue == String
}
```

The existing unconstrained `in<T>(array:)`, `notIn<T>(array:)`, `in<T>(values:)`, `notIn<T>(values:)`, `in<T>(subquery:)` and `notIn<T>(subquery:)` stay and gain `@available(*, deprecated, message: "the element type does not match the expression's value type")`. `LikeExpression`'s constraint `Left.ExpressionValue == String` is relaxed so the left operand may be `String` or `String?`; the ellipsis above stands for whichever spelling the relaxed type takes. With §3.21 in the same PR the constraint `Left.ExpressionValue: Bindable, Left.ExpressionValue.NonNull == String` does it (built on a copy: existing uses of `LikeExpression<ColumnExpression<String>, String>` and the 625 tests compile unchanged).

Which overload a call resolves to, measured on Swift 6.4.2 with the declarations above; `non` is an `Expression<Int>`, `opt` an `Expression<Int?>`, and `notIn` resolves like `in`:

| Call | Resolves to | Type |
|---|---|---|
| `non.in(values: 1, 2)`, `non.in(array: ids)`, `non.in(subquery:)` with an `Expression<Int>` | the overloads over `ExpressionValue` | `InExpression<Int>` |
| `non.in(subquery:)` with an `Expression<Int?>` | the `ExpressionValue?` subquery overload | `InExpression<Int?>` |
| `opt.in(values: 1, 2)`, `opt.in(array: [1, 2])`, `opt.in(subquery:)` with an `Expression<Int>` | the `Wrapped` overloads | `InExpression<Int>` |
| `opt.in(values: 1, nil)`, `opt.in(array: [1, nil])`, `opt.in(subquery:)` with an `Expression<Int?>` | the overloads over `ExpressionValue` | `InExpression<Int?>` |
| `text.in(array: [1, 2])` for an `Expression<String>`, an element type unrelated to the value type | a deprecated unconstrained overload, with its warning | `InExpression<Int>` |

Each pair of optional and non-optional operands needs a declaration of its own. Swift ranks an unconstrained generic overload that needs no conversion above a typed one that needs a value-to-optional conversion, so with the `Wrapped` variant declared for `array:` alone, `opt.in(values: 1, 2)`, `opt.in(subquery:)` with a non-optional subquery and `non.in(subquery:)` with an optional one resolve to the deprecated overloads and warn although nothing is mismatched (measured). Under `-warnings-as-errors` that warning fails a build.

### 3.14 Script guard (`Database+Exec.swift`)

No new API. `execScript(_:)` called inside a `transaction {}` scope rejects `COMMIT`, `END` and `ROLLBACK` (not `ROLLBACK TO`) at prepare time, before the statement runs, with the existing ``LoomCoreErrorCode/invalidScript`` (§6.6).

### 3.15 Statement statistics and trace (`Database/DatabaseHandle.swift`, `Database+Prepare.swift`)

```swift
extension Database {
  /// Counters of the statement cache since the database was opened or the counters were reset.
  public struct StatementStatistics: Sendable, Hashable {
    /// Statements compiled for the caller: one for each `sqlite3_prepare_v3` call that produced
    /// a statement from SQL passed to `exec`, `execReturningChangeCount`, `query` or
    /// `execScript`, cached or not. The transaction statements LoomCore issues itself are not
    /// counted, and neither is a re-prepare SQLite performs on its own (§6.7 rule 38).
    public var prepares: Int
    /// Statements served from the statement cache.
    public var cacheHits: Int
    /// Cached statements finalized to make room.
    public var cacheEvictions: Int
  }
  public var statementStatistics: StatementStatistics { get }
  public func resetStatementStatistics()

  /// Runs `body` and returns the SQL text of every statement stepped on this database inside
  /// it, in execution order: the statements passed to `exec`, `execReturningChangeCount`,
  /// `query` and `execScript`, and the transaction statements LoomCore issues itself
  /// (`BEGIN IMMEDIATE TRANSACTION`, `SAVEPOINT <name>`, `COMMIT TRANSACTION`, …; §6.7
  /// rule 38). A statement is recorded when it is stepped, so one whose step fails is in the
  /// list and one that fails to prepare is not. Text only, never bound values. Test support.
  ///
  /// By default the scope sees the calling task and the tasks that inherit its task-locals
  /// (child tasks, and unstructured `Task {}`s created inside `body`); a detached task is
  /// not seen. With `allTasks: true` it sees every statement stepped on this database by any
  /// task while `body` runs. One `allTasks` scope can be open on a database at a time; opening
  /// a second one while the first runs is a precondition failure.
  @_spi(Testing)
  public func recordingExecutedSQL<T>(
    allTasks: Bool = false,
    _ body: @DatabaseActor () async throws -> T
  ) async rethrows -> (T, [String])
}
```

Consumers assert on both: Loom's test plans list the statements of a write or a fetch with its `BEGIN` and `COMMIT`, and read `prepares` to show that repeated work is served from the cache. The two therefore treat the transaction statements differently: they are recorded, and they are not counted (rule 38). `allTasks: true` is for work that runs in tasks the caller did not create, such as an observation's refetch, a live refresh pass or a polling tick in Loom (`07`, `08`, `10`).

### 3.16 Cancellable busy wait (recommended, `Database+Pragmas.swift`, `Interruptor.swift`)

No new API. `setBusyTimeout(milliseconds:)` installs a LoomCore busy handler (`sqlite3_busy_handler`) instead of running `PRAGMA busy_timeout`, and the handler gives up early when the task that owns the running operation is cancelled or `interrupt()` was called. `getBusyTimeout()` returns the value LoomCore stored (§6.8). The same PR puts `BEGIN` under the cancellation handler and extends what `withInterruptOnCancellation` maps to `CancellationError` (§6.8 rule 40); a task that is already cancelled then no longer enters a transaction body (§6.9 rule 43). Independent of this item, the documentation claim at `Database+Pragmas.swift:383–385` ("`interrupt()` (and thus task cancellation) aborts a busy wait") is wrong today and MUST be corrected in the same release.

### 3.17 Unambiguous protocol name (optional, `Expressions/Expression.swift`)

```swift
/// `Expression` under a name that does not collide with `Foundation.Expression`.
public typealias SQLExpression = Expression
```

Foundation declares a struct named `Expression` (macOS 15, iOS 18). In a file that imports both modules the bare name is ambiguous for type lookup, even when the deployment target is older. `some SQLExpression<Bool>` and `any SQLExpression<Int>` work through the alias.

### 3.18 Connection configuration (new C target `LoomCoreShims`, new `Database+Configuration.swift`)

```swift
extension Database {
  /// Whether SQLite reads a double-quoted token that matches no identifier as a string literal.
  ///
  /// SQLite's default, and the default of Apple's build, is `true` for both: `"nmae"` in
  /// `UPDATE t SET x = lower("nmae")` then silently means the text `'nmae'`. With `false` the
  /// statement fails to prepare with `no such column`. `dml` covers `SELECT`,
  /// `INSERT`, `UPDATE` and `DELETE`; `ddl` covers `CREATE TABLE` (checks and generated columns;
  /// a bare `DEFAULT "x"` stays a text constant under either setting) and `CREATE INDEX`. SQLite does not resolve a view's body at `CREATE VIEW`; a
  /// view is checked under the `dml` flag when a statement reads it.
  public func getDoubleQuotedStringLiterals() async throws -> (dml: Bool, ddl: Bool)

  /// Sets both flags (`SQLITE_DBCONFIG_DQS_DML`, `SQLITE_DBCONFIG_DQS_DDL`). Changing a flag
  /// expires every prepared statement of the connection: each is compiled again under the new
  /// setting at its next step, and one that relied on a double-quoted string literal fails
  /// there with `no such column`. Set the flags right after `open`.
  public func setDoubleQuotedStringLiterals(dml: Bool, ddl: Bool) async throws
}
```

`sqlite3_db_config` is a variadic C function, which Swift cannot import. The package therefore gains one internal C target, `LoomCoreShims`, that `LoomCore` depends on. It is not a product. Its whole content:

```c
// Sources/LoomCoreShims/include/LoomCoreShims.h
#include <sqlite3.h>
/// Calls `sqlite3_db_config` for an option whose arguments are `(int value, int *result)`.
/// A negative `value` reads the option without changing it.
int loomcore_db_config_bool(sqlite3 *db, int op, int value, int *result);

// Sources/LoomCoreShims/shims.c
#include "LoomCoreShims.h"
int loomcore_db_config_bool(sqlite3 *db, int op, int value, int *result) {
  return sqlite3_db_config(db, op, value, result);
}
```

```
// Sources/LoomCoreShims/include/module.modulemap
module LoomCoreShims {
  header "LoomCoreShims.h"
  export *
}
```

```swift
// Package.swift
.target(name: "LoomCoreShims", linkerSettings: [.linkedLibrary("sqlite3")]),
.target(name: "LoomCore", dependencies: ["LoomCoreShims"], …),
```

The module map is written by hand and not left to SwiftPM, because `.bin/doc-check` compiles the documentation snippets outside the package build: it runs `swiftc -typecheck -I <modules>` over each of them (`.bin/doc-check.swift:79–84`). `LoomCore.swiftmodule` records its dependency on `LoomCoreShims`, and a compiler that is given the Swift module directory alone fails every snippet with `missing required module 'LoomCoreShims'`. The PR therefore adds one more pair, `"-I", "Sources/LoomCoreShims/include"`, to the arguments of that script; with the module map in that directory the compiler finds the C module, whichever build system produced the Swift module.

Measured on Swift 6.4.2 with the target added to LoomCore 1.0.1. With the target as SwiftPM generates its module map, `.bin/doc-check` reports 318 failures across the tutorial steps and snippets. The include path without the hand-written module map fails the same way, and so does `internal import LoomCoreShims`. `@_implementationOnly import` fails the CI build, where `-warnings-as-errors` turns its warning into an error. With the module map and the include path `.bin/doc-check` reports `OK (22 tutorial steps, 297 snippets, 89 llms.txt paths)`, the package builds with `-warnings-as-errors`, and DocC generation succeeds.

### 3.19 Error descriptions (`Utilities/LoomError.swift`)

```swift
extension LoomError: CustomStringConvertible, LocalizedError {
  /// The code followed by the message, for example
  /// `SQLITE_CONSTRAINT_UNIQUE: UNIQUE constraint failed: user.email`. A SQLite code prints
  /// its extended name when one was captured (§6.4 rule 27), a core code the name of its
  /// constant (`typeMappingFailed: Column at index 2 has storage class TEXT, cannot return Int.`).
  public var description: String { get }

  /// ``message``. Without this conformance `localizedDescription` is Foundation's generic
  /// "The operation couldn’t be completed. (LoomCore.LoomError error 1.)", which drops the
  /// one thing a log line needs.
  public var errorDescription: String? { get }
}

extension LoomCoreErrorCode: CustomDebugStringConvertible {
  /// The name of the matching static constant (`unexpectedState`, `databaseClosed`, …), or
  /// `LoomCoreErrorCode(<rawValue>)` for a value that has none.
  public var debugDescription: String { get }
}
```

`LoomCoreErrorCode` is a raw-value struct with static constants (`Utilities/LoomCoreErrorCode.swift:24–65`) and prints as `LoomCoreErrorCode(rawValue: 8)` today. `SQLiteResultCode` already has such a table (`Utilities/SQLiteResultCode.swift:92`).

### 3.20 Decode-failure messages (`Bindable/`)

No new API. Six `typeMappingFailed` messages quote the value they could not convert. They keep their code and lose the value:

| Site | Today | 1.1.0 |
|---|---|---|
| `Bindable+UUID.swift:24` | `Column at index 0 holds "<text>", which is not a UUID string, cannot return UUID.` | `Column at index 0 holds text that is not a UUID string, cannot return UUID.` |
| `Bindable+TextDate.swift:53` | `Column at index 0 holds "<text>", which is not a recognized datetime, cannot return TextDate.` | `Column at index 0 holds text that is not a recognized datetime, cannot return TextDate.` |
| `Bindable+Numbers.swift:21` | `Column at index 0 holds <n>, which is out of range for Int.` | `Column at index 0 holds an integer that is out of range for Int.` |
| `Bindable+Numbers.swift:57` | `Column at index 0 holds <n>, which is out of range for Int32.` | `Column at index 0 holds an integer that is out of range for Int32.` |
| `Bindable+Numbers.swift:143` | `Column at index 0 holds <x>, which is out of range for Float.` | `Column at index 0 holds a number that is out of range for Float.` |
| `Bindable+RawRepresentable.swift:36` | `Column at index 0 could not be mapped to Status from raw value <raw>.` | `Column at index 0 holds a raw value that does not map to Status.` |

The other decode messages (`nullValue`, the storage-class mismatch of `ColumnDecoding.swift:58`, the 16-byte check of `Bindable+UUID.swift:33`, the empty-JSON check of `JSONBindable.swift:59`) already name only the index, the storage class and the Swift type. `DecodingError` and `EncodingError` from `JSONBindable` are Foundation's and are not touched (open question 9).

### 3.21 Non-optional value type (`Bindable/Bindable.swift`, `Bindable/Bindable+Optional.swift`)

```swift
public protocol Bindable: Expression<Self> & Sendable {
  /// The type of a value of this type that is not NULL: `Wrapped.NonNull` for
  /// `Optional<Wrapped>`, `Self` for every other type. A constraint on it lets one generic
  /// declaration accept a value type and its optional alike.
  ///
  /// Conforming types do not declare it; the default is right for every type but `Optional`.
  associatedtype NonNull = Self
  // existing requirements unchanged
}

extension Optional: Bindable where Wrapped: Bindable {
  public typealias NonNull = Wrapped.NonNull
  // existing members unchanged
}
```

Loom's named comparison methods (`03` §3.6) are declared once per name with the constraint `R.ExpressionValue.NonNull == ExpressionValue.NonNull`. A method that mirrors LoomCore's overloads for its operator (four for `<`, `>`, `<=` and `>=`, one per combination of plain and optional operands; three for `==` and `!=`) costs the type checker as much as the operator does; the single declaration is what keeps a predicate of many terms cheap (`03` §6.5). LoomCore's own operators keep their overloads (open question 11).

## 4. Macro expansion

None.

## 5. Generated SQL

C API call sequences, in order.

| Event | Calls |
|---|---|
| first registration of a service class with `usesChangeTracking` | `sqlite3_update_hook(db, cb, ctx)`, `sqlite3_commit_hook(db, cb, ctx)`, `sqlite3_rollback_hook(db, cb, ctx)`, `sqlite3_set_authorizer(db, cb, ctx)` |
| last such service shut down | the four calls with `NULL` callbacks |
| `ResourceStore.close(dbPtr:)` | the four calls with `NULL` callbacks, then `sqlite3_close_v2(db)` |
| `recordingReadRegion` enters | bind the task-local collector; no C call |
| any prepare or automatic re-prepare under a collector | the authorizer callback receives `SQLITE_READ(table, column, schema, accessor)` per referenced column and appends `(table, column)` to the collector, and `accessor` as a whole-table entry when it is not `NULL` (§6.3 rule 19) |
| authorizer, `SQLITE_DROP_TABLE` / `SQLITE_DROP_TEMP_TABLE` / `SQLITE_DROP_VIEW` / `SQLITE_DROP_TEMP_VIEW` / `SQLITE_DROP_VTABLE` | remember the object name; return `SQLITE_OK` |
| authorizer, `SQLITE_DELETE(table)` | `SQLITE_OK` when `table` is the remembered name of the directly preceding drop callback, or starts with `sqlite_`; otherwise `SQLITE_IGNORE` |
| authorizer, `SQLITE_TRANSACTION("COMMIT" or "ROLLBACK")` while `execScript` runs inside a transaction | `SQLITE_DENY` |
| authorizer, anything else | forget the remembered name; return `SQLITE_OK` |
| cache hit under a collector | `sqlite3_stmt_status(stmt, SQLITE_STMTSTATUS_REPREPARE, 0)` compared with the value stored next to the region |
| a cached statement returns to the cache after an execution under a collector | `sqlite3_stmt_status(stmt, SQLITE_STMTSTATUS_REPREPARE, 0)` again; when it moved, the reads reported during the execution replace the stored region and the new value is stored |
| error | `sqlite3_extended_errcode(db)` captured in `check`; `sqlite3_extended_result_codes` is never called |
| `foreignKeyCheck(nil)` | `SELECT "table", "rowid", "parent", "fkid" FROM pragma_foreign_key_check` |
| `foreignKeyCheck("t")` | `SELECT "table", "rowid", "parent", "fkid" FROM pragma_foreign_key_check(?)` with the name bound |
| `execReturningChangeCount` | step as `exec`, then `sqlite3_changes64(db)`; the counter is not reset by statements other than `INSERT`, `UPDATE` and `DELETE` |
| `isNull(at:)` | `sqlite3_column_type(stmt, i) == SQLITE_NULL` |
| `open(url:readOnly: true)` | `sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, NULL)` |
| `isReadOnly` | `sqlite3_db_readonly(db, "main") == 1` |
| `getLegacyAlterTable()` / `setLegacyAlterTable(b)` | `PRAGMA legacy_alter_table` / `PRAGMA legacy_alter_table = 0` or `1` |
| `getDoubleQuotedStringLiterals()` | `loomcore_db_config_bool(db, SQLITE_DBCONFIG_DQS_DML, -1, &v)`, then the same with `SQLITE_DBCONFIG_DQS_DDL` |
| `setDoubleQuotedStringLiterals(dml:ddl:)` | `loomcore_db_config_bool(db, SQLITE_DBCONFIG_DQS_DML, dml ? 1 : 0, &v)`, then the same with `SQLITE_DBCONFIG_DQS_DDL` and `ddl` |
| `foreignKeyList(t)` | unchanged statement; column 4 (`"to"`) is read as `String?` |
| `setBusyTimeout(ms)` with §3.16 | `sqlite3_busy_handler(db, cb, ctx)`; `ms == 0` passes `NULL` |
| `open` fails (`sqlite3_open`, or `sqlite3_open_v2` for a read-only open) | `sqlite3_extended_errcode(db)` and `sqlite3_errmsg(db)` are read, then `sqlite3_close(db)` (§6.4 rule 24) |
| `recordingExecutedSQL` enters | bind the task-local recorder, or with `allTasks: true` store it in `ResourceStore`; no C call |
| a statement is about to be stepped for the first time, in `exec`, `execReturningChangeCount`, `query`, `execScript` or `execCore` | its SQL text is appended to every open recorder that sees the task; for a statement of a script the text is `sqlite3_sql(stmt)` (§6.7 rule 38) |

## 6. Semantics and edge cases

### 6.1 Hooks

1. **Installation.** Change tracking is one unit: the update, commit and rollback hooks plus the authorizer. `getService(_:)` (`Database+Service.swift:85`) installs it when it creates a service whose class returns `true` from `usesChangeTracking` and tracking is not installed. `shutdownService(_:)` (`:98`) uninstalls it when the last such service is removed. Creating a service on a closed database installs nothing (`handle.ptr` throws; the failure is swallowed, the service is still returned, as `getService` does not throw). `shutdownService(_:)` for such a service removes it and uninstalls nothing. Loom reads `isChangeTrackingInstalled == false` directly after `getService` as the sign of a closed database and removes the services it created (`07` §6.1 rule 2, `08` §6.1 rule 5).
2. **Context pointer.** The context of all four callbacks is an unretained pointer to a `HookContext` object owned by `ResourceStore` (a new stored property next to `interruptor`, `DatabaseHandle.swift:72`). `HookContext` is a `@DatabaseActor final class` with one member, `weak var database: Database?`, set by `Database.init(handle:)`. `ResourceStore` outlives the connection, so the pointer is valid for as long as SQLite can call a hook.
3. **Teardown.** `ResourceStore.close(dbPtr:)` (`DatabaseHandle.swift:157`) uninstalls the four callbacks immediately before `sqlite3_close_v2` (`:172`). This is the only place that covers every path: `Database.close()`, the failed-rollback path (`Database+Transaction.swift:224`, rule 28), and `DatabaseHandle.deinit` (`DatabaseHandle.swift:36–40`), which runs after the `Database` object is gone. `sqlite3_close_v2` on a connection with an open transaction rolls it back; without the uninstall that rollback would fire the rollback hook during teardown. `ResourceStore` has no `deinit` of its own and needs none.
4. **Dispatch.** The C callbacks are `@convention(c)` functions. Each recovers the `HookContext` and runs `DatabaseActor.assumeIsolated { context.database?.dispatch… }` (§3.11). The assumption is valid because SQLite invokes hooks synchronously inside `sqlite3_step`/`sqlite3_exec`/`sqlite3_close_v2`, which LoomCore only calls on the actor. `DatabaseActor.shared.assumeIsolated` is not usable here: it yields an `isolated DatabaseActor` parameter, which does not satisfy `@DatabaseActor` isolation. The helper is `preconditionIsolated` followed by an unsafe cast of the closure type, as the standard library does for `MainActor`. The dispatcher iterates `services.values` and calls the matching `open` method on every service, opted in or not. Exceptions cannot propagate (the methods are non-throwing); a service that crashes crashes the process, as today's hooks do. SQLite forbids modifying the connection from inside these callbacks. The callbacks are synchronous, so a service cannot await a statement from them; the two synchronous entry points that touch the connection, `close()` and `clearStatementCache()`, `assert` that `ResourceStore.isDispatchingHook`, which the dispatcher sets around the service calls, is clear.
5. **Ordering with existing hooks.** `connectionWillCommit` fires from SQLite's commit hook, inside the `COMMIT TRANSACTION` exec at `Database+Transaction.swift:202`; `transactionDidCommit` fires right after at `:203`, once the exec returned. Rollback mirrors this at `:219`/`:221`. Autocommit statements fire `connectionWillCommit` at the end of each write and `connectionDidRollback` when a write fails; the transaction hooks stay silent for them, exactly as documented today.
6. **Commit is not yet durable in the commit hook.** SQLite runs the commit hook first and writes afterwards. A commit that fails after the hook (an I/O error, a full disk) is followed by the rollback hook, or leaves the transaction open for a retry. Two failures happen before the hook and fire nothing: a `COMMIT` that cannot get the final lock in a rollback-journal mode (`SQLITE_BUSY`; SQLite takes the lock first), and a `COMMIT` with an outstanding deferred foreign-key violation. Both leave the transaction open. A service that needs "committed and durable" uses `transactionDidCommit` for explicit transactions; for autocommit statements the only signal is `connectionWillCommit`, and code scheduled from it runs after the committing call returned because it needs the actor.
7. **Savepoints.** `runSavepoint` (`Database+Transaction.swift:231`) calls `savepointDidBegin(depth: token.depth)` after `SAVEPOINT` succeeds (`:245`), `savepointDidRelease` after `RELEASE` (`:268`), and `savepointDidRollback` after `ROLLBACK TO` (`:285`). SQLite's commit hook does not fire for `RELEASE` and its rollback hook does not fire for `ROLLBACK TO`, so these three callbacks are the only savepoint signal. Raw `SAVEPOINT` statements issued through `exec` fire nothing.
8. **Statement-level rollback.** A statement that fails with `ABORT` semantics inside a transaction undoes its own row changes without any hook: the update hook already reported them, and neither the rollback hook nor a savepoint callback fires. Consumers that buffer row changes must tolerate reports for rows that were never committed.
9. **Interrupt and cancellation.** An interrupted write inside a transaction makes SQLite roll back and fire the rollback hook; LoomCore then reports `transactionScopeLost` and fires `transactionDidRollback`. Services see `connectionDidRollback` first, then `transactionDidRollback`. `execScript` with its own `BEGIN … COMMIT` fires `connectionWillCommit` (SQLite-level) but no `transactionDidCommit`, consistent with the documented script rules.
10. **Commit hook return value.** Always `0`; a non-zero return would turn the commit into a rollback and LoomCore does not expose that.
11. **`directAccess`.** Code in a `directAccess` block that installs its own hooks or authorizer would clobber LoomCore's; the documentation gains a warning. LoomCore re-installs its callbacks after `directAccess` returns when tracking is installed, which costs four C calls per block and expires prepared statements (rule 17).

### 6.2 Authorizer

12. **Truncate optimisation.** While tracking is installed the authorizer returns `SQLITE_IGNORE` for `SQLITE_DELETE` on tables whose name does not start with `sqlite_`. SQLite then deletes row by row and the update hook sees every row. The cost is proportional to the rows deleted; GRDB has shipped this trade-off for years. Loom's observation spec chose this over change-count heuristics (`07` §12).
13. **Drops are exempt.** SQLite also raises `SQLITE_DELETE` for the object named in `DROP TABLE` and `DROP VIEW`, and treats `SQLITE_IGNORE` there as "skip the statement": the statement returns `SQLITE_OK` and the object stays. The callback order for a drop is `SQLITE_DELETE(sqlite_master)`, `SQLITE_DROP_*(name)`, `SQLITE_DELETE(name)`. The authorizer therefore remembers the name passed to a `SQLITE_DROP_TABLE`, `SQLITE_DROP_TEMP_TABLE`, `SQLITE_DROP_VIEW`, `SQLITE_DROP_TEMP_VIEW` or `SQLITE_DROP_VTABLE` callback and returns `SQLITE_OK` for the `SQLITE_DELETE` that follows directly with the same name. Any other callback clears the remembered name. The rule needs no per-statement reset, so it also holds for statements SQLite re-prepares on its own.
14. Without rule 13 every drop is a silent no-op: `DROP VIEW` leaves the old view, and the 12-step table rebuild fails at `ALTER TABLE … RENAME` with "there is already another table or index with this name". `ALTER TABLE ADD/RENAME/DROP COLUMN`, `DROP INDEX`, `DROP TRIGGER`, `VACUUM`, `REINDEX` and `ANALYZE` never depended on the exemption.
15. The authorizer never returns `SQLITE_DENY`, except for rule 31 (script guard).
16. Rows of a dropped table produce no `rowDidChange`, with two exceptions, both while `foreign_keys` is on. SQLite then runs an implicit `DELETE FROM` on the table before it drops it, row by row and with the foreign-key actions:
    - when another table references the dropped one. The update hook reports every row of the parent and every child row a cascade removes.
    - when the dropped table is itself a child with a deferred foreign key (`DEFERRABLE INITIALLY DEFERRED`, or any key while `PRAGMA defer_foreign_keys` is on) and a deferred violation is outstanding in the transaction. The update hook reports every row of the dropped table. With no violation outstanding nothing is reported.

    A consumer that tracks tables treats a drop as a schema change and must tolerate these delete reports for a table that no longer exists at commit.
17. Installing the authorizer expires prepared statements; SQLite re-prepares them transparently on the next step (`SQLITE_SCHEMA` retry inside `sqlite3_step` with `prepare_v2/v3`). Statements prepared before tracking existed therefore pick up the authorizer automatically. Removing the authorizer expires statements only in newer SQLite releases (measured: 3.54.0 does, 3.43.2 does not). Nothing here depends on it: a statement compiled under the authorizer runs unchanged without it, and no test may count re-prepares after a removal.

### 6.3 Region recording

18. `RegionRecording.collectors: [ObjectIdentifier: RegionCollector]` is a `@TaskLocal` mirroring `StatementCaching.databases` (`Database+Cached.swift:8`). `recordingReadRegion` binds a fresh collector for this database's identifier around `body` and returns `(result, collector.region)`. It throws `unexpectedState` when tracking is not installed.
19. The authorizer callback, when a collector is bound for the database in the current task, appends `(table, column)` for each `SQLITE_READ`; a `SQLITE_READ` with an empty column name marks the whole table. Reads of `sqlite_*` tables are ignored. This covers explicit prepares and the automatic re-prepare inside `sqlite3_step`: the callback runs synchronously in the task that steps, so the task-local is visible.
    - **Accessor.** The fourth argument of `SQLITE_READ` names the innermost view or trigger through which the column is read, and is `NULL` for a read written in the statement itself. When it is not `NULL` the callback also adds that name to the collector as a whole-table entry. Without this a view can be missing from the region of a statement that reads it: SQLite flattens a simple view into the outer query, and `SELECT COUNT(*) FROM "v"` or `SELECT EXISTS(SELECT 1 FROM "v")` then reports only `READ(base, column)` with accessor `v` and `READ(base, "")`, never a read of `v` itself. A view that is not flattened (one with `GROUP BY`, for example) and a query that names a view column do report `READ(v, …)`. A view over a view is covered the same way: each level appears as the accessor of the level below. A trigger's name enters the region by the same rule when a recorded statement fires it; no row change is ever reported under a trigger's name, so the entry matches nothing unless a table shares the name, which SQLite allows and which only widens the region.
    - **Spelling of names.** The names the callback receives are not in one spelling. A `SQLITE_READ` with a column name gives the table or view as the schema spells it; one with an empty column name, and the accessor, give it as the statement spells it (measured on 3.54.0: for a table created as `"User_File"`, `SELECT x FROM user_file` reports `User_File` and `SELECT COUNT(*) FROM USER_FILE` reports `USER_FILE`; the update hook reports `User_File`). LoomCore records names as reported, and `DatabaseRegion.intersects` compares with `==`. A consumer that matches regions against row changes puts the names into the schema's spelling first (`07` §6.14 rule 54).
    - **Whole table absorbs.** In the collector and in `DatabaseRegion.formUnion`, an empty column set means the whole table and the union of it with any column set is the empty set. SQLite reports both forms for one statement (`SELECT rowid FROM a` gives `READ(a, id)` and `READ(a, "")`), so the order in which they arrive must not matter.
    - **Module-internal reads.** A virtual-table module that prepares statements of its own while the recorded statement steps (FTS5 does, on the first step of a query) has those reads reported to the same callback: the collector then also holds the module's shadow tables (`ft_idx`, `ft_content`, …) with column names. They are reported once per module statement, not once per execution, and `SQLITE_STMTSTATUS_REPREPARE` of the outer statement does not move, so the region collected for the first execution of such a statement is a superset of the region collected for later ones. Both are correct regions. A test that compares regions for equality uses ordinary tables.
20. `prepare(sql:cacheable:)` (`Database+Prepare.swift:72`) checks the task-local. On a cache miss it prepares under the collector and stores the collected region on the new entry: `CachedStatement` (`DatabaseHandle.swift:52`) gains `region: DatabaseRegion?` and `reprepares: Int32`, the value of `sqlite3_stmt_status(stmt, SQLITE_STMTSTATUS_REPREPARE, 0)` at that moment. The counter says how often SQLite re-prepared the statement on its own; a stored region is valid for exactly the counter value stored with it.
21. On a cache hit under a collector the stored region is unioned into the collector when it exists and the statement's current `SQLITE_STMTSTATUS_REPREPARE` equals the stored `reprepares`. Otherwise the entry's region is missing or stale (the statement was prepared without a collector, or SQLite re-prepared it during an execution that no collector watched): LoomCore prepares the SQL once more uncached under the collector, stores that region and the current counter on the entry, and finalizes the temporary statement. The rule reads only the counter. Which statements SQLite re-prepares on its own differs between libraries (rule 22), and for a statement a library does not re-prepare the stored region stays valid and nothing is prepared. The additional prepare is counted in `prepares` (rule 38).
22. **Re-prepare during a recorded execution.** SQLite re-prepares a statement inside its first `sqlite3_step` after a schema change, and on every execution that follows a bind of a parameter its plan depends on. Which parameters those are depends on the library. Measured on Apple's 3.54.0 and 3.43.2: `LIKE ?` and `GLOB ?`, with or without an index and with or without `ESCAPE`, are re-prepared on both; a bound `LIMIT` (`LIMIT ?`, `LIMIT ? OFFSET ?`, also after a `WHERE` and inside a subquery) is re-prepared on 3.54.0, also when the same value is bound again, and never on 3.43.2; `= ?`, `> ?`, `IN (?)`, a literal `LIMIT` and `LIMIT 5 OFFSET ?` are re-prepared on neither. LoomCore binds every parameter before every execution, so such a statement is compiled again once per execution and its `SQLITE_STMTSTATUS_REPREPARE` rises by one each time. During that re-prepare the authorizer reports the statement's complete read set again. While a cached statement steps under a collector, LoomCore attributes the reads reported inside its `sqlite3_step` calls to the entry as well as to the collector (rule 19). When the statement returns to the cache and its counter moved during the execution, the attributed reads replace the entry's region and the new counter is stored. A statement that is re-prepared on every execution therefore never takes the extra prepare of rule 21 while its executions are recorded, although its counter grows by one each time; after an execution that no collector watched it takes that prepare once. The collector's result for an execution with a re-prepare is the union of the stored and the fresh region, a superset, which is safe for observation.

    Rules 20 to 22 name no statement shape and compare only the counter. They therefore hold for one statement on a library that re-prepares it and on one that does not: where the counter does not move, rule 21 finds the stored region valid and nothing is prepared. A test of these rules asserts regions and `statementStatistics.prepares`, never the value of the counter for a statement whose behaviour differs between the two libraries (§11). With `SQLITE_DBCONFIG_ENABLE_QPSG` on, which LoomCore does not set, neither library re-prepares for a bound value.

    The statement returns to the cache in `StatementHandle.deinit` (`Database+Prepare.swift:48`), which is not actor-isolated although every handle is destroyed on the actor; it reaches the cache entry through `DatabaseActor.assumeIsolated` (§3.11). Built on a copy of LoomCore 1.0.1 with SQLite 3.54.0: a cached `… LIKE ?` and a cached `… LIMIT ?` statement, each executed three times under a collector, take one prepare in all and record the same region each time, and take one more prepare after an execution outside a collector.
23. Nested `recordingReadRegion` scopes: the inner collector replaces the outer in the task-local; on exit the inner region is unioned into the outer. Each scope reports its own region. Loom relies on this to record the relationship loads of a by-id fetch apart from the row statement (`07` §6.9 rule 34); the inner region is complete also when its statements are served from the statement cache (rule 21).

### 6.4 Extended codes

24. `check(_:db:is:)` and `check(_:db:in:)` (`Utilities/Check.swift:15`, `:45`) read `sqlite3_extended_errcode(db)` when a call fails and `db` is not `nil`, and store it on the `LoomError` through a new internal initializer; `LoomError.sqliteExtended` returns it. The three direct `LoomError.sqlite(…)` sites with a connection do the same: `Database+Open.swift:66`, `Database+Pragmas.swift:643` and `Bindable/ColumnDecoding.swift:72`. At the open site the failed connection is closed at `:65`, before the error is thrown at `:66`, so the extended code is read where the message is read, at `:64`, before `sqlite3_close`. The read-only open of rule 39 reads both in the same order. `sqlite3_open` returns a connection also when it fails (measured on 3.54.0: for a directory in place of the file, code 14 with the extended code 14 and the message `unable to open database file`). `sqlite3_extended_errcode` returns the extended code whether or not `sqlite3_extended_result_codes` is enabled, so LoomCore does not enable it and nothing has to be normalised.
25. `LoomError.sqlite(_:message:)` stores `code & 0xFF` as the primary code. With the flag off this is a no-op; it keeps `error.sqlite == .constraint` true on a connection where a caller enabled the flag through `directAccess`, which today yields a raw `2067` that matches no `SQLiteResultCode` constant.
26. `LoomError` gains one stored property for the extended code. `==` and `hash(into:)` keep comparing `code` and `message` only, so existing equality tests are unaffected.
27. Debug descriptions print `SQLITE_CONSTRAINT_UNIQUE`-style names.

### 6.5 Service lifecycle and transaction state

28. `close()` (`Database.swift:96`) first removes every service from the registry and calls `shutdown()` on each, then closes the handle and wakes the gate as today. Services therefore get the same teardown signal from `close()` as from `shutdownService(_:)`. `shutdown()` runs while the connection is still open, but implementations should not rely on issuing statements: `close()` may be called from inside a stepper or a transaction body. The failed-rollback path (`Database+Transaction.swift:222–224`: `ROLLBACK` itself threw, for example on an I/O error) calls `close()` instead of `handle.close()`, so services are shut down there too; without it a service would stay registered on a dead connection and whatever waits on it, such as an idle observation, would never end. `close()` clears the active token and wakes the gate, which the transaction's own scope exit already tolerates.
29. `service(_:)` is the non-creating lookup. `getService(_:)` keeps its create-on-demand behaviour.
30. `isInTransaction` returns `outermostTransactionToken.map(TransactionToken.currentChainContains) ?? false`. `outermostTransactionToken` is a new stored property: the token of the depth-1 scope of the open physical transaction, set where `activeTransactionToken` is set while no scope is open, and cleared when that scope closes and in `close()`. Every task inside any scope of this database's transaction has that token in its chain (`TransactionToken.current` and its parents), whichever task opened the innermost scope. The gate's own test, `TransactionToken.currentChainContains(activeTransactionToken)` (`Database+Gate.swift:25`, `TransactionToken.swift:36`), is narrower and must not be reused: it asks whether the task may run *now*, and answers no for a child task of the scope while a sibling child holds a nested scope, because the active token is then the sibling's savepoint. That child is still inside the transaction, and code that must not wait on the transaction's own commit (`07` §6.6) needs `true` for it. Testing against the whole chain of the active token would be wrong in the other direction: a token's parent can belong to another database's enclosing scope, so a task inside database A's transaction would read `true` for database B as soon as a sibling opened a transaction of B inside A's. The getter is synchronous and `@DatabaseActor`. It deliberately does not report "some task holds a transaction": that is `true` for unrelated tasks, which wait at the gate and are not nested in anything. An unstructured `Task {}` created inside a scope copies `TransactionToken.current` with the other task-locals, so the getter is `true` in it until the depth-1 scope closes and `outermostTransactionToken` is cleared; from then on it is `false`, also when a later transaction opens, whose token the task does not carry. `Task.detached` copies no task-local and always reads `false` for a transaction it did not open.

### 6.6 Script guard

31. Today `execScript` runs each statement and then compares autocommit state (`Database+Exec.swift:291–300`). A `COMMIT` inside a `transaction {}` scope has already committed the enclosing transaction when `invalidScript` is thrown, so the caller's partial work is durable. With this change the statement is refused at prepare time: while `execScript` runs with `activeTransactionToken != nil`, the authorizer returns `SQLITE_DENY` for `SQLITE_TRANSACTION` with the operation `"COMMIT"` or `"ROLLBACK"`. `sqlite3_prepare_v3` fails with `SQLITE_AUTH`, nothing executed, and `execScript` throws `invalidScript` with the existing message. `END` is reported as `"COMMIT"`. `SAVEPOINT`, `RELEASE` and `ROLLBACK TO` are reported as `SQLITE_SAVEPOINT` and stay allowed.
32. When tracking is not installed, `execScript` installs a minimal authorizer that implements only rule 31 for the duration of the script and removes it afterwards. This expires prepared statements once per such script at installation, and once more at removal on newer SQLite (rule 17); scripts inside transactions are rare (migrations) and this cost is accepted. Scripts outside a transaction install nothing. A connection has one authorizer slot, so an authorizer that the caller installed through `directAccess` is replaced for the script and is not there afterwards; rule 11 already tells such callers that LoomCore owns the slot.
33. The post-execution autocommit check stays as a second line of defence.

### 6.7 Pragmas, change count, quoting, NULL probe, statistics

34. The pragma helpers follow the style of `getForeignKeys`/`setForeignKeys` (`Database+Pragmas.swift:331–349`): `query("PRAGMA …")` with a typed stepper, `.raw` interpolation only for integer literals. `foreignKeyCheck(_:)` uses the table-valued function `pragma_foreign_key_check`, whose argument binds like any value, so no identifier is ever rendered raw and no validation step is needed. The rows are returned in the order SQLite reports them. For violations in two tables that order differs between libraries (measured: 3.54.0 reports `child` before `child2`, 3.43.2 `child2` before `child`), so the order across tables is not part of the contract and no test asserts it.
35. `execReturningChangeCount` reuses the `exec(_ statement:)` path (`Database+Exec.swift:192`) and reads `sqlite3_changes64` before returning, inside the same gated, synchronous stretch. SQLite sets that counter only when an `INSERT`, `UPDATE` or `DELETE` completes; after a `CREATE TABLE`, `SELECT`, `PRAGMA` or `DROP TABLE` it still holds the previous statement's count (measured on 3.54.0), so the function documents its result as meaningful for the three data-changing statements only and does not try to detect the others.
36. `quotedSQLIdentifier` moves the duplicated private `escape` from `ColumnExpression.swift:70` and `FTS5Table.swift:85` into `QuoteEscaping.swift` next to `doublingOccurrences(of:)`; both callers delegate to it.
37. `isNull(at:)` is an instance method on the `~Copyable`, `@DatabaseActor` `StatementHandle` reading `sqlite3_column_type`; it does not advance any index and does not convert the value, so it is safe to call before a typed `column(of:at:)` read.
38. `StatementStatistics` counters live in `ResourceStore`.
    - **`prepares`** counts the statements compiled for the caller. It is bumped in `prepare(sql:cacheable:)` (`Database+Prepare.swift:72`) when a call with `cacheable: true` compiles a statement, for the additional prepare of rule 21, and in `execScript` once for each statement of the script. The seven transaction statements LoomCore issues itself (`Database+Transaction.swift:179`, `:202`, `:219`, `:245`, `:268`, `:285`, `:286`) are the only callers that pass `cacheable: false`; they are never cached and are not counted. A second identical round of cached work therefore adds nothing to `prepares`, also when it opens a transaction or a savepoint. The tail check of `prepare`, which compiles a statement only in the case it rejects, and the re-prepares SQLite performs on its own inside `sqlite3_step` are not counted either. A statement run outside `cached {}` is prepared, and counted, on every call.
    - **`cacheHits`** is bumped when `prepare` returns a cached statement, also when rule 21 then prepares the SQL once more for its region. **`cacheEvictions`** is bumped in `evictLeastRecentlyUsed()`.
    - **What is recorded.** `recordingExecutedSQL` appends the SQL text of a statement immediately before its first `sqlite3_step`, in every place where LoomCore steps one: `exec` (`execStatementCore`, `Database+Exec.swift:58`), `execReturningChangeCount`, `query` (`queryCore`, `Database+Query.swift:75`), `execScript` (`Database+Exec.swift:285`, one entry per statement of the script) and the internal `execCore` (`Database+Exec.swift:71`), which runs the transaction statements. The append comes after the statement is prepared and bound, so a statement that fails to prepare or to bind is not recorded. A statement whose step fails is recorded, because it was stepped: an insert that violates a constraint, a write that fails with `SQLITE_BUSY`, and a `BEGIN IMMEDIATE TRANSACTION` that fails with `SQLITE_BUSY`, after which nothing more is recorded for that scope because no transaction began. In a script no statement after the failing one is recorded; the `ROLLBACK` described below can follow it. A body that throws inside a transaction records the failing statement and then `ROLLBACK TRANSACTION`. The text is the string the caller passed, as `SQLBuilder` rendered it. For a statement of a script it is what `sqlite3_sql` reports: the part of the script from the end of the previous statement up to and including this statement's `;`, so with the white space and comments in front of it. Bound values are never recorded.
    - **The transaction statements** are recorded with the texts LoomCore issues: `BEGIN DEFERRED TRANSACTION`, `BEGIN IMMEDIATE TRANSACTION`, `BEGIN EXCLUSIVE TRANSACTION`, `COMMIT TRANSACTION`, `ROLLBACK TRANSACTION`, `SAVEPOINT <name>`, `RELEASE SAVEPOINT <name>` and `ROLLBACK TO SAVEPOINT <name>`. `<name>` is the name LoomCore gives the scope (`loom_sp_<n>`, `Database+Transaction.swift:243`); a test matches a savepoint statement by its prefix. A nested scope that commits records `SAVEPOINT`, its statements and `RELEASE SAVEPOINT`; one that rolls back records `ROLLBACK TO SAVEPOINT` followed by `RELEASE SAVEPOINT`. The `ROLLBACK` with which `execScript` restores autocommit after a script that left a transaction open (`Database+Exec.swift:328`) runs through `sqlite3_exec` and is recorded as `ROLLBACK`.
    - **Scopes.** By default the recorder is bound in a `@TaskLocal` that mirrors `StatementCaching.databases` (`Database+Cached.swift:8`), keyed by the database. It sees the statements of the calling task and of the tasks that inherit its task-locals, which are its child tasks and the unstructured `Task {}`s created inside `body`; it does not see a detached task. With `allTasks: true` the recorder is held in `ResourceStore` while `body` runs and sees every statement stepped on the database, whichever task steps it. A second `allTasks` scope on a database while one is open is a precondition failure. Scopes nest, and a statement is appended to every open scope that sees it: an inner scope returns its own statements, and they are also in the list of each enclosing scope, in execution order.
    - **PR order.** `execReturningChangeCount` arrives in PR 7 and the recorder in PR 10; whichever of the two lands second adds the append to `execReturningChangeCount`, and its test.

    Built on a copy of LoomCore 1.0.1: the recorded list of a `transaction(kind: .immediate)` with one committed and one rolled-back nested scope, a script and a pragma helper is the statements above in order, `prepares` counts the caller's statements and none of LoomCore's, and two identical rounds of a cached insert and a cached query in a nested scope give `prepares == 2`, `cacheHits == 0` after the first and `prepares == 2`, `cacheHits == 2` after the second. An insert that fails with `UNIQUE constraint failed`, through `exec`, through `execReturningChangeCount`, inside a transaction and as the second of three statements of a script, is recorded each time, and the third statement of that script is not; a query that fails to prepare with `no such column` is not recorded and not counted; on a second connection with a busy timeout of 0, while the first holds the write lock, a failing insert and a failing `transaction(kind: .immediate)` record `INSERT …` and `BEGIN IMMEDIATE TRANSACTION` and nothing else. A recording in the default form held the statements of a child task (`async let`) and of an unstructured `Task {}` created inside its body, and none of a `Task.detached`.

### 6.8 Read-only open, busy wait

39. `open(url:readOnly:)` with `readOnly: true` uses `sqlite3_open_v2` with `SQLITE_OPEN_READONLY`; with `readOnly: false` it calls the existing `open(url:)`, which keeps `sqlite3_open`. A read-only connection accepts `PRAGMA foreign_keys`, `busy_timeout` and `synchronous`. `PRAGMA journal_mode = WAL` on a database that is not already in WAL mode fails, because it has to write the header; Loom does not issue it on read-only connections (`10` §6.1). `isReadOnly` reads `sqlite3_db_readonly(db, "main")`, so it also reports a read-write open that SQLite downgraded.
40. With §3.16, `setBusyTimeout(milliseconds:)` stores the value in `ResourceStore` and registers a busy handler. The handler sleeps with SQLite's own back-off table and returns `0` (stop waiting, fail with `SQLITE_BUSY`) when the stored budget is used up or when the `Interruptor` reports that an interrupt was requested for the current ticket; `interrupt(ticket:)` and `interrupt()` set that flag in addition to calling `sqlite3_interrupt`. The statement then fails with `SQLITE_BUSY`. `withInterruptOnCancellation` (`Database+Cancellation.swift:33`) changes with it, in the same PR:
    - **Mapping.** Its `catch` (`:43`) turns a `LoomError` with `.interrupt` into `CancellationError` when `Task.isCancelled`. It does the same for `.busy`, under the same condition. A busy failure in a task that is not cancelled stays a `LoomError` with `.busy`.
    - **`BEGIN`.** `BEGIN` runs through `execCore` without a cancellation handler (`Database+Transaction.swift:179`). It is wrapped in `withInterruptOnCancellation`, so a cancelled task also stops waiting for the lock of `BEGIN IMMEDIATE` or `BEGIN EXCLUSIVE`. The helper's documented contract, "never around machinery statements" (`:27–28`), is narrowed to the statements that end or unwind a scope: `COMMIT`, `ROLLBACK`, `RELEASE` and `ROLLBACK TO` stay unwrapped, because a transaction must never interrupt its own rollback, and `SAVEPOINT` stays unwrapped because it is issued inside an open transaction and waits for nothing. `withTaskCancellationHandler` starts its operation without suspending, so the gate's admission and `BEGIN` remain one synchronous stretch.
    - **A task that is already cancelled.** The helper begins with `Task.checkCancellation()` (`:38`). With `BEGIN` wrapped, `transaction(kind:_:)` called by a task that is already cancelled throws `CancellationError` before `BEGIN` runs: the body does not run and no service callback fires. Without the wrap such a task runs `BEGIN` and the body; a body that issues no statement completes and commits, and in a body that issues one that statement throws `CancellationError` and the scope rolls back (measured on a copy of LoomCore 1.0.1 with and without the wrap; the existing tests pass with it). `exec`, `query` and `execScript` already execute nothing for such a task. A nested scope is not affected, because `SAVEPOINT` is not wrapped. Rule 43 lists the change.

    A raw `PRAGMA busy_timeout = N` issued through `exec` replaces LoomCore's handler with SQLite's own, which is not cancellable, while `getBusyTimeout()` keeps returning the stored value; the documentation of both functions says to use `setBusyTimeout` only.
41. Without §3.16 neither `sqlite3_interrupt` nor task cancellation ends a busy wait: SQLite checks the interrupt flag in the VDBE loop, not in the busy handler. A blocked statement returns after at most the configured timeout. Loom documents this bound (`10` §6.4).

### 6.9 Compatibility

42. New types, new members and new `open` members with default bodies do not change existing code. Services that do not override `usesChangeTracking` get no hooks and no authorizer, so a LoomCore user who already has services sees no difference in delete performance.
43. Behaviour changes, each with the reason it is acceptable in a minor release:
    - `close()` calls `shutdown()` on registered services, and so does the path on which a failed rollback closes the connection (rule 28). Before, `shutdown()` ran only from `shutdownService(_:)`. A service whose `shutdown()` assumed "the database stays open" must be reviewed.
    - `expr == nil` and `expr != nil` render `IS NULL` / `IS NOT NULL` (§3.12). Before, they resolved to the standard library's `Optional == nil` after an implicit promotion of the expression to `Optional`, produced the Swift value `false` (`true` for `!=`), and that `Bool` was then bound into the SQL as a constant. Code that relied on this was already wrong. A plain Swift optional of one or two levels (`user.name`, `cache[key]` for a `[String: Int?]`, `values.first` for a `[Int?]`) is not affected: the eight `Optional` overloads of §3.12 keep its comparison with `nil` a `Bool` in every context (requirement 13). Two comparisons of plain values do change. A non-optional `Bindable` value compared with `nil` outside a `Bool` context (`let b = count == nil`) becomes an expression; without LoomCore the compiler reports that comparison as always false. An optional nested three or more levels deep (`Int???`, the `first` of a `[Int??]`) compared with `!= nil` outside a `Bool` context no longer compiles: `let has = x != nil` fails with "ambiguous use of operator '!='", and for a wrapped type that is not `Equatable` such a comparison, `==` or `!=`, becomes an expression. This is source-incompatible. `if x != nil`, `x == nil` and `let has: Bool = x != nil` compile as before, and the annotation is the remedy at a call site that breaks. It is accepted in a minor release because a value of such a type arises only from a collection of doubly optional elements, the failure is a compile error with a one-word remedy, and each further level would take four more overloads (open question 12).
    - `execScript` inside a transaction throws `invalidScript` before a `COMMIT`/`ROLLBACK` runs, not after (rule 31). Callers see the same error with the transaction intact.
    - `LoomError` gains `CustomStringConvertible` and `LocalizedError` (§3.19). `String(describing:)` changes from the reflected `LoomError(code: …, message: …)` to `code: message`, and `localizedDescription` from Foundation's generic sentence to the message. Code that parsed either text was relying on an accident.
    - Six `typeMappingFailed` messages no longer quote the stored value (§3.20, rule 50). The code is unchanged. Code that parsed the value out of the message was relying on diagnostic text; the value is available by reading the column with the type it is stored as.
    - `ForeignKeyInfo.to` changes from `String` to `String?` (§3.4, rule 47). This is source-incompatible for a caller that uses the value as a `String`. It is accepted in a minor release because `foreignKeyList` throws `nullValue` today for every table that has a `REFERENCES parent` constraint without a column list, so no caller ever received a value in the case the new type expresses; the alternative is open question 7.

    Three more changes can be observed only by code that uses `directAccess`, builds errors by hand or issues raw pragmas:
    - `LoomError.sqlite(_:message:)` stores `code & 0xFF` (rule 25). On a connection whose extended-result-codes flag was enabled through `directAccess`, and for a caller that passes an extended code to the factory, `error.sqlite` is now the primary code, and the extended one is in `sqliteExtended` when LoomCore captured it.
    - `execScript` inside a transaction uses the connection's authorizer slot when tracking is not installed (rule 32), so an authorizer installed through `directAccess` is gone after such a script.
    - If §3.16 ships, `setBusyTimeout` installs a handler instead of running the pragma (rule 40). A raw `PRAGMA busy_timeout` then replaces the handler and `getBusyTimeout()` does not see it.

    One more change follows from §3.16, applies only if it ships, and can be observed by ordinary code:
    - A task that is already cancelled when it calls `transaction(kind:_:)` throws `CancellationError` before `BEGIN`; its body does not run and services see no `transactionWillBegin` (rule 40). Before, the body ran, and the first statement in it threw. It is acceptable because `exec`, `query` and `execScript` already execute nothing for a cancelled task, and a body entered by one could not issue a statement.
44. Deprecations: the unconstrained `in`/`notIn` overloads (§3.13). A call whose element type is the expression's value type, the optional of it or the type it wraps resolves to one of the typed overloads without a warning, for `array:`, `values:` and `subquery:` alike (the table of §3.13); a mismatched call still compiles and warns. They are removed in LoomCore 2.0, at which point a mismatch becomes an error.
45. Semver: minor (1.1.0). Two changes of rule 43 can stop code that was correct from compiling, and ordinary code meets one of them, the type of `ForeignKeyInfo.to`. The other is the comparison with `nil` of an optional nested three or more levels deep (`Int???`) outside a `Bool` context, where `!= nil` is ambiguous and, for a wrapped type that is not `Equatable`, `== nil` and `!= nil` become expressions (§3.12). For an optional of one or two levels the `nil` operators are not a source break: with the eight `Optional` overloads of §3.12 its comparison with `nil` compiles as it did against LoomCore 1.0.1 and keeps its type `Bool` (requirement 13; the matrix of §11 `NullComparisonTests` is its test). Code that was already wrong can stop compiling as well: a comparison with `nil` of an expression or of a non-optional value, outside a `Bool` context, was a constant `Bool` and is an expression (§3.12), so a use of its result as a `Bool` is an error.

### 6.10 Alter-table mode, connection configuration, foreign-key list, descriptions

46. `getLegacyAlterTable`/`setLegacyAlterTable` follow rule 34. The pragma may be issued inside a transaction and applies from the next statement on. Its effect on `ALTER TABLE … RENAME TO`, measured on the system SQLite 3.54.0: with the mode off, references to the table in views, in triggers and in the `REFERENCES` clauses of other tables are rewritten, whatever `foreign_keys` says. With the mode on, the bodies of views and triggers are never rewritten, and `REFERENCES` clauses are rewritten only while `foreign_keys` is on; with both in their migration-time values (mode on, enforcement off) nothing outside the renamed table is rewritten and a child table keeps pointing at the old name. In either mode the renamed table's own indexes and the `ON <table>` clause of its own triggers follow the new name; with the mode on, the body of such a trigger still names the old table. With the mode off, the statement also fails when any view or trigger in the schema refers to a table or column that does not exist (`error in view v: no such table: main.a`); `RENAME COLUMN` fails on such a schema in either mode. A value set inside a transaction is connection state and is not undone by `ROLLBACK`. A read-only connection accepts the pragma, and the two flags of rule 48 as well. `PRAGMA legacy_alter_table = N` expires every prepared statement of the connection, also when `N` is the value already in force, and so does `PRAGMA foreign_keys = N`; each statement is compiled again at its next step. A caller that toggles either around a piece of work pays one re-prepare per cached statement afterwards.
47. `ForeignKeyInfo.to` is `nil` when `pragma_foreign_key_list` returns `NULL` in `to`, which SQLite does for `REFERENCES parent` without a column list. The row is otherwise unchanged. For a composite key written that way every row of the constraint has `to == nil`, and `seq` gives the position within the parent's primary key.
48. `setDoubleQuotedStringLiterals` and its getter call `sqlite3_db_config` through `loomcore_db_config_bool` (§3.18) inside the gated, synchronous stretch of a normal operation, and map a non-zero result through `check`. The options exist since SQLite 3.29. Changing a flag expires every prepared statement of the connection. A statement compiled earlier is compiled again under the new setting at its next step, so one that read a double-quoted token as a string literal fails there with `no such column`. The rest of the message depends on the library: 3.54.0 says `no such column: "nope" - should this be a string literal in single-quotes?`, 3.43.2 says `no such column: nope`. Tests compare the prefix `no such column`. Setting a flag to the value it already has expires nothing. The C target contains no logic and includes only `<sqlite3.h>`, the header of the same system library the `SQLite3` module wraps.
49. `LoomError.description` is `"\(code): \(message)"`, with the code rendered as in rule 27 when an extended code was captured, and a core code rendered through the new `LoomCoreErrorCode.debugDescription` (§3.19): the name of its constant, or `LoomCoreErrorCode(<rawValue>)` for a value without one. `errorDescription` is `message`. Neither adds anything the error did not already carry: no SQL text and no bound values.
50. **No stored value in a message.** After §3.20 no message LoomCore composes contains a value read from a column or bound to a statement. Decode failures name the column index, the storage class where it is the cause, and the Swift type. The reason is rule 49: `message` is now the error's `errorDescription` and `localizedDescription`, which is what applications log, and an enum column holding a raw value written by a newer build of the app is an ordinary production case. Three kinds of text are outside the rule because LoomCore does not compose them: SQLite's own messages; the message of a `RAISE` in a trigger, which is the schema author's; and Foundation's `DecodingError` and `EncodingError` from `JSONBindable`, whose `debugDescription` can quote a JSON value (open question 9). SQLite's messages for a constraint name tables, columns and constraints and hold no stored or bound value (`UNIQUE constraint failed: u.e`, `NOT NULL constraint failed: u.n`, `CHECK constraint failed: n > 0`). Its messages for an argument it parses can repeat bound text: the bound FTS5 query `S3NTINEL:abc` in `… MATCH ?` fails with `no such column: S3NTINEL`, and the bound path `S3NTINEL` in `json_extract(doc, ?)` fails with `bad JSON path: 'S3NTINEL'` (measured on 3.54.0). The promise of this rule is about the texts LoomCore composes. A caller who binds user input as an FTS5 query, a JSON path or another argument SQLite parses must expect to find it in SQLite's message.
51. `Bindable.NonNull` (§3.21) is an associated type with the default `Self`; `Optional` sets it to `Wrapped.NonNull`, so `Int??.NonNull` is `Int`. Every existing conformance, inside LoomCore and outside it, takes the default and compiles unchanged. A conforming type that already declares a member type named `NonNull` would supply it as the witness; LoomCore has none, and the documentation reserves the name. Nothing in LoomCore reads the type; it exists for constraints such as the one in `03` §3.6. Checked on a copy of LoomCore: the addition compiles, the 625 existing tests pass unchanged, and a generic struct and a raw-value enum conforming to `Bindable` in another module get the default.

## 7. Safety defaults

- Hooks and the authorizer exist only while a service class that opted in is registered.
- The authorizer never changes what a statement does, except for defeating the truncate optimisation; drops are exempt by rule 13.
- No hook can fire during or after connection teardown.
- `foreignKeyCheck` binds its table argument.
- Extended codes add information and never change the primary classification; the connection-wide extended-codes flag is never set.
- `expr == nil` can no longer silently produce a constant-false predicate.
- A plain Swift optional compared with `nil` stays a `Bool`; only expressions render `IS NULL`. The case the overloads do not reach, `!= nil` on an optional nested three or more levels deep outside a `Bool` context, fails to compile instead of changing its meaning; for a wrapped type that is not `Equatable` it becomes an expression, which fails to compile wherever a `Bool` is then required (§3.12).
- A script cannot commit or roll back an enclosing transaction.
- Read-only open is a new overload; the default stays read-write.
- LoomCore changes neither `legacy_alter_table` nor the double-quoted-string flags on its own; it exposes them. Loom sets both at `open` (`10` §6.1).
- A connection that closes itself after a failed rollback tells its services.
- No message LoomCore composes quotes a value read from a column or bound to a statement (rule 50).
- A region never loses a table to a union: "whole table" absorbs a column set (rule 19).
- `recordingExecutedSQL` returns statement texts and never a bound value (rule 38).

## 8. Errors

No new error codes. `sqliteExtended` is `nil` for errors that did not come from a SQLite call with a connection. `recordingReadRegion` without change tracking throws `LoomError.core(.unexpectedState)`. A transaction-ending statement in a script inside a transaction throws `LoomError.core(.invalidScript)`. `isReadOnly` and the configuration helpers throw `LoomError.core(.databaseClosed)` on a closed database. `foreignKeyList` no longer throws `LoomError.core(.nullValue)` for a constraint without a parent column list. Six `typeMappingFailed` messages change their text and keep their code (§3.20). An `open` that fails carries `sqliteExtended` like every other SQLite failure with a connection (rule 24). Opening a second `recordingExecutedSQL(allTasks: true)` scope on a database while one is open is a precondition failure, not an error.

## 9. Interaction with other specs

- `07-observation.md` and `08-live-objects.md`: hooks, `usesChangeTracking`, savepoint callbacks, region recording including view names and the absorbing whole-table entry (rule 19), `getDataVersion`, and `isInTransaction` for an unstructured task (rule 30).
- `09-schema-and-migrations.md`: `getUserVersion`/`setUserVersion`, `foreignKeyCheck`, `isInTransaction`, `isReadOnly`, `quotedSQLIdentifier`, `getLegacyAlterTable`/`setLegacyAlterTable`, `getDoubleQuotedStringLiterals`/`setDoubleQuotedStringLiterals`, the optional `ForeignKeyInfo.to`, the drop exemption (view recreation, `rebuildTable`), the script guard.
- `03-query-dsl.md`: `execReturningChangeCount`, `isNull(at:)`, `quotedSQLIdentifier`, `SQLNull` operators, typed `in`, `like` on optional text, `Bindable.NonNull` (§3.21) for the named comparisons.
- `10-database-and-configuration.md`: `open(url:readOnly:)`, `service(_:)`, `close()` shutting services down, busy-wait bound, `setDoubleQuotedStringLiterals` and `setLegacyAlterTable` in the open sequence.
- `11-errors.md`: `sqliteExtended` drives constraint mapping; `LoomError.errorDescription` gives `migrationFailed` a readable text; rule 50 is what lets `11` promise that no error text holds a column value.
- Test plans of `02` to `11`: `statementStatistics` and `recordingExecutedSQL`. They list the transaction statements with the texts of rule 38 and match a savepoint by its prefix; a plan that asserts on statements run by tasks that were not started inside the recording scope, such as an observation's refetch, a live refresh pass or a polling tick (`07`, `08`, `10`), records with `allTasks: true`. `prepares + cacheHits` moves for every statement of a caller and for no transaction statement.

## 10. Prior art and rationale

- **GRDB** `TransactionObserver` and `StatementAuthorizer`: the update/commit/rollback hooks, the authorizer-recorded regions, savepoint event buffering, `SQLITE_IGNORE` to defeat the truncate optimisation, and the drop-statement exemption that has to accompany it. LoomCore's version keeps the mechanism and exposes it through the existing `Service` class instead of a new observer protocol.
- **Blackbird**: `sqlite3_update_hook` plus `PRAGMA data_version` polling for other connections; `getDataVersion` serves the same purpose.
- **RelationalSwift** `ObservationService`: installed `sqlite3_update_hook` through `directAccess` from the ORM layer. Moving it into the core removes the fragility of two layers competing for one hook slot.
- **rusqlite**: `update_hook`/`commit_hook` as first-class connection APIs; `changes()` as a method.
- Rejected: `sqlite3_preupdate_hook` (not public API on Apple platforms: the SDK header does not declare it, `07` §10; column-level precision stays on the roadmap).
- Rejected: enabling `sqlite3_extended_result_codes` on the connection. It changes what `sqlite3_step` returns and every raw comparison in LoomCore would need normalising; `sqlite3_extended_errcode` gives the same information without the flag.
- Rejected: making `expr == nil` a compile error. An `@available(*, unavailable)` overload does not achieve it: Swift's overload ranking prefers any available candidate over an unavailable one, so the standard library's `Optional == nil` wins and the comparison compiles to `false`. An available overload that needs no optional promotion ranks above the standard library's and gives the comparison its SQL meaning.
- Rejected: changing `defaultSQLStorageType` of `Double`/`Float`/`Date` to `"REAL"` and of `Bool` to `"INTEGER"`. `CAST(x AS BOOLEAN)` has NUMERIC affinity and `CAST(x AS INTEGER)` has INTEGER affinity, so the change alters cast results, and it breaks three existing LoomCore tests (`CastExpressionTests.swift:57`, `Bindable+NumbersTests.swift:144–146`, `Bindable+DateTests.swift:77`). Loom maps the spellings itself for STRICT tables (`09` §3.1).

## 11. Test plan

LoomCore Swift Testing suites, `@DatabaseActor`, one in-memory database per test unless noted:

- `Database+HooksTests`: `rowDidChange` for insert/update/delete with correct table and rowid; autocommit fires `connectionWillCommit`; failed autocommit fires `connectionDidRollback`; explicit transaction fires `connectionWillCommit` before `transactionDidCommit`; rollback ordering; savepoint begin/release/rollback depths for two nesting levels; `WITHOUT ROWID` table fires nothing; a script that runs its own `BEGIN … COMMIT` outside a `transaction {}` fires `connectionWillCommit` and no `transactionDidCommit` (rule 9); a `transaction {}` whose `COMMIT` fails on an outstanding deferred foreign-key violation fires no `connectionWillCommit`, and `connectionDidRollback` once when LoomCore rolls the scope back (rule 6); tracking installed on the first opted-in service and removed with the last (`isChangeTrackingInstalled`); a service that does not opt in installs nothing and still receives savepoint callbacks; `directAccess` re-installation; interrupt mid-transaction fires rollback; a statement that fails with a constraint error inside a transaction reported its rows and fired no rollback hook.
- `Database+HookTeardownTests`: `close()` inside an open transaction fires no hook; dropping the last reference to a `Database` with an open transaction and an opted-in service does not crash and fires no hook (file-backed database, run under Address Sanitizer in CI); the failed-rollback path fires no hook, calls `shutdown()` once on every registered service and leaves the registry empty. To make `ROLLBACK` fail, the test installs an authorizer of its own on the connection handle through `@testable` access, inside the transaction body, that returns `SQLITE_DENY` for `SQLITE_TRANSACTION` with the operation `"ROLLBACK"`, and then throws from the body. `directAccess` does not serve once tracking is installed, because LoomCore re-installs its own authorizer when the block returns (rule 11). The update, commit and rollback hooks stay LoomCore's, so "fires no hook" is observed on them. Built on a copy: the services see `shutdown()` and nothing else, the registry is empty and the next statement throws `databaseClosed`.
- `Database+AuthorizerTests` (tracking installed): `DROP TABLE`, `DROP VIEW`, `DROP TABLE` of a temp table and of an FTS5 table remove the object; the 12-step rebuild (`CREATE new`, `INSERT … SELECT`, `DROP old`, `ALTER … RENAME`) succeeds; `DELETE FROM t` after a `DROP TABLE` of another table still reports every row; `ALTER TABLE` add/rename/drop column, `DROP INDEX`, `VACUUM`; `DROP TABLE` of a foreign-key parent with `foreign_keys` on reports one delete per parent row and per cascaded child row, and with `foreign_keys` off reports nothing; `DROP TABLE` of a table whose foreign key is `DEFERRABLE INITIALLY DEFERRED` reports one delete per row while a deferred violation is outstanding and nothing without one (rule 16); `DELETE FROM t` without `WHERE` fires one `rowDidChange` per row (rule 12); a `DELETE FROM t` that was executed inside `cached {}` before the first opted-in service was registered reports every row when it runs again from the cache afterwards (rule 17); an insert into an FTS5 table reports changes under shadow-table names only; `UPDATE OR REPLACE` and an insert into a table whose column is declared `UNIQUE ON CONFLICT REPLACE` report the surviving row and not the removed one.
- `Database+RegionTests` (prepare counts are read through `statementStatistics`, so the suite needs PR 10): single-table select records table and columns; `COUNT(*)` records whole table; join records both tables; view records base tables; `SELECT COUNT(*) FROM v` and `SELECT EXISTS(SELECT 1 FROM v)` on a view SQLite flattens record `v` as a whole-table entry beside the base table, and for a view over a view both view names (rule 19); `SELECT rowid FROM a` records `a` as whole table, whichever of its two reads arrives first; `formUnion` of a whole-table entry with a column set, in both orders, is whole table; an FTS5 `MATCH` query records the virtual table's name on every execution; cache hit contributes the stored region; cache entry without region is re-prepared once; a cached statement whose view was redefined reports the new base tables; nested scopes: the inner scope reports the tables of the statements executed inside it, first run and cached run alike, and the outer scope reports the union (rule 23); for a table created as `"User_File"`, `SELECT x FROM user_file` records `User_File` and `SELECT COUNT(*) FROM USER_FILE` records `USER_FILE`, which pins the spellings rule 19 documents; `recordingReadRegion` without tracking throws; a cached `… WHERE n LIKE ?` statement executed three times under a collector with different bound patterns records the same region each time and adds no prepare to `statementStatistics` after the first (rule 22); the same statement executed once outside a collector and then inside one takes exactly one extra prepare (rule 21); a cached `… ORDER BY id LIMIT ?` statement executed three times under a collector with different bound limits records the same region each time and adds no prepare after the first, and after one execution outside a collector the next one inside records the same region and adds at most one prepare. The `LIMIT ?` cases hold on a library that re-prepares the statement per execution (3.54.0: rule 22 refreshes the entry, and the execution after an unobserved one takes one prepare) and on one that does not (3.43.2: rule 21 finds the stored region valid and takes none), so they assert neither `SQLITE_STMTSTATUS_REPREPARE` nor an exact count for that last step; the `LIKE ?` cases are exact because both libraries re-prepare it.
- `ExtendedResultCodeTests`: each `SQLITE_CONSTRAINT_*` produced by a real constraint; `sqlite` primary unchanged; `sqlite == .constraint` on a connection whose extended-codes flag was enabled through `directAccess`; `debugDescription`; equality ignores the extended code; `open` on a directory throws `.cantOpen` with `sqliteExtended` set and `sqliteExtended?.primary == .cantOpen`, and so does a read-only open of a directory or of a file that does not exist (rule 24; the read-only cases join the suite with PR 8).
- `Database+ServiceTests` additions: `service(_:)` returns `nil` before and the instance after `getService`; `close()` calls `shutdown()` exactly once per service; `isInTransaction` is `true` inside a transaction and inside a nested one, `false` outside, and `false` in a second task while the first holds a transaction; in an unstructured `Task {}` created inside the scope it is `true` while the scope is open and `false` once it closed, and in a `Task.detached` created there it is `false` throughout (rule 30); inside one transaction with two `async let` children, it is `true` in the second child while the first holds a nested `transaction {}`, and `true` in both afterwards; inside a transaction of database A it is `false` for database B, also in a child task whose sibling opened a transaction of B inside A's.
- `Database+PragmasTests` additions: `user_version` round-trip; `data_version` changes only for another connection; `foreignKeyCheck` rows with `foreign_keys = OFF` and an orphan, for all tables and for one table, with a table name that needs quoting, and with orphans in two tables compared as a set (rule 34); `legacy_alter_table` round-trip, also when set inside a transaction; with it off and `foreign_keys` off, `ALTER TABLE parent RENAME TO` rewrites the child's `REFERENCES`, the body of a view and the body of a trigger on another table, and with it on it rewrites none of the three; in both modes the renamed table's own index and the `ON` clause of its own trigger carry the new name; a statement prepared before `setLegacyAlterTable` is re-prepared at its next step (`SQLITE_STMTSTATUS_REPREPARE` through `directAccess`), also when the value did not change; `foreignKeyList` on `REFERENCES parent` without a column list returns `to == nil`, and with a column list the column name.
- `Database+ConfigurationTests`: both double-quoted-string flags read `true` on a new connection of the system library; after `setDoubleQuotedStringLiterals(dml: false, ddl: false)` they read `false`, `UPDATE t SET x = lower("nope")`, `CREATE INDEX i ON t ("nope")` and `CREATE TABLE u (a TEXT, CHECK (length("nope") > 0))` fail to prepare with `no such column`, a `SELECT` from a view whose body names `"nope"` fails, and an upsert that uses `"excluded"."x"` still runs; setting one flag leaves the other; a statement `SELECT "nope" FROM t` prepared inside `cached {}` while the flags are on returns the text `nope`, and after `setDoubleQuotedStringLiterals(dml: false, ddl: false)` the same cached statement throws `no such column` at its next execution (rule 48); setting a flag to its current value re-prepares nothing; the helpers throw `databaseClosed` after `close()`.
- `LoomErrorDescriptionTests`: `String(describing:)` and `localizedDescription` of a constraint error contain SQLite's message; `description` starts with the extended code's name; a core error's `description` starts with the name of its constant, for every constant of `LoomCoreErrorCode` (the test lists them, so a new constant without a name fails it), and `LoomCoreErrorCode(rawValue: 999)` prints `LoomCoreErrorCode(999)`; neither text contains a value bound to the failing statement; a bound FTS5 query and a bound JSON path that SQLite rejects do appear in SQLite's message (`no such column: …`, `bad JSON path: '…'`), which keeps the limit rule 50 states in view. The wording is SQLite's and was measured on 3.54.0 only, so this one assertion runs where `sqlite3_libversion_number()` is at least 3054000.
- `DecodeMessageTests` (rule 50): a sentinel value is stored and read back as the wrong type through each of the six sites of §3.20 (text as `UUID`, text as `TextDate`, an integer beyond `Int32`, a real beyond `Float`, a raw value without a case for a `String`-backed and an `Int`-backed enum; the `Int` site cannot fail where `Int` is 64 bits wide and is covered by review). Each throws `typeMappingFailed`, and `message`, `description` and `localizedDescription` do not contain the sentinel.
- `Database+ExecTests` additions: `execReturningChangeCount` for 0, 1, n rows; unaffected by a concurrent task's write (gate); after a two-row `DELETE`, a `CREATE TABLE` through it returns 2, which pins the documented limit of rule 35; its statement appears in `recordingExecutedSQL` once both PR 7 and PR 10 are in (rule 38); a script with `COMMIT` inside `transaction {}` throws `invalidScript`, the transaction is still open and rolls back cleanly; the same with `END` and `ROLLBACK`; `SAVEPOINT`/`ROLLBACK TO`/`RELEASE` in a script inside a transaction pass; the guard with and without tracking installed.
- `NullComparisonTests`: `col == nil`, `nil == col`, `col != nil` render `IS NULL`/`IS NOT NULL` at the top level of a predicate, inside `&&`, under `!`, and for a non-optional column; `column == optionalValue` binds the value. Plain optionals (requirement 13) are tested in a target of their own, `LoomCoreClientTests`, which depends on the `LoomCore` product and imports it without `@testable`, so that it resolves operators as a client does. Its matrix file compiles only if no comparison is ambiguous, which is the test: `x == nil`, `x != nil`, `nil == x` and `nil != x` for `Int?`, `String?`, `UUID?`, `Date?`, `Data?`, `Bool?`, `Double?`, an optional array, an optional dictionary and a `Bindable` type that is not `Equatable`, and the same four comparisons for the two-level forms `Int??`, `String??`, `UUID??`, `Date??`, `Data??`, `Bool??`, `Double??`, the `first` of a `[Int?]`, the subscript of a `[String: Int?]` and the optional of an optional of the type that is not `Equatable`. Each is written in `let`, a `map` closure, `print`, string interpolation, a tuple, an array literal, a dictionary literal and the subject of a `switch`, which give the comparison no `Bool` context, in `if`, `guard`, `-> Bool`, `filter` and `assert`, which give one, and inside Swift Testing's `#expect`. Each case that binds the comparison with `let` then passes that constant to a function that takes a `Bool`, so a comparison that became an expression fails to compile as well. A run-time case checks the values for two levels: for `Optional<Int?>.some(nil)`, `!= nil` is `true` and `== nil` is `false`, and for the outer `nil` the reverse. The triple optional is pinned in both directions (§3.12): for `x: Int???` the matrix holds `let isNil = x == nil` and `let has: Bool = x != nil`, both `Bool`, and a compile fixture (§12) holds `let has = x != nil` with `// expect-error: ambiguous use of operator '!='`. A toolchain that accepts that line fails the fixture, and the limit then goes from §3.12 and from §6.9 rule 43. The same file pins that a non-optional value compared with `nil` outside a `Bool` context is a `UnaryOperation` (§3.12). Overload ranking belongs to the compiler: the matrix was run on Swift 6.4.2 and must pass on the CI toolchain before PR 9 merges; if it does not, open question 12 is decided again.
- `InExpressionTests` additions: every row of the table of §3.13, for `in` and `notIn` and for `array:`, `values:` and `subquery:`, with the result type asserted (`InExpression<Int>` or `InExpression<Int?>`) and the rendered SQL and binder count; because the suite is built with `-warnings-as-errors`, a call that resolved to a deprecated overload fails the build. A mismatched element type produces the deprecation warning "the element type does not match the expression's value type" (compile fixture, §12).
- `LikeTests` additions: `like` on `String?`.
- `BindableTests` additions: `Int.NonNull`, `Int?.NonNull` and `Int??.NonNull` are all `Int` (a generic function constrained on `T.NonNull == Int` accepts the three); a `Bindable` struct and a raw-value enum declared in the test target get the default.
- `QuoteEscapingTests`: `quotedSQLIdentifier` on plain, quoted, unicode names; `ColumnExpression` and `FTS5Table` render identically before and after.
- `StatementHandleTests`: `isNull(at:)` for NULL and non-NULL columns; does not disturb a following typed read.
- `StatementStatisticsTests` (rule 38): counters for a miss, a hit, an eviction; a statement outside `cached {}` adds one to `prepares` on every call; two identical rounds of `cached { transaction { insert; transaction { query } } }` give the same `prepares` after the second as after the first and raise `cacheHits` by the number of caller statements, so the `BEGIN`, `SAVEPOINT`, `RELEASE` and `COMMIT` of the round are not counted; a script adds one per statement. `recordingExecutedSQL` returns texts in order and is empty for a body that runs nothing; the list of `transaction(kind: .immediate) { exec; transaction { exec; throw }; transaction { execReturningChangeCount } }` is exactly `BEGIN IMMEDIATE TRANSACTION`, the insert, `SAVEPOINT …`, the insert, `ROLLBACK TO SAVEPOINT …`, `RELEASE SAVEPOINT …`, `SAVEPOINT …`, the statement, `RELEASE SAVEPOINT …`, `COMMIT TRANSACTION`; `.deferred` and `.exclusive` record their `BEGIN` texts and a throwing outermost body records `ROLLBACK TRANSACTION`; a pragma helper records its `PRAGMA`; a script records one entry per statement, and a script that leaves a transaction open records the closing `ROLLBACK`; a statement that fails to prepare is neither recorded nor counted; a statement whose step fails is recorded, for an insert that violates a `UNIQUE` constraint through `exec` and through `execReturningChangeCount`, for the same insert inside `transaction {}`, where `ROLLBACK TRANSACTION` follows it, for the failing statement of a script, after which no later statement of the script appears, and on a second connection with a busy timeout of 0 for an insert and for `transaction(kind: .immediate)` while the first connection holds the write lock, where the list is the insert and `BEGIN IMMEDIATE TRANSACTION` and nothing after it; no entry contains a bound value. Scopes: the default scope records a child task and an unstructured `Task {}` and does not record a `Task.detached`; `allTasks: true` records the detached task; a default scope nested in either returns its own statements and they are also in the outer list; a second `allTasks` scope while one is open traps (exit test).
- `Database+OpenTests` additions: `open(url:readOnly:)` rejects writes with `.readOnly`, accepts reads, `foreign_keys`, `busy_timeout` and `synchronous`; `isReadOnly` is `true` for it, `false` for a normal open, `true` for a read-write open of a file without write permission, and throws after `close()`.
- `Database+HookDisciplineTests`: `ResourceStore.isDispatchingHook` is `true` inside each of the three connection callbacks and `false` after the statement returned; `close()` and `clearStatementCache()` called from inside `rowDidChange` trap in a debug build (exit test); a compile fixture shows that `try await db.exec(…)` inside `rowDidChange` is rejected, the callback being synchronous.
- `BusyTimeoutTests` (§3.16, two connections on a file): a blocked write returns `busy` after the timeout; a cancelled task returns within one back-off step and throws `CancellationError`, for a write statement and for `transaction(kind: .immediate)` waiting at `BEGIN`; a blocked write in a task that is not cancelled throws `.busy`; a task cancelled before it calls `transaction {}` throws `CancellationError`, its body does not run and a registered service sees no `transactionWillBegin`, while a nested `transaction {}` in a body whose task is cancelled meanwhile still opens its savepoint (rule 40); `getBusyTimeout` round-trips.

**Existing assertions that change.** PR 5 edits five assertions of the existing suite; they were found by reading the suite, PR 5 itself was not built. No PR that was built as a prototype needs to edit one. `Tests/LoomCoreTests/Utilities/ErrorTests.swift:18–24` builds `LoomError.sqlite(999, …)` and expects the raw value 999; with rule 25 the stored primary code is `999 & 0xFF`, which is 231, so the test takes an unknown value below 256, and a second case pins the masking. Four tests compare a decode message verbatim and take the texts of §3.20: `Bindable/Bindable+NumbersTests.swift:207` (`Float`), `Bindable/ColumnDecodingTests.swift:177` (`Int32`), `Bindable/Bindable+TextDateTests.swift:204` and `Bindable/Bindable+UUIDTests.swift:142`. A copy of LoomCore 1.0.1 with the changes of PRs 1 to 4, 6 to 10 and 12 built as prototypes, without the `directAccess` re-installation of rule 11 and without the busy handler, passes the 625 existing tests unchanged; so does the same copy with `BEGIN` wrapped as rule 40 says. The busy handler of PR 11 was not built.

Two rules have no test of their own. Rule 6's failure after the commit hook needs an I/O error or a full disk, which the system library produces only under a fault-injecting VFS; registering one is process-wide state the parallel suites cannot share. The consumer side of that sequence is tested where it is consumed, with direct calls of `connectionWillCommit()` and `connectionDidRollback()`: `ChangeTrackerTests` in `07` §11 ("commit hook followed by rollback", "`COMMIT` that fails before the hook") and `LiveTransactionTests` in `08` §11. Rule 33's second check cannot be reached while rule 31 works, because no statement that passes the authorizer ends a transaction and reports success; it stays because it costs one comparison.

## 12. PR sequence and documentation

| PR | Items | Depends on |
|---|---|---|
| 1 | §3.11 `assumeIsolated`, §3.10 `service(_:)`, `close()` → `shutdown()`, the failed-rollback path | — |
| 2 | §3.1 hooks, `usesChangeTracking`, teardown in `ResourceStore.close`, savepoint callbacks | PR 1 |
| 3 | §6.2 authorizer with the drop exemption, §3.2 region recording | PR 2; PR 10 for the tests that count prepares |
| 4 | §3.14 script guard | PR 3 (shares the authorizer) |
| 5 | §3.3 extended codes, §3.19 error descriptions and the `LoomCoreErrorCode` name table, §3.20 decode-failure messages; the five existing assertions named in §11 | — |
| 6 | §3.4 pragmas including `legacy_alter_table` and the optional `ForeignKeyInfo.to`, §3.8 `isInTransaction` | — |
| 7 | §3.5 change count, §3.6 quoting, §3.7 NULL probe | — |
| 8 | §3.9 read-only open, `isReadOnly` | — |
| 9 | §3.12 `SQLNull` operators with the eight `Optional` overloads, §3.13 typed `in` and `like`, §3.17 alias, §3.21 `Bindable.NonNull` | — |
| 10 | §3.15 statistics and `recordingExecutedSQL` with `allTasks:` | — (it and PR 7 share one line: rule 38, PR order) |
| 11 | §3.16 cancellable busy wait with the changes to `withInterruptOnCancellation` and `BEGIN` (rule 40); busy-wait documentation fix (the fix ships even if the handler does not) | — |
| 12 | §3.18 `LoomCoreShims` target with its module map, the include path in `.bin/doc-check.swift`, and the double-quoted-string flags | — |

Loom's phases depend on PRs 1–10 and 12 (`13` Phase 0). PR 11 is recommended.

Some tests of §11 need tooling LoomCore does not have. The PR that first needs a piece adds it (requirement 14):

| PR | Adds to the tests and to CI |
|---|---|
| 1 | The way to make `ROLLBACK` fail, for the failed-rollback test: an authorizer that denies `ROLLBACK`, installed on the handle through `@testable` access (§11 `Database+HookTeardownTests`). No existing test reaches that path. |
| 2 | **Compile fixtures.** A directory `Tests/CompileFixtures/` that belongs to no SwiftPM target, so `swift build --build-tests -Xswiftc -warnings-as-errors` never compiles it. Each fixture is one Swift file whose first line is `// expect-error: <text>` or `// expect-warning: <text>`. A script `.bin/compile-fixtures` builds the package and type-checks each fixture on its own against the built module, with the compiler arguments of `.bin/doc-check.swift`. A fixture passes when the compiler's output contains the text and, for `expect-error`, the compile fails, or for `expect-warning`, it succeeds. CI runs the script as a step after "Doc check". The first fixture is the hook that awaits (§11 `Database+HookDisciplineTests`); the compiler reports "'async' call in a function that does not support concurrency". |
| 2 | **Address Sanitizer.** A CI step `swift test --sanitize=address --filter HookTeardownTests`, which builds the tests a second time with the sanitizer. |
| 2 | **Exit tests.** The traps of §11 (`Database+HookDisciplineTests`, and in PR 10 the second `allTasks` scope) use Swift Testing's `#expect(processExitsWith: .failure)`, which needs the Swift 6.2 toolchain or later. The tests are enclosed in `#if compiler(>=6.2)`, because the manifest's tools version is 6.0. That the CI toolchain (Xcode 26.4.1) runs them is to be confirmed in PR 2; it was not available for this check. |
| 9 | The test target `LoomCoreClientTests` for the plain-optional matrix (§11 `NullComparisonTests`), and two fixtures in `Tests/CompileFixtures/`: the ambiguous `!= nil` on a triple optional, and the deprecation warning of a mismatched `in`. A deliberate use of a deprecated overload cannot live in a test target, where the warning is an error. |
| 12 | `Sources/LoomCoreShims/include/module.modulemap` and the include path in `.bin/doc-check.swift` (§3.18); `.bin/compile-fixtures` takes the same include path. |

Checked on a copy with Swift 6.4.2: a fixture file type-checked alone against the built module gives the diagnostic quoted for each of the three fixtures (the hook that awaits, the mismatched `in`, the triple optional), the exit test for `close()` inside `rowDidChange` passes, and the hook and teardown tests are clean under `--sanitize=address`.

Documentation updates in LoomCore: `README.md` "Services" (new hooks, opt-in, savepoint callbacks, ordering, `close()` shutting services down), a new DocC article "Change Hooks and Read Regions", `llms.txt` constraints bullets (hooks run inside `sqlite3_step`; the authorizer disables the truncate optimisation while an opted-in service exists; `directAccess` and hooks; `== nil`), the pragma list, the `exec` section (`execReturningChangeCount`, script guard), the error section (`sqliteExtended`, the new descriptions, the decode messages without values), the pragma section (`legacy_alter_table`, the double-quoted-string flags and why Apple's defaults matter, `ForeignKeyInfo.to`), and the busy-timeout warning. `.bin/doc-check` must pass on the new snippets, and after PR 12 it needs the include path of §3.18 to pass at all. The `== nil` bullet says that plain Swift optionals of one and two levels keep Swift's comparison and names the optional nested three or more levels deep as the case that needs a type annotation (§3.12).

### Open questions

1. **Opt-in granularity.** Chosen: a class-level `usesChangeTracking`. Alternative: explicit `enableChangeTracking()`/`disableChangeTracking()` calls with a counter; more flexible, but a service could forget to balance them.
2. **Savepoint callbacks vs Loom-side depth tracking.** Chosen: callbacks (three one-line additions). Alternative: none, accepting one spurious refetch per rolled-back savepoint.
3. **Untyped `in` overloads: deprecate or remove.** Chosen: deprecate in 1.1, remove in 2.0. Removing them now would make a mismatched `IN` an error immediately, at the price of a source break in a minor release. Decided (project owner, 2026-12-24): deprecate in 1.1.0, remove in 2.0.
4. **`preupdate_hook`.** Roadmap. The gate is the SDK header, not the library: both measured libraries, 3.54.0 on macOS 27 and 3.43.2 in the iOS 18.6 simulator runtime, are compiled with the hook and export the symbol, but `sqlite3.h` does not declare the function (`07` §10, `07` §12 Q4). Proposed default: not used until the header declares it for every deployment target.
5. **`sqlite3_trace_v2`.** Roadmap for `10` §12 tracing; `recordingExecutedSQL` covers tests without it.
6. **Should `open(url:)` switch to `sqlite3_open_v2` with explicit flags?** Proposed default: no in 1.1.0 (rule 39). `sqlite3_open` and `sqlite3_open_v2` with `READWRITE | CREATE` behave the same, so the switch buys nothing now and would touch the path every existing caller uses. Revisit when a further flag is needed.
7. **`ForeignKeyInfo.to` as `String?`.** Chosen: change the type; of the two changes of 1.1.0 that can stop correct code from compiling it is the one ordinary code meets (rule 45). Alternative that keeps source compatibility: leave `to: String`, return `""` for the shorthand form, and add `toColumn: String?`. Rejected as the default because an empty string is a sentinel a caller can compare against a column name without noticing. Confirmed by the project owner on 2026-12-24.
8. **Should LoomCore turn double-quoted string literals off by default?** Chosen: no. It would change the meaning of statements existing LoomCore users already ship. LoomCore exposes the switch and Loom, which is new, sets it (`10` §6.1).
9. **JSON decoding errors.** `JSONBindable` lets `DecodingError` and `EncodingError` through (`Bindable/JSONBindable.swift:35`, `:64`). Chosen: unchanged; Loom documents both types (`11` §6.3). Alternative: wrap them in `LoomError.core(.typeMappingFailed)` with the coding path, which is a behaviour change for existing callers. Foundation's `debugDescription` for these errors can quote a JSON value, which is why rule 50 names them as outside its promise.
10. **Decode messages without the value (§3.20).** Chosen: remove the value from the six messages. Alternative: keep LoomCore's texts and have Loom scope its own promise to the texts it composes; rejected as the default because `LoomError`'s message becomes `localizedDescription` in the same release (§3.19), which is exactly the text applications log. A caller who wants the offending value reads the column again as the type it is stored in. Confirmed by the project owner on 2026-12-24.
11. **Declare each comparison operator once over `NonNull`.** LoomCore's `==`, `!=`, `<`, `>`, `<=`, `>=` have several overloads each for the optional and non-optional combinations, which is what makes a closure of more than five operator comparisons expensive to type-check (`03` §6.5, `03` §12 Q9). Declared once each with the constraint of §3.21 they type-check in linear time (measured on a copy: the 625 tests pass, eight `||`-joined comparisons take 8 ms and 24 take 17 ms, and 22 public declarations become 6). Proposed default: not in 1.1.0. It replaces public declarations that existing code resolves against, and Loom's named methods already give long predicates a cheap spelling.
12. **How plain Swift optionals keep their own `== nil` (§3.12).** Chosen: eight overloads on `Optional where Wrapped: Bindable` that take the standard library's `_OptionalNilComparisonType`, four over `Wrapped?` and four over `Wrapped??`. They cost nothing at a call site and little in the type checker: on Swift 6.4.2, predicates of five to eight `==`, `!=` and ordering comparisons on `ColumnExpression`s joined by `&&` type-check between 0.8 per cent faster and 4.0 per cent slower with the eight than without any, and between 0.8 per cent faster and 3.5 per cent slower with the first four alone; the slower end is predicates that compare with integer literals, and the spread between runs of one variant was up to 3.3 per cent. They rest on an underscored standard-library name and on the compiler's overload ranking, which the matrix of §11 has to confirm on each toolchain. They leave one gap, `!= nil` outside a `Bool` context on an optional nested three or more levels deep (§3.12, §6.9 rule 43); a third set over `Wrapped???` would move the gap one level and was not built. Alternative 1: stop at the four over `Wrapped?`. Then `!= nil` outside a `Bool` context is ambiguous for an optional of an optional as well, which ordinary code writes (`let has = cache[key] != nil` for a `[String: Int?]`, `values.first != nil` for a `[Int?]`), and for a wrapped type that is not `Equatable` such a comparison becomes an expression. Alternative 2: declare the `SQLNull` operators on a marker protocol that only expression nodes adopt, so that they never apply to a value; then a custom `Expression` type that forgets the marker silently gets Swift's `Optional == nil`, the constant `false`, which is the defect §3.12 exists to remove. Two further shapes were tried on a reduction and change nothing: a fifth overload `!= (Wrapped?, Wrapped?)` for an `Equatable` wrapped type, and `Bool`-returning operators on a protocol that only `Optional` adopts. Decided (project owner, 2026-12-24): the eight overloads.
