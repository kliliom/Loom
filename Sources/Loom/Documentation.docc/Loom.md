# ``Loom``

An ORM for Swift 6 built on LoomCore: models declared with macros, a typed query builder, explicit writes, eager relationships, observation, live objects and named migrations.

## Overview

LoomCore owns the connection, statements, binding, expressions, transactions and services. Loom adds the layer above it:

- **Models from macros.** `@Table` and `@View` turn a struct into a record with a typed column namespace, a draft type for inserts, a patch type for partial updates, and CRUD statements rendered once per type as string constants.
- **Typed identifiers.** `User.ID` and `File.ID` are different types, and a column typed `User.ID` is a foreign key to `user`.
- **One query language.** `db.from(UserFile.self).where { $0.size > 10 }` is the same value whether it is fetched, observed, used as a subquery or stored as a view definition.
- **Safe defaults.** Every generated statement binds its values and quotes its identifiers. ``Database/open(url:configuration:)`` turns on foreign keys and WAL, creates `STRICT` tables, and refuses a database it did not create before writing to it. `column == nil` renders `IS NULL`.
- **Value types first.** Fetched rows are `Sendable` structs. ``Live`` objects, which follow one row and drive SwiftUI, are opt-in.
- **Explicit migrations.** A ``Migrator`` applies named, append-only migrations, creates the current ``Schema`` directly on a fresh install, and validates the result in DEBUG builds.

Loom re-exports LoomCore, so `import Loom` is enough. A file whose models use `UUID`, `Date` or `Data` also imports Foundation.

```swift
import Foundation
import Loom

@Table
struct Author {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table
struct Book {
  typealias RawID = UUID
  var id: ID
  var authorID: Author.ID  // foreign key to "author"."id"
  var title: String
  var pages: Int
  var author: Author?  // filled by fetch and find
}

var configuration = DatabaseConfiguration()
configuration.migrator = Migrator(migrations: [], schema: Schema(tables: [Author.self, Book.self]))
let db = try await Database.openInMemory(configuration: configuration)

let author = try await db.insert(Author.Draft(name: "Ursula"))
let book = try await db.insert(Book.Draft(authorID: author.id, title: "Rocannon", pages: 136))  // a new UUID key

let long = try await db.from(Book.self)
  .where { $0.pages > 100 }
  .order(\.title)
  .fetch()

for try await books in db.from(Book.self).observe() {
  print(books.count)
}
```

The articles below follow the layers in the order an app meets them. The tutorials build one example, a catalogue of users and their files, from the first model to a tested migration.

## Topics

### Tutorials

- <doc:tutorials/Loom>

### Models

- <doc:ModelsAndMacros>
- <doc:Identifiers>
- <doc:Relationships>
- ``Table(_:formerly:strict:withoutRowID:checks:)``
- ``View(_:)``
- ``Column(_:formerly:as:primaryKey:autoincrement:unique:index:default:version:references:onDelete:onUpdate:insert:update:)``
- ``Transient()``
- ``Relation(via:inverse:)``
- ``Index(_:name:)``
- ``Unique(_:name:)``
- ``Record``
- ``TableRecord``
- ``ViewRecord``
- ``RowDecodable``
- ``ColumnNamespace``
- ``JoinedRecord``

### Identifiers

- ``Identified``
- ``IdentifiedTableRecord``
- ``EntityID``
- ``EntityIdentifier``
- ``ForeignKeyDescriptor``

### Column representations

- ``ColumnRepresentation``
- ``JSON``
- ``EpochMilliseconds``
- ``UUIDText``

### Queries

- <doc:QueryingData>
- ``QueryProtocol``
- ``Query``
- ``Query2``
- ``Query3``
- ``Query4``
- ``Query5``
- ``QueryStorage``
- ``NullableColumns``
- ``Ordering``
- ``SortDirection``
- ``NullOrdering``
- ``Subquery``
- ``InSubquery``
- ``BetweenExpression``
- ``Updates``
- ``SQLRenderable``

### Writes

- <doc:WritingData>
- ``DraftProtocol``
- ``PatchProtocol``
- ``Field``

### Relationships

- ``RelationshipLoader``

### Repositories

- <doc:Repositories>
- ``Repository``
- ``Repository(_:)``
- ``IdentifiedRepository``
- ``WritableRepository``
- ``WritableIdentifiedRepository``
- ``ObservableRepository``

### Observation

- <doc:ObservingChanges>
- ``ValueObservation``
- ``Fetch``
- ``FetchOne``
- ``FetchState``

### Live objects

- <doc:LiveObjects>
- ``Live``

### Schema and migrations

- <doc:SchemaAndMigrations>
- <doc:TestingMigrations>
- ``Schema``
- ``TableSchema``
- ``ColumnSchema``
- ``IndexSchema``
- ``ForeignKeySchema``
- ``ForeignKeyAction``
- ``Reference``
- ``ColumnDefault``
- ``SQLStorageType``
- ``ViewDefinition``
- ``SchemaDifference``
- ``Migrator``
- ``Migration``
- ``MigrationContext``
- ``TableBuilder``
- ``AlterTable``
- ``ColumnCopy``

### Database

- <doc:DatabaseAndConfiguration>
- ``DatabaseConfiguration``

### Errors

- <doc:ErrorHandling>
- ``LoomORMError``
