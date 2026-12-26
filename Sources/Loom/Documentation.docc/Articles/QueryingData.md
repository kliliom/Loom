# Querying Data

Build typed `SELECT` statements from a record type, with filters, projections, joins and aggregates, and run them as fetches, counts, bulk updates and bulk deletes.

## Overview

A query starts from a record type and is refined by clause methods. Nothing touches the database until an execution method is called:

```swift
let user = try await db.require(User.self, id: User.ID(rawValue: 1))

let files = try await db.from(UserFile.self)
  .where { $0.userID == user.id && $0.size > 1024 }
  .order(\.size, .desc)
  .limit(20)
  .fetch()                                  // [UserFile], file and attributes loaded

let sizes = try await db.from(UserFile.self)
  .select(\.size, \.count)
  .where { $0.size > 1024 }
  .fetch()                                  // [(Int, Int)]
```

The first fetch executes this statement (rendered SQL is shown throughout in normalised form: whitespace collapsed, no space inside parentheses):

```sql
SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count"
FROM "user_file"
WHERE (("user_file"."user_id" = ?) AND ("user_file"."size" > ?))
ORDER BY "user_file"."size" DESC LIMIT ?
```

Four properties hold for every query:

- **A query is a value.** Every clause method returns a new query. ``Query`` and the joined query types are `Sendable` structs; they can be stored, passed between actors and executed more than once.
- **Clause order is free.** `select(…).where { … }` and `where { … }.select(…)` describe the same statement. The one constraint is that a clause over a joined table comes after the join that adds the table.
- **Values are bound, identifiers are quoted.** A value never appears in the SQL text, and every column is rendered with its table name. The text of a query shape is therefore constant while its values change, which is what the statement cache relies on.
- **Mistakes are compile errors.** A misspelt column, a comparison between two value types, a comparison between the ids of two entities and a predicate over a relationship property do not compile.

The closures passed to clause methods receive the generated `Columns` namespace of each table (see <doc:ModelsAndMacros>). A closure is called once, inside the clause method, and only the expression it returns is kept. It is neither `@escaping` nor `@Sendable`, so it may capture anything, including actor-isolated and non-`Sendable` state.

## Starting a query

There are two starting points, and they differ in whether the query knows its database.

``Database/from(_:)`` returns a *bound* query: it carries the database and executes on it.

``Record/all()`` returns an *unbound* query. It is a description only and needs a database when it is executed, passed as `on:`:

```swift
let large = UserFile.all().where { $0.size > 1024 }   // no database involved

let rows = try await large.fetch(on: db)
let count = try await large.fetchCount(on: db)
```

Executing an unbound query without `on:` throws ``LoomORMError/unboundQuery``. A bound query executed with `on:` uses the argument, not the database it was created from.

Unbound queries are what a repository-independent helper returns, what a `ViewDefinition.query` takes (below) and what subqueries are usually built from. Inside a repository, `all()` returns a query bound to the repository's database (<doc:Repositories>).

Both forms accept tables and views. `db.from(CustomerEvent.self)` reads the view `v_custom_data`.

## Filtering with where

`where` takes a closure that returns a `Bool` expression over the columns:

```swift
let user = try await db.require(User.self, id: User.ID(rawValue: 1))

let mine = db.from(UserFile.self).where { $0.userID == user.id }
let big = mine.where { $0.size > 1024 }          // adds a predicate; `mine` is unchanged
```

Several `where` calls are folded with `AND` in call order. Two calls render exactly the text of one closure that joins the same predicates with `&&`, so both spellings share one prepared statement:

```sql
SELECT … FROM "user_file" WHERE (("user_file"."user_id" = ?) AND ("user_file"."size" > ?))
```

A predicate that is a disjunction keeps its own parentheses inside the fold: `.where { a || b }.where { c }` renders `((a OR b) AND c)`.

Relationship properties are not columns. `db.from(UserFile.self).where { $0.file.isNull() }` does not compile; filter on the foreign-key column (`$0.fileID`) or join the table.

## Operators and NULL

Predicates are LoomCore expressions. The operators come from LoomCore and work on columns, values and other expressions:

| Swift | SQL |
|---|---|
| `==`, `!=`, `<`, `>`, `<=`, `>=` | `=`, `<>`, `<`, `>`, `<=`, `>=` |
| `&&`, `\|\|`, `!` | `AND`, `OR`, `NOT` |
| `+`, `-`, `*`, `/`, `%` | the same arithmetic operators |
| `column == nil`, `column != nil` | `IS NULL`, `IS NOT NULL` |
| `.isNull()`, `.isNotNull()` | `IS NULL`, `IS NOT NULL` |
| `.like(pattern)` | `LIKE ?` |
| `.in(array:)`, `.in(values:)`, `.notIn(array:)`, `.notIn(values:)` | `IN (?, ?, …)`, `NOT IN (…)` |
| `.ifNull(fallback)` | `IFNULL(…)` |

Loom adds `is`/`isNot`, `between`, `in` over a subquery, and a named method for each comparison operator (next section).

Both sides of a comparison must have the same value type, optional or not. Mixed numeric types do not compare (an `Int` column against an `Int64` value): convert the Swift value, not the column. Arithmetic needs a non-optional numeric column; on a nullable one write `$0.count.ifNull(0) + 1`.

### NULL

A `nil` literal in a comparison means `IS NULL` or `IS NOT NULL`. No predicate renders `= NULL`, which in SQL is never true. The examples in this section use a model with a nullable column:

```swift
@Table
struct Profile {
  typealias RawID = Int
  var id: ID
  var nick: String?
}

let nick: String? = nil

let unnamed = db.from(Profile.self).where { $0.nick == nil }       // ("profile"."nick" IS NULL)
let named = db.from(Profile.self).where { $0.nick != nil }         // ("profile"."nick" IS NOT NULL)
let same = db.from(Profile.self).where { $0.nick.is(nick) }        // ("profile"."nick" IS ?)
let equal = db.from(Profile.self).where { $0.nick == nick }        // ("profile"."nick" = ?)
```

The last two lines differ when the *value* is `nil` at run time:

| Intent | Write | Renders |
|---|---|---|
| column is NULL | `$0.nick == nil` or `$0.nick.isNull()` | `("profile"."nick" IS NULL)` |
| column is not NULL | `$0.nick != nil` or `$0.nick.isNotNull()` | `("profile"."nick" IS NOT NULL)` |
| equal to a value that is never `nil` | `$0.nick == "ada"` | `("profile"."nick" = ?)` |
| equal to an optional value, `nil` meaning "is NULL" | `$0.nick.is(nick)` | `("profile"."nick" IS ?)` |
| equal to an optional value, `nil` meaning "match nothing" | `$0.nick == nick` | `("profile"."nick" = ?)` |

`$0.nick == nick` with a `nil` value binds NULL and matches no row. That is SQL's meaning of `=`, and Loom keeps it because the SQL text of a query must not depend on its values. `is(_:)` and `isNot(_:)` are SQL's null-safe `IS` and `IS NOT`: `NULL IS NULL` is true. They accept a value or another expression of the same value type.

### BETWEEN and IN

```swift
let ids: [File.ID] = []

let ranged = db.from(UserFile.self).where { $0.size.between(1, 100) && $0.fileID.in(array: ids) }
```

```sql
SELECT … FROM "user_file" WHERE (("user_file"."size" BETWEEN ? AND ?) AND ("user_file"."file_id" IN (?, ?, ?)))
```

`between(_:_:)` binds both bounds and is inclusive, as in SQL. On an optional column it takes non-optional bounds, and NULL does not match.

`in(array:)` renders one `?` per element (the SQL above is for three ids), so arrays of different lengths are different statements and different entries of the statement cache. An empty array renders a predicate that is always false. For long or highly variable lists prefer a subquery (below) or ``Database/find(_:ids:)``, which pads its lists to a few fixed sizes.

### Typed identifiers

A comparison between two id columns or values compiles only when both identify the same entity:

```swift
let user = try await db.require(User.self, id: User.ID(rawValue: 1))

let owned = db.from(UserFile.self).where { $0.userID == user.id }   // User.ID with User.ID
```

`$0.userID == file.id`, with a `File.ID` on the right, is a compile error, and so is `$0.userID.eq(file.id)`. `in` against a subquery follows the same rule. `in(array:)` with an array of another entity's ids still compiles in LoomCore 1.x, with the deprecation warning "the element type does not match the expression's value type". See <doc:Identifiers>.

## Named comparisons and the type-checker budget

Each comparison operator and both connectives have a named method that builds the same expression and renders the same SQL:

| Operator | Method |
|---|---|
| `==`, `!=` | `eq(_:)`, `neq(_:)` |
| `<`, `>`, `<=`, `>=` | `lt(_:)`, `gt(_:)`, `lte(_:)`, `gte(_:)` |
| `&&`, `\|\|` | `and(_:)`, `or(_:)` |

```swift
let user = try await db.require(User.self, id: User.ID(rawValue: 1))

let query = db.from(UserFile.self).where {
  $0.size.gt(1024).or($0.count.eq(0)).and($0.userID.neq(user.id))
}
```

```sql
SELECT … FROM "user_file"
WHERE ((("user_file"."size" > ?) OR ("user_file"."count" = ?)) AND ("user_file"."user_id" <> ?))
```

The methods exist for the Swift type checker. Each operator has several generic overloads in LoomCore, and the compiler multiplies the candidates of every operator in an expression. Each named method has exactly one declaration, so there is nothing to choose and the cost grows linearly with the length of the predicate.

The rule to follow:

- **At most five comparisons written with operators in one closure.** Every further operator comparison in the same closure multiplies the time to type-check it by about four, whichever way the comparisons are joined. Around nine the compiler gives up with "the compiler is unable to type-check this expression in reasonable time".
- **Any number written with the named methods.** Only operator comparisons count towards the five; named and operator comparisons may be mixed, and named comparisons may be joined with `&&` and `||` as well as with `and` and `or`.

A longer predicate is written in one of three ways, all rendering the same conditions:

```swift
// 1. A conjunction: split it over several where calls. The costs add up instead of multiplying.
let split = db.from(UserFile.self)
  .where { $0.size > 0 && $0.size < 4096 && $0.count > 0 }
  .where { $0.count < 100 && $0.size != 512 && $0.count != 7 }

// 2. A disjunction cannot be split: name the comparisons.
let named = db.from(UserFile.self).where {
  $0.size.lt(10).or($0.count.lt(10)).or($0.size.eq(512)).or($0.count.eq(7))
    .or($0.size.gt(4096)).or($0.count.gt(100))
}

// 3. Or bind parts to constants inside the closure, at most five operator comparisons each.
let bound = db.from(UserFile.self).where { columns in
  let small = columns.size < 10 || columns.count < 10 || columns.size == 512
  let large = columns.size > 4096 || columns.count > 100 || columns.count == 7
  return small || large
}
```

Three things differ from the operators:

- `and` and `or` have no precedence between them. A chain nests in call order: `a.or(b).and(c)` is `((a OR b) AND c)`, whereas `a || b && c` groups the `AND` first.
- The `nil` literal is not accepted: `$0.size.eq(nil)` does not compile ("generic parameter 'R' could not be inferred"). Test for NULL with `isNull()`, `isNotNull()` or `== nil`, and use `is(_:)` for an optional value that should match NULL rows. `eq` with an optional *value* that is `nil` at run time binds NULL and matches nothing, as `==` does.
- An implicit member needs its type written: `$0.kind.eq(Kind.archived)`, not `.eq(.archived)`.

The argument is a value or an expression whose value type is the receiver's, its optional or its wrapped type, so a left-joined (optional) column compares with a plain value and a column compares with a column: `$0.id.eq($1.userID)`. Typed ids follow the rule of the operators.

## Ordering, paging and distinct rows

```swift
let page = try await db.from(UserFile.self)
  .order(\.size, .desc)
  .order(\.id)
  .limit(20)
  .offset(40)
  .fetch()
```

```sql
SELECT … FROM "user_file" ORDER BY "user_file"."size" DESC, "user_file"."id" ASC LIMIT ? OFFSET ?
```

- `order(_:_:nulls:)` takes a key path to a column of the first table, a ``SortDirection`` (default `.asc`) and an optional ``NullOrdering``, which renders `NULLS FIRST` or `NULLS LAST`. Repeated calls append terms.
- `order { … }` takes a closure returning an array of ``Ordering`` values, for expressions and for columns of joined tables: `.order { [$0.size.desc(), $1.path.asc(nulls: .last)] }`.
- `limit(_:)` and `offset(_:)` bind their counts. An `offset` without a `limit` renders `LIMIT -1 OFFSET ?`.
- `distinct()` renders `SELECT DISTINCT`.

SQLite returns rows in no guaranteed order without `ORDER BY`. A paged query needs an ordering that is total, which usually means ending it with the key.

## Projections with select

`select` changes the row type of the query. It takes key paths to columns of the first table, or a closure returning one expression or a tuple of expressions:

```swift
let sizes = try await db.from(UserFile.self).select(\.size).fetch()                  // [Int]
let pairs = try await db.from(UserFile.self).select(\.size, \.count).fetch()         // [(Int, Int)]
let totals = try await db.from(UserFile.self).select { $0.size * $0.count }.fetch()  // [Int]
let mixed = try await db.from(UserFile.self)
  .select { ($0.id, $0.size + 1, $0.count) }
  .fetch()                                                                           // [(UserFile.ID, Int, Int)]
```

- **One selection yields the value itself**, not a one-element tuple. `select(\.size)` is a `Query<UserFile, Int>`.
- **Two or more yield a tuple** of the value types, in order.
- `select()` with no selection does not exist.
- Every selected value type must be `Bindable`, because that is how it is decoded. An optional value decodes NULL as `nil`.
- A projection yields the *column's* value type. For a property stored through a representation (`@Column(as: TextDate.self) var createdAt: Date?`), `select(\.createdAt)` gives `TextDate?`; its `value` is the `Date`. Whole-record fetches convert for you.
- **Projections never load relationships.** `select(\.file)` does not compile, because a relationship is not a column.
- A later `select` replaces an earlier one.

Tuples are not `Equatable`, which matters for observation: a single-value projection is deduplicated when observed, a tuple projection is not (see <doc:ObservingChanges>).

## Aggregates and grouping

LoomCore's aggregate functions are methods on expressions (`sum()`, `min()`, `max()`, `avg()`, `count(distinct:)`) and are selected like any other expression. `group(by:)` takes a closure returning the grouping expressions, and `having` filters the groups:

```swift
let perUser = try await db.from(UserFile.self)
  .select { ($0.userID, $0.size.sum()) }
  .group { [$0.userID] }
  .having { $0.size.sum() > 10 }
  .fetch()                                    // [(User.ID, Int?)]
```

```sql
SELECT "user_file"."user_id", SUM("user_file"."size") FROM "user_file"
GROUP BY "user_file"."user_id" HAVING (SUM("user_file"."size") > ?)
```

Repeated `group(by:)` calls append terms to one `GROUP BY`; repeated `having` calls fold with `AND`, like `where`.

The value types follow SQL. `sum()`, `min()` and `max()` of a column of type `T` have the value type `T?`, because the aggregate of no rows is NULL. `avg()` is `Double?` and `count()` is `Int`. An aggregate without `group(by:)` returns exactly one row, also when no row matches:

```swift
let total = try await db.from(UserFile.self).select { $0.size.sum() }.fetchOne()   // Int??
```

Here the outer optional is `fetchOne`'s "no row" and the inner one is the NULL of an empty sum; `fetch()` returns `[Int?]` with one element.

### Aggregates over optional columns

The aggregate wraps the column's value type as it is. Over a column that is already optional, which includes every column of a left-joined table, the value type becomes `T??`:

```swift
let query = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }

// $1.size is a ColumnExpression<Int?> after the left join, so $1.size.sum() has the value type Int??.
let busy = query.group { user, _ in [user.id] }.having { $1.size.sum().gt(10) }
let sums = query.select { ($0.name, $1.size.ifNull(0).sum()) }.group { user, _ in [user.id] }   // (String, Int?)
```

Two consequences:

- The comparison operators do not accept the doubled optional: `$1.size.sum() > 10` does not compile there. The named comparisons do (`$1.size.sum().gt(10)`), because they compare the non-optional types underneath.
- To select such an aggregate with a plain `T?` row type, remove the inner optional first: `$1.size.ifNull(0).sum()`.

## Joins

`join` and `leftJoin` add a table. The `on` closure receives the namespaces of every table already in the query, then the joined table's, as separate parameters:

```swift
let paths = try await db.from(UserFile.self)
  .join(File.self) { $0.fileID == $1.id }
  .where { $1.path.like("/tmp/%") }
  .select { ($0.id, $1.path) }
  .fetch()                                    // [(UserFile.ID, String)]
```

```sql
SELECT "user_file"."id", "file"."path" FROM "user_file"
JOIN "file" ON ("user_file"."file_id" = "file"."id") WHERE ("file"."path" LIKE ?)
```

### The query type changes with every join

There is one query type per number of tables. Joining returns the next one, and every later closure is checked against exactly the tables joined so far:

| Type | Closure parameters | Row of `selectAll()` |
|---|---|---|
| `Query<From, Row>` | `(From.Columns)` | unavailable |
| `Query2<From, J1, Row>` | `(From.Columns, J1.Columns)` | `(From, J1)` |
| `Query3<From, J1, J2, Row>` | three namespaces | `(From, J1, J2)` |
| `Query4<From, J1, J2, J3, Row>` | four namespaces | `(From, J1, J2, J3)` |
| `Query5<From, J1, J2, J3, J4, Row>` | five namespaces | `(From, J1, J2, J3, J4)` |

A chain is one expression and its type is inferred; these names are rarely written. **A query joins at most four tables**, five in all. A fifth `join` does not compile ("a query joins at most 4 tables; use a view or raw SQL for more"). Queries over more tables go through a `@View` or raw SQL.

The joined types have every clause the unjoined ``Query`` has (`where`, both forms of `order`, `group(by:)`, `having`, the four forms of `select`), each with one more closure parameter per joined table. Because these are ordinary multi-parameter closures, two rules of Swift apply:

- A closure that uses anonymous parameters must mention the highest-numbered one. After one join, `{ $0.size > 1 }` does not compile ("contextual closure type … expects 2 arguments, but 1 was used in closure body"). Name the parameters and discard the unused ones, `{ userFile, _ in userFile.size > 1 }`, or write the clause before the join.
- The key-path forms of `select` and `order` address columns of the first table only. Use the closure forms for columns of joined tables.

A join keeps the row type: without a `select`, a joined query still returns whole `From` records, with their relationships loaded. The join then only filters.

### Whole records from several tables

`selectAll()` returns one record per table as a tuple, in join order:

```swift
let pairs = try await db.from(UserFile.self)
  .join(File.self) { $0.fileID == $1.id }
  .selectAll()
  .fetch()                                    // [(UserFile, File)]
```

Records fetched as part of a tuple do not have their relationships loaded.

### Left joins

`leftJoin` types the joined record as `Optional` and lifts its columns to optional types in every later clause:

```swift
let rows = try await db.from(User.self)
  .leftJoin(UserFile.self) { $0.id == $1.userID }
  .selectAll()
  .fetch()                                    // [(User, UserFile?)]

let idle = try await db.from(User.self)
  .leftJoin(UserFile.self) { $0.id == $1.userID }
  .where { $1.id == nil }                     // users without files
  .fetch()                                    // [User]
```

```sql
SELECT "user"."id", "user"."name" FROM "user"
LEFT JOIN "user_file" ON ("user"."id" = "user_file"."user_id") WHERE ("user_file"."id" IS NULL)
```

- After the join, the namespace of the joined table is a ``NullableColumns``. Every column reads as `ColumnExpression<V?>`; a column that is already optional keeps its type, so there is no `V??`. `$1.size` above is a `ColumnExpression<Int?>` and projects as `Int?`.
- Inside the `on` closure of the `leftJoin` call itself, the new table's columns have their declared types, because the predicate is evaluated before the join pads the row with NULL. Tables left-joined earlier appear lifted there too.
- Arithmetic on a lifted column needs `ifNull`: `$1.size + 1` does not compile, `$1.size.ifNull(0) + 1` does.
- **A left-joined record decodes as `nil` exactly when every one of its columns is NULL in the row.** A row that carries a value in any column of the record is decoded, or fails as a direct fetch of that record would; it is never reported as "no match". For every table with a primary key or a `NOT NULL` column the rule is exact, because only the padding of the join can make all its columns NULL. The one case it cannot tell from "no match" is a matched row whose columns are all NULL, which a table without a key and with only nullable columns, or a view, can hold. A record that must be told apart needs a primary key or one `NOT NULL` column.

### Aliases and self-joins

Every table of a query has a qualifier: its alias when one is given, otherwise its table name. Joining a table the query already contains needs an alias:

```swift
let siblings = try await db.from(Attributes.self)
  .join(Attributes.self, as: "other") { $0.userFileID == $1.userFileID && $0.id != $1.id }
  .select { ($0.key, $1.key) }
  .fetch()                                    // [(String, String)]
```

```sql
SELECT "attributes"."key", "other"."key" FROM "attributes" JOIN "attributes" AS "other"
ON (("attributes"."user_file_id" = "other"."user_file_id") AND ("attributes"."id" <> "other"."id"))
```

Qualifiers must be distinct within a query, compared without regard to ASCII case, which is how SQLite compares them. `join` and `leftJoin` check this when they are called and stop the program with a precondition failure that names the qualifier and the fix (`join(_:as:on:)`). It is a precondition and not a thrown error because the outcome depends only on the source text of the query: the same call fails every time, also in a test that merely builds the query. An alias computed at run time is subject to the same check.

## Subqueries

A query whose row is a single `Bindable` value has a `subquery` property, an expression that renders `(SELECT …)`. `in(_:)` and `notIn(_:)` take it:

```swift
let namedA = User.all().select(\.id).where { $0.name.like("a%") }

let files = try await db.from(UserFile.self)
  .where { $0.userID.in(namedA.subquery) }
  .fetch()
```

```sql
SELECT … FROM "user_file"
WHERE ("user_file"."user_id" IN (SELECT "user"."id" FROM "user" WHERE ("user"."name" LIKE ?)))
```

The subquery's row type must equal the column's value type, or its wrapped type for an optional column, so a `User.ID` column accepts only subqueries that select `User.ID`. A query that selects two columns has no `subquery`. The subquery is rendered when `subquery` is read and carries its own bound values; whether it was made from a bound or an unbound query makes no difference, it runs as part of the outer statement.

## Executing a query

| Method | Returns | Statement |
|---|---|---|
| `fetch(on:)` | `[Row]` | the `SELECT` |
| `fetchOne(on:)` | `Row?`, the first row or `nil` | the `SELECT` with a literal `LIMIT 1` |
| `fetchCount(on:)` | `Int` | `SELECT COUNT(*) …` |
| `observe(on:)` | a `ValueObservation<[Row]>` | re-runs `fetch` after commits; see <doc:ObservingChanges> |
| `statement()` | the rendered `SQLStatement`, without executing | none |

The three fetch methods are `async`, run on `DatabaseActor` and can be called from any actor. Rows are `Sendable` values.

**Relationships.** A fetch of whole records (no `select`, no `selectAll`) loads the relationships of the records, one level deep, as <doc:Relationships> describes. The `SELECT` and the loading statements see one snapshot: outside a transaction they run inside a deferred transaction of their own, and inside a transaction of the calling task they run in it as they are. `excludingRelationships()` skips the loading and leaves the properties at `nil` and `[]`.

**fetchOne.** Replaces any `limit` of the query with the literal `1` and keeps a bound `offset`: `order(\.id).limit(20).offset(2).fetchOne()` executes `… ORDER BY "user_file"."id" ASC LIMIT 1 OFFSET ?` and returns the third row. The query value itself is unchanged.

**fetchCount.** Returns the number of rows `fetch()` returns for the same query, whatever its clauses. It has two renderings:

```swift
let matching = try await db.from(UserFile.self).where { $0.size > 0 }.fetchCount()
let users = try await db.from(UserFile.self).select(\.userID).distinct().fetchCount()
```

```sql
SELECT COUNT(*) FROM "user_file" WHERE ("user_file"."size" > ?)
SELECT COUNT(*) FROM (SELECT DISTINCT "user_file"."user_id" FROM "user_file")
```

The short form is used for a query of whole records (`selectAll()` included) without `GROUP BY`, `HAVING`, `DISTINCT`, `LIMIT` or `OFFSET`; joins are kept and `ORDER BY` terms are left out. Every other query, which includes every `select`, is wrapped, because the short form would count the wrong thing for it: `select { $0.size.sum() }.fetchCount()` is 1, the one row the aggregate returns, not the number of rows in the table.

**statement().** Renders the `SELECT` for logging and tests and needs no database. `statement().sql` is the text as LoomCore's builder joins it, with a space around every fragment; `normalizedSQL(_:)` from the `LoomTesting` module turns it into the form shown in this article.

A query SQLite rejects fails when it is executed, with LoomCore's `LoomError`: `having` without `group(by:)` on whole records, for example ("HAVING clause on a non-aggregate query"). Cancelling the task interrupts the running statement and throws `CancellationError`.

## Bulk updates and deletes

A query over one table, without a projection, can update or delete every row its predicate matches in one statement. Both return the number of rows affected:

```swift
let user = try await db.require(User.self, id: User.ID(rawValue: 1))

let updated = try await db.from(UserFile.self)
  .where { $0.userID == user.id }
  .update {
    $0.set(\.count, to: $0.count + 1)
    $0.set(\.size, to: 0)
  }

let cleared = try await db.from(UserFile.self).where { $0.size == 0 }.update(\.count, to: 0)

let deleted = try await db.from(Attributes.self).where { $0.key.like("tmp%") }.delete()
```

```sql
UPDATE "user_file" SET "count" = ("user_file"."count" + ?), "size" = ? WHERE ("user_file"."user_id" = ?)
UPDATE "user_file" SET "count" = ? WHERE ("user_file"."size" = ?)
DELETE FROM "attributes" WHERE ("attributes"."key" LIKE ?)
```

The closure of `update` receives an ``Updates`` collector. `set(_:to:)` assigns a value or an expression to a column named by key path; reading a member of the collector (`$0.count`) gives the column itself, for the right-hand side. A column assigned twice keeps the last assignment. The closure runs once in the caller's isolation, before any database work, so it may read actor-isolated and non-`Sendable` state.

The restrictions, and how each is reported:

| Restriction | Reported as |
|---|---|
| The query is joined, or has a `select` | compile error: the methods exist on `Query<From, From>` over a table only |
| No predicate, and `allRows: true` was not passed | `LoomORMError.unsupported("bulk update without a predicate; pass allRows: true")`, likewise for `delete` |
| The query has `group(by:)`, `having`, `distinct`, `order`, `limit` or `offset` | `LoomORMError.unsupported("bulk update on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET")`, likewise for `delete` |
| `update` without an assignment | `LoomORMError.unsupported("bulk update without an assignment")` |
| `update` assigns a primary-key column | `LoomORMError.unsupported("bulk update assigns the primary-key column id")`, with the SQL name of the column |

Every one of the thrown refusals happens before any statement reaches the database. A query with a `limit` is refused rather than run without it, because the statement would write more rows than the query selects.

Further rules:

- SQLite's `DELETE` has no join form and Loom does not render `UPDATE … FROM`. A condition on another table is written as a subquery predicate: `.where { $0.fileID.in(File.all().where { $0.path.like("b%") }.select(\.id).subquery) }.delete()`.
- Primary keys cannot be assigned in bulk, because observation and live objects address rows by key. Change a key by deleting and inserting.
- For a model with a version column (`@Column(version: true)`), a bulk `update` also increments the version of every row it changes, unless the closure assigns that column itself. Holders of older snapshots then get `staleEntity` from their next full-row update (see <doc:WritingData>).
- A column declared `@Column(update: false)` can be assigned in bulk. The option removes a column from the row-level writes Loom generates; a bulk update names its columns explicitly, as raw SQL would.
- A bulk write is one autocommit statement unless the calling task is inside a transaction. It returns no rows and never touches relationship properties.
- Constraint failures are mapped to `LoomORMError` cases as for row writes (<doc:ErrorHandling>).

To delete every row of a table, say so: `db.from(Attributes.self).delete(allRows: true)`.

## Raw SQL

When the DSL does not cover a statement, write it as a LoomCore `SQLStatement` and decode the rows with ``Database/fetch(_:as:)->[R]``, into a record or into a tuple of `Bindable` values:

```swift
let minSize = 1024
let statement: SQLStatement = """
  SELECT \(UserFile.selectList, mode: .raw) FROM \(UserFile.tableName, mode: .raw)
  WHERE \(UserFile.columns.size > minSize)
  """
let files = try await db.fetch(statement, as: UserFile.self)

let counts = try await db.fetch(
  #"SELECT "user_id", COUNT(*) FROM "user_file" GROUP BY "user_id""#,
  as: (User.ID, Int).self
)
```

- `selectList` and `tableName` are generated, trusted identifiers, for which `mode: .raw` is appropriate. Everything else that is interpolated is bound: `UserFile.columns.size > minSize` is an expression and renders `("user_file"."size" > ?)`. LoomCore's article on safe interpolation describes the modes.
- A record is decoded positionally, so the statement must select the record's columns in `selectList` order. A tuple is decoded in column order.
- Records fetched this way have their relationship properties at `nil` and `[]`.
- `UserFile?.self` is accepted as the row type and decodes a row whose columns are all NULL as `nil`, the meaning it has in a left join.
- The call opens no statement-cache scope (next section).

## Queries as view definitions

An unbound query can be the definition of a `@View`, so that the view's `SELECT` is checked by the compiler like any other query:

```swift
@View("v_file_paths")
struct FilePath {
  var id: UserFile.ID
  var path: String
  static let definition: ViewDefinition = .query(
    UserFile.all()
      .join(File.self) { $0.fileID == $1.id }
      .select { ($0.id, $1.path) }
  )
}
```

A view definition cannot bind parameters. A query that compares a column with a Swift value, or has a `limit` or an `offset`, binds one and is refused with `LoomORMError.unsupported("view definitions cannot bind parameters")` when the view is created. Predicates that compare columns with columns are fine; a definition that needs a constant is written with `ViewDefinition.sql`. See <doc:SchemaAndMigrations>.

## Statement caching and bound limits

Every execution of a query runs inside LoomCore's statement cache (``Database/cached(_:)``): `fetch`, `fetchOne`, `fetchCount`, the statements that load relationships, each refetch of an observation, and the bulk `update` and `delete`. The cache key is the SQL text. Because values are bound, queries of the same shape with different values share one prepared statement.

That is also why `limit(_:)` and `offset(_:)` bind their counts: paging through a list with `limit(20).offset(n)` uses one cache entry for every page. `fetchOne()` renders its limit as the literal `1`, a count that never changes. The other literal is the `-1` of an `offset` without a `limit`.

Two things create more statements than expected:

- `in(array:)` renders one placeholder per element, so every array length is a statement of its own.
- A raw ``Database/fetch(_:as:)->[R]`` is not cached by default: outside a cache scope its statement is prepared for the call and finalised after it. A raw statement often has a text of its own per call site and would push the generated statements out of the cache. Opt in for a hot one:

```swift
let statement: SQLStatement = #"SELECT "path" FROM "file" ORDER BY "path""#
let paths = try await db.cached {
  try await db.fetch(statement, as: String.self)
}
```

Inside a cache scope that is already open, a raw statement is cached like any other. A transaction is not such a scope: a raw fetch in the body of `db.write { }` is prepared on every call unless the body, or the call to `write`, is wrapped in `db.cached { }`. The capacity of the cache is part of the configuration (<doc:DatabaseAndConfiguration>).

A constant SQL text guarantees one prepared statement in LoomCore's cache. It does not rule out work inside SQLite: when the specification of this behaviour was measured, the SQLite 3.54 of macOS compiled a statement with a bound `LIMIT` again on each execution that followed a bind of that parameter, and SQLite 3.43 did not.

## Passing queries around

The five query types conform to ``QueryProtocol``, whose primary associated types are the first table and the row. It is the name for "a query of any shape":

```swift
func paths(like pattern: String, on db: Database) -> some QueryProtocol<UserFile, String> {
  db.from(UserFile.self)
    .join(File.self) { $0.fileID == $1.id }
    .where { $1.path.like(pattern) }
    .select { $1.path }
}

let first = try await paths(like: "/tmp/%", on: db).order(\.size, .desc).limit(5).fetch()   // [String]
```

Through the protocol the members that do not depend on the joined tables are available: `order(_:_:nulls:)` by key path, `limit`, `offset`, `distinct`, `excludingRelationships`, `fetch`, `fetchOne`, `fetchCount`, `observe`, `statement` and, for a single-value row, `subquery`. The members that take a closure over the tables (`where`, `select`, `join`, the closure form of `order`, `group(by:)`, `having`) are not, because their parameter lists depend on the concrete type. Apply those before the query is returned.

The five query types are the only conformers; application types do not adopt the protocol. ``Repository`` methods such as `observe(_:)` accept `some QueryProtocol<Entity, Row>`.

## What the query DSL does not do

These are outside the DSL in this version. Raw SQL covers them, and a `@View` covers the read side of most:

- `EXISTS` subqueries, window functions and common table expressions.
- `UNION` and the other compound selects.
- More than four joins in one query.
- Assignment syntax for bulk updates (`$0.count = $0.count + 1`); use `set(_:to:)`.
- `UPDATE … FROM` and bulk writes on a joined, ordered or limited query.
- Comparing two queries by content. A query has no `Equatable` conformance; its rendered text is `statement().sql`.
- Checking raw SQL at compile time.
- Loading relationships for projections, for tuple rows of `selectAll()` and for raw fetches. Relationships load for whole-record fetches of the first table, one level deep.
