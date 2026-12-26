# 13 — Roadmap and open questions

## 1. Purpose

This document orders the implementation of the specs into phases that each leave a usable, tested library, lists what ships in 1.0, and collects every *Open questions* section from specs 01–12 in one place so decisions can be tracked.

## 2. Implementation phases

Each phase ends with its tests green, `swift format lint --strict` clean, and `.bin/doc-check`-style snippet checks passing. Phases are ordered by dependency: a phase uses only what earlier phases and Phase 0 deliver. Items inside a phase can run in parallel.

A spec's test plan can span phases. A test-plan item is implemented in the first phase in which everything it calls exists; the table after Phase 7 lists the suites this splits.

### Phase 0 — LoomCore additions (`12-loomcore-changes.md`)

The PR numbers are those of `12` §12.

| PR | Content | Unblocks |
|---|---|---|
| 1 | `DatabaseActor.assumeIsolated`, `service(_:)`, `close()` calls `shutdown()`, also on the failed-rollback path | 07, 08, 10 |
| 2 | `RowChange`, opt-in hooks (`usesChangeTracking`, `rowDidChange`, `connectionWillCommit`, `connectionDidRollback`), savepoint callbacks, teardown | 07, 08 |
| 3 | Authorizer with the drop exemption; `DatabaseRegion` (view names included, whole-table entries absorbing), `recordingReadRegion`, regions on cached statements. Its region tests count prepares and need PR 10 | 07, 08 |
| 4 | Script guard for `execScript` inside a transaction | 09 |
| 5 | `SQLiteExtendedResultCode`, `LoomError.sqliteExtended` from `sqlite3_extended_errcode`; `LoomError` as `CustomStringConvertible` and `LocalizedError`, with a name table for `LoomCoreErrorCode`; decode-failure messages without the stored value. Five existing assertions change with it (`12` §11) | 11 |
| 6 | `getUserVersion`/`setUserVersion`, `getDataVersion`, `foreignKeyCheck`, `getLegacyAlterTable`/`setLegacyAlterTable`, optional `ForeignKeyInfo.to`, task-relative `isInTransaction` | 03, 05, 07, 09, 10 |
| 7 | `execReturningChangeCount`, `quotedSQLIdentifier`, `StatementHandle.isNull(at:)` | 02, 03, 09 |
| 8 | Read-only open, `isReadOnly` | 09, 10 |
| 9 | `SQLNull` comparison operators with the eight `Optional` overloads that keep plain optionals on Swift's own `== nil`, typed `in` and `like`, `SQLExpression` alias, `Bindable.NonNull`; a client test target for the plain-optional matrix | 03 |
| 10 | `StatementStatistics`, `recordingExecutedSQL` with `allTasks:` (test support) | every test plan |
| 11 | Cancellable busy wait with the changes to `withInterruptOnCancellation` and `BEGIN`, and the busy-wait documentation fix (recommended; Loom does not depend on it) | 10 |
| 12 | `LoomCoreShims` C target around `sqlite3_db_config`, with its module map and the include path in `.bin/doc-check.swift`; `setDoubleQuotedStringLiterals` | 09, 10 |

Release as LoomCore 1.1.0. Additive except for the six changes listed in `12` §6.9 rule 43 and three more that only `directAccess` and raw-pragma users can observe; a tenth applies if PR 11 ships. Two of them can stop code that was correct from compiling, and ordinary code meets one, the type of `ForeignKeyInfo.to` (`12` §6.9 rule 45). What each PR adds to LoomCore's tests and CI beyond its own suites (compile fixtures and their script, an Address Sanitizer step, exit tests) is listed in `12` §12.

### Phase 1 — Model layer (`01`, `02`, `05`)

1. `Sources/Loom`: `RowDecodable`, `ColumnNamespace`, `JoinedRecord` (declared in `03` §3.4; `Record` refines it), `Record`, `TableRecord`, `ViewRecord`, `EntityIdentifier`, `Identified`, `IdentifiedTableRecord`, `EntityID`, `Field`, `DraftProtocol`, `PatchProtocol`, `ColumnRepresentation` + built-ins (`JSON<T>` among them), `ForeignKeyDescriptor`, `ViewDefinition` (the `.sql` form; `.query` arrives with Phase 4), and the `LoomORMError` type with `isBusy(_:)` (`11` §3; its constraint mapping is Phase 3). Its description of `.migrationFailed` reads `Migrator.baselineName` and `Migrator.viewsName` (`09` §3.3), so this phase declares `Migrator` with those two constants and nothing else. The part of `Live` that `08` §3.2 lists is declared here as well, because the expansion of every keyed model names `Loom.Live`: the class, its stored properties, the dynamic-member subscript and the internal `init` and `apply`, without the registry and without an entry point.
2. The `TableSchema` family with `createTableSQL()` and `createIndexSQL()` (`09` §6.1), the `Schema` value with `renderDDL()` (`09` §3.1), which `RelationshipLoader.validate(_:on:)` takes, and `SchemaDifference` (`09` §3.1), which `LoomORMError.schemaMismatch` carries. They are pure functions of the schema data, and Phase 1 tests create their tables with them, so no test of this phase needs the migrator.
3. `Sources/LoomMacros`: `TableMacro` including relationship classification and `loadRelationships` emission (`05` §4), `ViewMacro`, `IndexMacro` (`#Index`, `#Unique`), marker macros, naming algorithm, diagnostics. The first spike measures expansion cost on a 40-column table.
4. `RelationshipLoader` and runtime inverse resolution (`05` §6). It executes the generated static SQL through LoomCore directly and depends on nothing later. Without it the expansion of a model with relationships does not compile.
5. `Sources/LoomTesting`: `normalizedSQL(_:)`. The `Tests/CompileFail` fixtures and the CI script that expects them to fail (`03` §11).
6. Tests: `LoomMacrosTests` expansion and diagnostics suites, including the full `UserFile` expansion; `LoomTests` executing the generated SQL and `loadRelationships` on an in-memory LoomCore database; `LiveDeclarationTests` (`08` §11).

Milestone: a model with relationships can be declared; its static SQL and its relationship loading run on an in-memory LoomCore database.

### Phase 2 — Schema, migrations and the database facade (`09`, `10`)

1. `DatabaseConfiguration`, `Database.open(url:configuration:)` (connection settings, read-only, configuration service), `read`/`write`.
2. `Migration`, the rest of `Migrator`, `_loom_migrations`, fresh-install creation, the `MigrationContext` DSL, `rebuildTable`, the connection settings of a run (`09` §6.11), setting views aside around each migration and the view step (`09` §6.12), the re-check under the exclusive lock (`09` §6.13), `validateSchema` with relationship resolution, `eraseDatabaseOnSchemaChange` in `open` (`10` §6.1 step 5), `MigrationTesting`.
3. The migrator's error conditions (`11` §6.7).
4. A CI job that runs the release-configuration tests (`10` §11): the checks that DEBUG-only behaviour is absent cannot run in a debug build.
5. `MigratorTests`, `RebuildTableTests` and `MigrationDSLTests` also run on an iOS 17.0 simulator runtime, and so does a probe of the differences listed at the end of §5.1, which reach beyond the migrator (`03`, `07`, `10`, `12`). The system SQLite of that runtime is the oldest Loom supports and was not run during review (`09` Q10, §5.2).

Milestone: an app can create, open, migrate and validate a database; CI fails when the model changes without a migration.

### Phase 3 — Writes (`04`, `11`)

1. `Database.insert/update/upsert/delete/find/require/exists`, `Draft`/`Patch` execution, optimistic locking, the caller-isolated patch closure. `find` and `require` load relationships through the Phase 1 loader.
2. The constraint mapping of `LoomORMError` and the propagation rules.

Milestone: CRUD on real models with safe defaults and typed errors.

### Phase 4 — Query DSL (`03`)

1. `QueryProtocol`, `QueryStorage` and the unjoined `Query`: clause builders, rendering, `fetch`/`fetchOne`/`fetchCount`.
2. Key-path and expression projections (a single selection yields the value, several yield a tuple built with parameter packs), subqueries, `is`/`isNot`/`between`, the named comparisons `eq` … `or` (`03` §3.6).
3. Joins: `Query2` to `Query5`, generated from one template by the script of `03` §6.9 rule 44 and checked in, `NullableColumns`, the distinct-qualifier precondition.
4. Bulk `update`/`delete` with `Updates`, raw `fetch(_:as:)`, `.query` view definitions.
5. Type-checker budget measurements and the message fixtures of `CompileFailTests` (`03` §6.5, `03` §6.9 rule 45) recorded in the test suite.

Milestone: the user's `db.from(UserFile.self).select(\.size, \.count).where { … }.fetch()` works, and `fetch()` returns `UserFile` with `file` and `attributes` filled in 1 + 2 statements.

### Phase 5 — Observation (`07`)

`ChangeTracker`, `ChangeBuffer`, `ObservationService`, `ValueObservation`, `Database.observe`, `QueryProtocol.observe`, `notifyChanges`, `data_version` polling, `@Fetch`/`@FetchOne`.

Milestone: a SwiftUI list updates after a write made anywhere in the app.

### Phase 6 — Repositories and live objects (`06`, `08`)

`Repository` extensions, `@Repository` macro, named capability protocols; `LiveRegistry` and the `Database.live(…)` entry points behind the `Live` class that Phase 1 declared, SwiftUI integration.

### Phase 7 — Documentation and release

DocC articles mirroring the specs, tutorials for the running example, `llms.txt` in LoomCore's style, LoomBench rungs for generated CRUD and DSL queries (the measurement behind `00` Goal 3), 1.0.0 tag.

### Test plans that span phases

| Test plan | Runs in |
|---|---|
| `01` §11, `02` §11: expansion, diagnostics, generated SQL | Phase 1, on tables created with `createTableSQL()` |
| `01` §11, `02` §11: cases that call `insert`, `find`, `require` or a `Query` | Phase 3 for the write and by-key calls, Phase 4 for queries |
| `05` §11: classification, resolution, `loadRelationships` called directly | Phase 1 |
| `05` §11: relationships through `find` (**[find]**) / through `fetch` and joins (**[query]**) | Phase 3 / Phase 4 |
| `05` §11: `observationReloads` (**[observation]**), `liveRefreshes` (**[live]**) | Phase 5 / Phase 6 |
| `01` §11: `GeneratedSQLQualificationTests`, `ColumnDefaultTests` | Phase 1; the read-back through `find` in `ColumnDefaultTests` and the empty-patch select of `GeneratedSQLQualificationTests` in Phase 3 |
| `01` §11: `ModelCoverageTests`, the fresh install followed by `validateSchema` | Phase 2 |
| `09` §11: `.query` view definitions | Phase 4 |
| `09` §11: a `seed` that inserts rows and reads a `ViewRecord`; `10` §11: cases that call CRUD or `find` with relationships | Phase 3 |
| `09` §11: cases that run while change tracking is installed; `10` §11: `OwnedSettingsTests`, `CloseTests` | Phases 5 and 6 |
| `11` §11: migrator cases / constraint mapping / `unboundQuery` / observation and live cases | Phase 2 / Phase 3 / Phase 4 / Phases 5 and 6 |
| `03` §11: the `observe` call that ends each chain of `JoinChainTests`, the `observe()` case of `QueryProtocolTests`, the `.observe()` calls of the row-type regression in `ProjectionTests` | Phase 5; the rest of each case in Phase 4 |
| `04` §11: the clause of `updateRowWithNothingToUpdateReadsStoredRow` about a running observation | Phase 5; the rest of the case in Phase 3 |
| `07` §11: `FetchWrapperTests` with a query | Phase 5 |
| `07` §11: the `ChangeTrackerTests` cases that create a live object (`db.live(…)` as the first consumer, one buffer for an observer and a live object, ownership) | Phase 6 for the live object; the observer half in Phase 5 |
| `08` §11: `LiveDeclarationTests` | Phase 1; every other suite of `08` §11 in Phase 6 |
| `02` §11: `observeViewByID` | Phase 5 |
| `10` §11: the double-quoted-string case that reads through `db.fetch(_:as:)` | Phase 4 |
| `10` §11: `StatementCacheTests`; the `ReadWriteTests` case "Two instances, bodies on the actor" | Phase 3 for the CRUD calls, Phase 4 for the queries and relationship fetches |
| `10` §11: `IsolationTests` (`db.find`, `db.from`, `db.observe`, `db.live`) | Phases 3 to 6, each call in the phase that delivers it |

## 3. Scope of 1.0

Ships: everything in specs 01–12 except the items those specs mark as roadmap. That includes read-only databases, keys on views, `#Index`/`#Unique`, and observation with lazy change tracking.

Explicitly after 1.0:

- Relationships: `include(\.file.owner)` nested eager loading; `@Relation(order:)`; many-to-many and has-one-through (`@Relation(through:)`); to-one relationships on views; relationship loading for joined tuple rows such as `(UserFile, User)` (`05` Q2); composite foreign keys (a `#ForeignKey` declaration).
- Observation: column-level precision via `preupdate_hook` where the system SQLite exposes it; row precision for keys that are not the rowid (`07` Q5); precision for relationship tables (`08` Q6); a Combine publisher bridge; `LiveList`.
- Schema: generated columns (`GENERATED ALWAYS AS`); partial and expression indexes on the model; per-column `CHECK`; `Migrator.adoptExisting`; a destructive-on-downgrade policy; a migration squashing tool; topological ordering of views.
- Queries: `EXISTS` subqueries, window functions and CTEs in the DSL; assignment syntax for bulk updates; bound values stored as `AnyHashable` so that two queries compare equal by content (`03` Q1); a `@Row` peer macro for ad-hoc `RowDecodable` structs; `#sql` with compile-time checks if a strategy without linking SQLite emerges.
- Writes: `findOrInsert`; version checks on `delete`; soft delete and default scopes.
- Database: `ATTACH`; a reader pool (requires LoomCore changes beyond `12`); a public statement trace; cross-process change notification (Darwin notifications) beyond `data_version` polling.
- Errors: a helper that maps `uniqueViolation.columns` back to key paths (`11` Q1).
- `Codable` synthesis opt-in on `@Table`.

## 4. Collected open questions

Each item names the spec and question number where the full text and proposed default live. An item marked **decision** needs a call from the project owner before the affected phase starts; none is marked so at present. Items marked **decided** had that call on 2026-12-24 ("Confirmed by the project owner" below); they stay in the list, and in their specs, under their numbers, because other specs cite those numbers. The rest can proceed on the proposed default. The final review added questions and changed rules after the first confirmation of that day; the owner confirmed its decisions in a second round, and "Changed in the final review" below says which of its changes that covers.

### Macro and model shape (`01`, `02`, `05`)

- `01` Q1 — bare `[X]` is a relationship; JSON arrays need `@Column`; improve the diagnostic.
- `01` Q2 — generated columns, roadmap.
- `01` Q3 — `#if` inside the struct body unsupported.
- `01` Q4 — `Codable` synthesis opt-in.
- `01` Q5 — macro expansion cost on wide tables; measure in Phase 1.
- `01` Q6 — partial and expression indexes are not declarable.
- `01` Q7 — an initial value next to `@Column(default:)`: allowed, the two defaults answer different questions.
- `02` Q1 — integer-literal `EntityID` for `Int64`/`Int32`.
- `02` Q2 — `Codable` on composite `ID`.
- `02` Q3, `05` Q6 — composite foreign keys, roadmap.
- `02` Q4, `05` Q3 — `IN`-list padding buckets; keep unless profiling says otherwise.
- `02` Q5 — `"UserFile#<uuid>"` as the `id` text of `.notFound`.
- `02` Q6 — detecting duplicate view keys beyond the cheap DEBUG check.
- `02` Q7, `07` Q5 — row precision for keys that are not the rowid.
- `05` Q1 — relationships on `@View` (refused in 1.0).
- `05` Q2 — relationship loading for joined tuple rows.
- `05` Q4 — `include(\.file.owner)` nested loading, roadmap.
- `05` Q5 — `@Relation(order:)`, roadmap.
- `05` Q7 — `[X]?` without `@Column` stays an error.
- `05` Q8 — many-to-many and has-one-through, roadmap.

### Query DSL (`03`)

- `03` Q1, `07` Q3 — `Query` identity for `@Fetch` (SQL text plus caller id).
- `03` Q2 — `EXISTS` subqueries, roadmap.
- `03` Q3 — window functions and CTEs, roadmap.
- `03` Q4 — no warning for `fetchOne` without `limit`.
- **decided** `03` Q5 — four joins is the limit for 1.0.
- `03` Q6 — assignment syntax for bulk updates.
- `03` Q7 — whether a bulk `update` should refuse `update: false` columns (proposed: no).
- `03` Q8 — a left-joined row made of NULLs alone reads as no match (proposed: keep, limit documented).
- `03` Q9, `12` Q11 — one declaration per comparison operator in LoomCore, which would remove the five-comparison ceiling (proposed: not in LoomCore 1.1.0).
- `03` Q10 — a message of its own for `eq(nil)` (proposed: no second declaration).
- **decided** `03` Q11 — SQLite 3.54.0 compiles a statement with a bound `LIMIT` again on every execution: `fetchOne` renders a literal `LIMIT 1` and `limit(_:)` stays bound; not every `LIMIT` as a literal, and `SQLITE_DBCONFIG_ENABLE_QPSG` stays off.

### Writes (`04`)

- `04` Q1 — version check on `delete`.
- `04` Q2 — `upsert` ignores the row's version.
- `04` Q3 — memoising patch SQL.
- `04` Q4 — `insertIfAbsent` returning the existing row.
- `04` Q5 — multi-row `VALUES` for bulk inserts (rejected for 1.0).
- `04` Q6 — no way to insert `NULL` into a nullable column that has a `.sql` default.
- `04` Q7 — `isolation:` visible in the closure-form signatures.
- **decided** `04` Q8 — no write method is `@discardableResult`, the three `delete` methods included; an unused result is written `_ =`.
- **decided** `04` Q9 — an unchecked update that a trigger skips with `RAISE(IGNORE)` reports `.notFound` for a row that exists; no second statement tells the two apart.
- **decided** `04` Q10 — a row write whose returned row cannot be decoded stays written, and is committed outside a transaction scope: documented, with `write {}` for all or nothing; no savepoint around every row write.

### Repositories (`06`)

- `06` Q1 — macro argument to add named capability protocols (no).
- `06` Q2 — `observe(_ query:)` executes on the repository's database.
- `06` Q3 — `database` stays public.
- `06` Q4 — no repositories for ad-hoc rows.
- `06` Q5 — whether the requirement-free `ObservableRepository` earns its place.

### Observation and live objects (`07`, `08`)

- **decided** `07` Q1 — the truncate optimisation is defeated by the authorizer (`SQLITE_IGNORE`) while tracking is installed; no change-count heuristic.
- `07` Q2 — guard against writes inside an observed fetch (DEBUG, later).
- `07` Q4, `12` Q4 — column-level precision via `preupdate_hook`, blocked until the SDK header declares the function (both measured libraries, 3.54.0 and 3.43.2, already contain it).
- **decided** `07` Q6 — `@Fetch` without a database stays `.loading`, not `.failed`.
- `07` Q7 — transaction check on every `next()` (always) vs DEBUG only.
- `07` Q8 — Combine bridge, roadmap.
- `07` Q9 — refetch task priority.
- `07` Q10 — `ChangeBuffer.rowLimit` of 1 000.
- `07` Q11 — deduplication for slow consumers: a second comparison in `next()` (chosen) vs a one-slot mailbox.
- `07` Q12 — how long the virtual-table classification is kept (until `close()`).
- `07` Q13 — the producer's comparison runs on `DatabaseActor` (chosen) vs off the actor.
- `07` Q14 — rowid precision for a type whose relationships read its own table: table-level (chosen) vs narrowing through foreign keys, which needs `preupdate_hook`.
- `07` Q15 — a failed fetch ends the observation, `.busy` and `.interrupt` included (chosen) vs retrying.
- **decided** `07` Q16 — subscribing to a closed database ends the sequence normally; it does not throw `.databaseClosed`.
- `08` Q1 — per-property observation granularity via a generated class, measure first.
- `08` Q2 — `lastRefreshError` surface (no).
- `08` Q3 — `live(row)` and `live(rows)` seed and verify (chosen) vs trusting the seed.
- `08` Q4 — `LiveList`, roadmap.
- `08` Q5 — registry purge policy.
- `08` Q6 — relationship-table precision.
- `08` Q7 — live objects hold the database strongly (chosen) vs weakly.
- **decided** `08` Q8 — a `live(…)` call from outside a transaction waits for the refresh pass when the object is unverified; it does not read the row itself.
- **decided** `08` Q9 — a busy or interrupted refresh pass is retried three times, 100 ms apart. The two numbers are unmeasured (§5.2).
- `08` Q10 — a row that cannot be decoded stops the refresh of its whole type (1.0) vs per-object fallback.

### Schema, migrations, configuration, errors (`09`, `10`, `11`)

- `09` Q1 — `Migrator.adoptExisting` for databases created outside Loom, roadmap.
- `09` Q2 — `destructiveOnDowngrade`, roadmap.
- `09` Q3 — scope of the `CREATE TABLE` scanner in validation.
- `09` Q4 — view dependency ordering.
- `09` Q5 — no automatic additive migrations.
- `09` Q6 — no per-column `CHECK`.
- `09` Q7 — triggers that read a view cannot fire while views are set aside; a documented limit.
- `09` Q8 — triggers of other tables are not compiled after a `rebuildTable`.
- `09` Q9 — `TableBuilder.unique` and composite `foreignKey` build what no model declares (keep).
- **decided** `09` Q10 — SQLite versions: measured on 3.54.0 and 3.43.2, which differ in `ADD COLUMN` on `STRICT` tables; the system library of iOS 17.0 and macOS 14.0 is older than both and was not run. The deployment targets are kept and the migrator suites and a probe run on an iOS 17.0 simulator runtime in Phase 2; the floor rises to iOS 17.2 and macOS 14.2 only if that library differs in a way a rule depends on.
- **decided** `09` Q11 — `INSTEAD OF` triggers on views of `Schema` cannot be created by a migration; a documented limit, with no `Migrator` closure that runs after the view step.
- **decided** `09` Q12 — a DEBUG mismatch after several pending migrations rolls back only the last and names the committed ones; `eraseDatabaseOnSchemaChange` does not erase in that case.
- **decided** `10` Q1 — a journal-mode mismatch throws `.unsupported`; `open` does not degrade.
- `10` Q2 — a busy wait stalls the global actor; accepted, mitigated by LoomCore PR 11.
- `10` Q3, `12` Q5 — public statement tracing via `sqlite3_trace_v2`, roadmap.
- **decided** `10` Q4 — `legacy_alter_table` and the double-quoted-string setting are not `DatabaseConfiguration` fields.
- `10` Q5 — `openInMemory` ignores `readOnly`.
- **decided** `10` Q6 — `open(url:configuration:)` with a required argument, no distinct name.
- `10` Q7 — `eraseDatabaseOnSchemaChange` and other connections to the file.
- **decided** `10` Q8 — two `Database` instances on one file in one process stall each other when a transaction body leaves the actor, which every `Repository` call does: a documented limit in 1.0. Not taken: `nonisolated(nonsending)` repository methods, which need Swift 6.2; `@DatabaseActor` repository methods; one gate in LoomCore for all instances on a file.
- `11` Q1 — key-path mapping for `uniqueViolation.columns`, roadmap.
- `11` Q2 — no separate `datatypeViolation` case.
- `11` Q3 — `migrationFailed` keeps the raw LoomCore error.
- `11` Q4 — English-only error descriptions.
- `11` Q5 — `.busy` at a migration's `BEGIN EXCLUSIVE` is wrapped in `.migrationFailed` like every other failure of the step (chosen) vs unwrapped.
- `11` Q6, `12` Q9 — no dedicated case for JSON encoding and decoding failures.
- `11` Q7 — whether to wrap `DecodingError` so that no printed form can quote a JSON value (proposed: no; Loom renders the case and the number of coding-path components where it embeds one).
- `11` Q8 — whether to render every check as `CHECK ((<text>))` so that a violation always reports its whole expression (proposed: no; the DDL stays, and the message SQLite gives for a check that starts with a quoted identifier is documented).

### LoomCore (`12`)

- `12` Q1 — class-level `usesChangeTracking` (chosen) vs counted enable/disable calls.
- `12` Q2 — savepoint callbacks (chosen) vs Loom-side tracking.
- **decided** `12` Q3 — the untyped `in` overloads are deprecated in 1.1.0 and removed in 2.0, not removed now.
- `12` Q6 — switch `open(url:)` to `sqlite3_open_v2` with explicit flags (proposed: not in 1.1.0).
- **decided** `12` Q7 — `ForeignKeyInfo.to` becomes `String?`, the source-incompatible change of LoomCore 1.1.0 that ordinary code meets; `to` is not kept next to a new `toColumn: String?`.
- `12` Q8 — LoomCore keeps SQLite's default for double-quoted string literals; Loom turns it off.
- **decided** `12` Q10 — six LoomCore decode-failure messages lose the value they quote; Loom's promise is not scoped to the texts Loom composes.
- **decided** `12` Q12 — plain Swift optionals keep Swift's own `== nil` through eight overloads on `Optional where Wrapped: Bindable`, four for an optional and four for an optional of an optional; not the first four alone, which leave `cache[key] != nil` for a `[String: Int?]` ambiguous outside a `Bool` context, and not a marker protocol that only expression nodes adopt.

### Decisions that changed during review

These reverse or replace something an earlier draft stated as settled. The ones that were put to the project owner as decisions after the second and third review passes were confirmed on 2026-12-24 and are listed under "Confirmed by the project owner" below. The other rows are corrections that an experiment forced (§5.1); they were not put to the owner one by one.

| Earlier | Now | Why | Spec |
|---|---|---|---|
| `deleteByIDSQL` and the `IN`-list statements of `delete(ids:)` end in `RETURNING 1`, and the deletes count the returned rows | no `RETURNING`; `delete(_:id:)` and `delete(_:ids:)` read the change count through `execReturningChangeCount` (decided by the project owner, 2026-12-26) | the LoomBench rungs of Phase 7 put `RETURNING` at 3 to 4 µs per statement inside SQLite, against about 0.7 µs for the plain delete (smoke run on a loaded machine, to be confirmed by the full run) | `04` §6.8 rules 1 and 3, `01` §5 rule 7, `02` §6.7 rule 5 |
| `column == nil` is a compile error | `== nil` / `!= nil` render `IS NULL` / `IS NOT NULL` | Swift offers no way to reject it: without an overload the standard library's `Optional == nil` wins and binds the constant `false`; an unavailable overload is skipped in favour of that one. An available overload wins everywhere and can only do the right thing | `03` §3.6, `12` §3.12 |
| Indexes as `@Table(indexes:)` arguments | `#Index<T>(…)` / `#Unique<T>(…)` in the struct body | A key path to a member inside the attribute that generates members is a circular reference for the compiler | `01` §3.5, `09` §5.1 |
| `@Relation(via: \.fileID)` | rooted key paths only: `\Revision.fileID` or `\Self.fileID` | The root-less form has no context to infer the root from | `05` §4.3 |
| Hooks installed with the first service | change tracking is opt-in per service class; Loom's `ChangeTracker` is created by the first observer or live object | The authorizer disables the truncate optimisation; databases that never observe should not pay | `12` §3.1, `07` §3.4 |
| `connectionDidCommit` | `connectionWillCommit` | SQLite's commit hook runs before the commit is durable | `12` §6.1 |
| Extended result codes enabled on the connection | read per failure through `sqlite3_extended_errcode` | The flag changes `LoomError.sqlite` for existing LoomCore code | `12` §3.3, `10` §6.1 |
| Reads inside a transaction open a savepoint | they open nothing | A read has nothing to roll back | `10` §6.3, `03` §6.3 |
| `open(url:configuration:)` with a default configuration | `configuration:` is required | The default made the call resolve to LoomCore's unconfigured `open(url:)` in synchronous contexts | `10` §6.1 |
| Views are never `Identified` | a view may declare a key | `find`, `observe(_:id:)` and `Live` are useful on views; the key is declared, not enforced | `02` §6.13 |
| `@Fetch` without a database fails | it stays `.loading` and subscribes when one appears | `Database.open` is `async` | `07` §6.11 |
| `insertIfAbsent` as `INSERT OR IGNORE` | `INSERT … ON CONFLICT DO NOTHING` | `OR IGNORE` also skips rows that fail `CHECK` or `NOT NULL`, so a bad draft came back as `nil` | `04` §6.2 rule 7 |
| Read-only databases after 1.0 | in 1.0 | LoomCore PR 8 is small, and bundled databases are a common need | `10` §6.1 |
| `Query<From, Row, each Join>`, one type with a parameter pack of joined records | one type per number of tables, `Query` to `Query5`, behind `QueryProtocol<From, Row>`; at most four joins | With the pack, nothing can follow a `join` in the same expression (same-shape inference fails). The designs that keep one type exhaust the type checker or lose the local error message | `03` §3.1, §3.4, §10 |
| A single-column `select` typed like the tuple form | its own overload; the row is the value | Chained, the tuple form lost the `Equatable` row type, so `observe` did not deduplicate and `.subquery` did not compile | `03` §3.3 |
| Bulk `update` / `delete` on a joined or projected query throw `.unsupported` | they do not compile | The query's shape is its type | `03` §3.5 |
| Models get `Equatable` and `Hashable` | `Equatable` only; `Hashable` when the author writes it | One column type that is only `Equatable` made the whole model fail to compile | `01` §6.5 |
| Initial values on column properties were not specified | a `var` may have one, and it becomes the default of the memberwise `init`; a `let` with an initial value is refused | Swift's own memberwise rule, and the natural way to write a Swift-side default | `01` §6.1 |
| Foreign keys inferred from the spelling `X.ID` alone | the table's own `id` property is never a foreign key, however its `ID` is spelled (a key typed with another record's `ID` still is); any other column of the model's own `ID` type is a self-reference | `ID`, `Self.ID` and `T.ID` name one type, so the spelling cannot decide | `02` §6.9 rule 1 |
| A to-one property of the model's own type (`var parent: Node?`) loads one level | macro error `relation.selfToOne`; a cycle across two types is the compiler's error | A struct cannot contain itself. The column plus the to-many side expresses the same | `05` §6.7 rule 2 |
| Composite keys in batches as `IN ((?, ?), …)` | `IN (VALUES (?, ?), …)` | The `VALUES` form is the documented one; the bare list is accepted by current SQLite only | `02` §6.7 rule 3 |
| A type with nothing to update has no `updateSQL` | `updateSQL` is the text of `selectByIDSQL` | `update(row)` then returns the stored row or reports `.notFound` without a special case, and writes nothing | `04` §6.3 rule 7 |
| `ON DELETE RESTRICT` assumed to arrive as a foreign-key code | extended code 1811 with SQLite's fixed message maps to `.foreignKeyViolation` | SQLite reports `RESTRICT` as `SQLITE_CONSTRAINT_TRIGGER`, which a `RAISE` in a user trigger also produces; the message tells them apart | `11` §6.1 |
| Migrator preconditions as `.migrationFailed` with the reserved names `<migrate>` and `<baseline>`, and an order mismatch as `.unsupported` text | typed: `.unmanagedDatabase`, `.migrationHistoryMismatch(expected:found:)`, unwrapped `.unsupported` for the two preconditions; `.unknownMigrations` only when the log continues past the list | Each calls for a different reaction, and nothing is decided by comparing a message | `11` §3, §6.7, `09` §6.3 rule 16 |
| Views replaced once, after the last migration | every view and its `INSTEAD OF` triggers set aside inside each migration's transaction and put back after the body | `ALTER TABLE` re-parses every view; one view that names a column the migration is about to change made the statement fail | `09` §6.12 |
| Connections keep SQLite's defaults for `legacy_alter_table` and double-quoted strings | `open` turns both off; the migrator sets what each step needs and restores it | Apple's build ships both on: a misspelt quoted column is a string, and a rename does not rewrite views and triggers | `10` §6.1, `09` §6.11, `12` §3.4, §3.18 |
| `MigrationContext.database` | removed; `seed` is a closure over the `Database` | A migration body must not reach the ORM, whose SQL follows the current models and not the schema at that step | `09` §3.2, `09` §3.3, `09` §6.9 rule 38 |
| DEBUG validation after `migrate`, mismatch erased with `eraseDatabaseOnSchemaChange` | the last pending migration is compared before it commits and rolled back on a mismatch; `open` erases only when this attempt changed nothing | A bug in a new migration must not cost the developer's data | `09` §6.3 rule 21, `10` §6.1 step 5 |
| `user_version` written after the run, and corrected when it differs | written inside each migration's transaction and nowhere else | It cannot disagree with the log after a crash, and a run with nothing to apply stays free of writes | `09` §6.3 rule 20 |
| `addColumn` passes everything to SQLite | `NOT NULL` without a literal default and non-literal defaults are refused up front | SQLite accepts them on an empty table and refuses them on one with rows, so the migration passed in tests and failed in production | `09` §6.15 |
| A live object created inside a transaction keeps what it read | it is registered as not yet fetched and read again when the outermost scope ends | A rollback left the object showing a row that was never committed | `08` §6.7 rule 27 |
| Live objects for fetched rows, one `live(row)` call per row | `live(_ rows:)` takes the collection | One registration pass and one verifying fetch in place of one per row | `08` §3 |
| A virtual table is observed under its own name | its shadow tables are added to every recorded region | SQLite reports reads under the virtual table's name and writes under the shadow tables' | `07` §6.13 |
| The producer's comparison alone suppresses duplicates | `next()` compares once more with the value it returned last | The one-slot buffer can replace a value nobody read with one equal to the last one read | `07` §6.4 rules 20–21 |
| The first polled reading only seeds the comparison | the first reading counts as a change | A commit by another connection between the initial fetch and the first reading was missed | `07` §6.8 rule 32 |
| `isInTransaction` is the gate's test: the active scope's token is on the calling task's chain | the token of the outermost scope is on the calling task's chain | By the gate's test a child task of a transaction body is outside while a sibling holds a nested scope | `12` §6.5 rule 30 |
| Collections of ids as `some Collection<ID>` | `some Collection<ID> & Sendable` | The value crosses to `DatabaseActor` | `02` §3, `04` §3.2, `06` §3, `08` §3 |
| Phases: protocols and macros; database, DDL and writes; queries; relationships; migrations; observation; repositories and live objects | model with relationships; schema, migrations and database; writes; queries; observation; repositories and live objects | The expansion of a model with relationships needs the loader; tests of every later phase need tables, so the schema comes second | §2 |
| `MigrationContext`, `AlterTable`, the `Migrator` methods and `MigrationTesting` carry no isolation | all are `@DatabaseActor` | The worked migrations did not compile (a builder closure crossed from the `@DatabaseActor` body to a nonisolated method). The other fix, `@Sendable` closures, lets a second instance on the file wait out the whole busy timeout | `09` §3.2, `09` §3.3, `09` §3.4, `10` §6.7 rule 8 |
| `open` sets the journal mode, then `migrate` finds the database unmanaged | `open` reads whether the database is unmanaged before the journal-mode statement | A rollback-journal file was switched to WAL before `.unmanagedDatabase` was thrown; "nothing was written" was false | `10` §6.1 step 2.2, `09` §6.2 rule 10 |
| A write-protected file opened without `readOnly` reaches `migrate`, which refuses it | `open` throws `.unsupported("database file is write-protected; open it with readOnly: true")` right after opening | The journal-mode statement failed first with SQLite's read-only error unless the file already had the mode | `10` §6.1 step 1 |
| A read-only `open` issues no statement that reads the file | it reads the journal mode, so a file SQLite cannot read fails in `open` | The failure surfaced at the first fetch | `10` §6.1 step 2.2 |
| `MigrationContext.execute` and `fetch` pass every statement to LoomCore | they refuse `BEGIN`, `COMMIT`, `END` and `ROLLBACK` | A `COMMIT` in a body made half a migration durable without its log row | `09` §6.17 rule 57 |
| `dropColumn` passes every column to SQLite | it refuses the child column of a foreign key | SQLite drops such a column when the key is written inline, as `addColumn(references:)` writes it, and refuses when it is a table constraint, as a fresh install writes it | `09` §6.17 rule 58 |
| `addColumn` refuses two shapes | three: also a literal default of another storage class on a `STRICT` table | On SQLite 3.54.0 the third passes on an empty table and fails with `type mismatch on DEFAULT` on one with rows; 3.43.2 accepts it on both and leaves values of the wrong class | `09` §6.15 rule 51 |
| Foreign keys are assumed enforced while `seed` runs | the fresh install ends with a foreign-key check, as a migration does | `seed` runs with whatever the connection has; with enforcement off an orphan row committed | `09` §6.9 rule 38 |
| An error caught from a step is always wrapped | when the task is cancelled at that moment, `migrate` throws `CancellationError` | A wait for another connection's lock is not interrupted by cancellation and ended as `.migrationFailed` with `.busy` underneath | `09` §6.14 rule 48 |
| A DEBUG mismatch rolls "the migration" back and the developer corrects its body | only the last pending migration is rolled back; the error names the ones the run had already committed (`SchemaDifference.committedMigrations`) | With two or more pending migrations the defect can be in one that is already committed, which a relaunch does not run again | `09` §6.3 rule 21, `11` §6.7 |
| Virtual tables and triggers are created by migrations | by `Migrator.seed` on a fresh install and by one migration on existing databases; the strict comparison knows virtual tables | A fresh install runs no migration body, so an FTS5 table never existed there | `09` §6.19 rule 60, `07` §9 |
| Names read from SQLite are compared as written | without regard to ASCII case, as SQLite resolves them, in the migrator and in change tracking | A trigger written `ON "v1"` for a view created as `"V1"` was not set aside and was lost; a region recorded as `USER_FILE` never matched a change reported as `User_File` | `09` §6.18 rule 59, `07` §6.14 rule 54 |
| `clearStatementCache()` came before the view step by the order of the rules and after it by its own text | once, at the end of a run that committed a step, before the settings are restored | Two rules gave two positions | `09` §6.3 rule 18 |
| Column values never appear in an error text (Loom's texts) | in no text that Loom or LoomCore composes; six LoomCore decode messages lose the value; `LoomORMError` declares its `description`; Foundation's coding errors are rendered by case and number of coding-path components where Loom embeds them | LoomCore's messages quoted the value (`from raw value …`) and become `localizedDescription` in 1.1.0; the reflected description of `.migrationFailed` printed the underlying error's debug text | `11` requirement 7, `11` §3, `12` §3.20, `12` §6.10 rule 50 |
| A caller that retries a busy open matches `.migrationFailed` and inspects `underlying` | `LoomORMError.isBusy(_:)` | The lock can be met at a statement outside a step, which throws the bare `LoomError`; in a rollback-journal mode that is the usual case | `11` §3, `11` §6.7 |
| A region holds the tables `SQLITE_READ` names | also the view or trigger through which a column is read; a whole-table entry absorbs a column set | A count or `EXISTS` on a view that SQLite flattens never named the view; a plain union turned "whole table" into "these columns" | `12` §6.3 rule 19 |
| Turning the double-quoted-string flags off leaves prepared statements as compiled | changing a flag expires them, and each is compiled again under the new setting | Measured; the earlier text was wrong | `12` §6.10 rule 48 |
| Named operator methods promised as thin wrappers, declared nowhere | declared once per name over `Bindable.NonNull`, a new associated type in LoomCore; the budget rule gives five operator comparisons per closure as the ceiling | Operator chains take seconds from seven comparisons on and mostly fail at nine; a method with LoomCore's overload set is no cheaper | `03` §3.6, `03` §6.5, `12` §3.21 |
| `fetchCount()` uses `SELECT COUNT(*) FROM …` unless the query is grouped, distinct or limited | only for whole-record queries without `GROUP BY`, `HAVING`, `DISTINCT`, `LIMIT` and `OFFSET`; every other query is counted through a subquery | An aggregate projection without `GROUP BY` returns one row, which the short form counted as the number of source rows | `03` §6.2 rule 10 |
| Rowid precision for every `Int`-keyed type | not for a fetch whose relationship loads read the type's own table | A change to a child row of `Node.children: [Node]` never matched the filter on the parent's rowid | `07` §6.9 rule 34, `08` §6.8 rule 32 |
| The `@Fetch` task is a plain `Task {}` | detached, and guarded by a generation number | Started inside a transaction scope it inherited the scope's token and failed for good; a cancelled task could still assign after a re-subscription | `07` §6.11 rule 45 |
| A subscription started after `close()` throws `.databaseClosed` | it ends normally, like one registered before the close | Which of the two a subscription racing with `close()` got was decided by task scheduling | `07` §6.5 rule 26, `10` §6.8 |
| `live(…)` returns a registered object at once | a caller outside every transaction waits until an object created inside an open transaction has been read again | The identity map handed uncommitted values to tasks outside the transaction | `08` §6.10 rule 34 |
| A failed refresh pass ends for every type and waits for the next batch | a busy or interrupted pass is retried; any other failure stops the failing type only | A transient lock left objects stale, and one row that could not be decoded froze every live object | `08` §6.3 rule 16 |
| `import Loom` and what it brings was unspecified | `Loom` re-exports `LoomCore` | Generated code names `LoomCore.` types, which must resolve in the user's file | `00` Conventions 8 |
| The macro adds `Identifiable` to the model | it never writes `Identifiable`; the conformance comes from `Identified` | A model that states `Identifiable` itself failed with "redundant conformance", an error | `01` §3.5, `02` §6.10 rule 1 |
| By-key statements name key and version columns bare (`WHERE "id" = ?`) | every column that is read is table-qualified; a column named as a target stays bare | With SQLite's default for double-quoted strings, a bare name that matches no column is a string literal: such a `DELETE` on a database opened without Loom's settings deleted every row | `01` §5 rule 1, `02` requirement 10, `04` requirement 24 |
| Generated code refers to stored members by name | through `self.` | A column named like a generated local (`result`, `qualifier`, `index`, `stmt`) did not compile | `01` §6.8 |
| Any table name is accepted; any model name is accepted | a table named `excluded` is refused, and so is a model named `ID`, `Live`, `Columns`, `Draft`, `Patch` or `OwningRecord` | An upsert into a table named `excluded` returned the old row and changed nothing, without an error; the model names collide with generated members | `01` §6.6, `01` §6.2 |
| A model is a top-level type | a nested model is supported, with qualified names in the expansion; local, generic-nested and `private` nested models are refused by the compiler | The expansion wrote bare names that do not resolve in an extension of a nested type | `01` requirement 25, `01` §6.4 |
| `default: .value(v)` and `ColumnSchema.defaultSQL` were connected by no rule | the macro renders `try! (v as T).asSQLLiteral()`; the texts are listed and compared verbatim by the strict comparison | Two implementations could render `true` as `1` or `TRUE`, and a migration could not know which text to write | `01` §6.9, `09` §6.4 rule 26 |
| Every `Int`-family key is treated as a rowid | only a key whose type is written `Int`, `Int32` or `Int64`; a key typed `X.ID`, through an alias or with a user type is explicit | The macro cannot see through another type's `ID`; guessing wrong would bind no key on insert | `02` §6.4 rule 6 |
| An insert list may be empty or lack the key | a model needs an insertable column, and a primary-key column cannot be `insert: false` | `INSERT INTO "t" () VALUES ()` is a syntax error, and an upsert without the key in its insert list stored a second row | `01` §6.6, `04` requirement 22 |
| A write method returns "the stored row" | the row as the statement wrote it, before `AFTER` triggers | `RETURNING` reports the row before `AFTER` triggers run | `04` §6.1 rule 6 |
| An insert or upsert always returns a row | one that a `BEFORE` trigger skips with `RAISE(IGNORE)` throws `.unsupported`; `insertIfAbsent` returns `nil`; a skipped update is classified like an empty result | SQLite returns no row and no error; the method had nothing to return | `04` §6.1 rule 7, `11` §6.8 |
| `find(ids:)` and the relationship loader each render their own `IN` text | one renderer, one text, without outer parentheses | Two texts for one statement meant two cache entries and two shapes for the tests to pin | `05` requirement 26, `02` §6.7 rule 6 |
| `db.update(note.id) { … }` on a key shared with another record's `ID` type was unspecified | the id's owner type is the one addressed; the `update(T.self, id:)` form names another | `note.id` is a `File.ID`, so the closure form patched `File` | `04` §6.14 |

### Confirmed by the project owner

On 2026-12-24 the project owner confirmed, in two rounds, every decision that the review passes had left for them: first those of the second and the third pass, then, after the final review, its decisions and the five questions that had stayed marked for decision. Each was confirmed as specified, with the alternatives named in its question put beside it. Each is specified where the reference points; the open questions among them are marked **decided** above.

From the final review (second round), with the alternative that was not taken:

- Plain Swift optionals keep their own `== nil` through eight overloads on `Optional where Wrapped: Bindable`; not four, not a marker protocol (`12` §3.12, `12` Q12).
- `fetchOne` renders a literal `LIMIT 1`, and `limit(_:)` and `offset(_:)` stay bound; not every `LIMIT` as a literal, not `SQLITE_DBCONFIG_ENABLE_QPSG` (`03` §6.2 rule 9, `03` Q11).
- A row write whose returned row cannot be decoded stays written; no savepoint per write (`04` §6.1 rule 8, `04` Q10).
- The deployment targets stay at iOS 17 and macOS 14, and the oldest system SQLite is measured in Phase 2; the floor is not raised now (`09` Q10, §2 Phase 2 item 5).
- The associated type of `DraftProtocol` and `PatchProtocol` is `OwningRecord`, and that name is reserved; not `Owner` kept as a reserved name (`01` §3.3, `01` §6.8 rule 7, `04` §3.1).
- `IdentifiedTableRecord` requires `upsertUpdatesOnConflict`; the form of `upsert` is not inferred from the SQL text (`04` §3.1, `04` §6.7 rule 4).
- `recordingExecutedSQL(allTasks:_:)` records every stepped statement, LoomCore's own transaction statements included, and `StatementStatistics.prepares` does not count those; not the caller's statements alone (`12` §3.15, `12` §6.7 rule 38).
- A Foundation coding error in a text Loom composes prints its case and the number of coding-path components; not the path, not the case alone (`11` §3).
- The `detail` of the `foreignKey`, `indexDefinition` and `trigger` differences is diagnostic text outside the stability promise; no fixed format per case (`09` §3.1, `11` §3).
- `Draft.id` has a default only for a key whose `RawID` is written `UUID` or `Foundation.UUID`; not no default at all (`02` §6.3 rule 5).
- `SchemaDifference.missingTable(_:presentAs:)` and `rebuildTable(_:strict:withoutRowID:_:copying:)` (`09` §3.1, `09` §3.3).
- The declarations of `UUIDText` and `EpochMilliseconds` (`01` §3.4).
- What Phase 1 delivers beyond the model layer: the declaration of `Live`, the `Schema` value, `isBusy(_:)` and the two step names of `Migrator` (§2).

Open since earlier passes, confirmed in the second round:

- The authorizer answers `SQLITE_IGNORE` to the truncate optimisation while tracking is installed; no change-count comparison (`07` Q1).
- `@Fetch` without a database is `.loading`, not `.failed` (`07` Q6).
- A journal mode that SQLite does not apply makes `open` throw `.unsupported`; no silent fall-back (`10` §6.1 step 2.2, `10` Q1).
- Loom's entry point keeps the name `open(url:configuration:)`; not `openManaged` (`10` Q6).
- The untyped `in` overloads are deprecated in LoomCore 1.1.0 and removed in 2.0; not removed in 1.1.0 (`12` Q3).

From the third pass:

- The migration DSL (`MigrationContext`, `AlterTable`, the `Migrator` methods, `MigrationTesting`) is `@DatabaseActor` (`09` §3.2, `09` §3.3, `09` §3.4).
- No column value appears in a text that Loom or LoomCore composes; six LoomCore decode messages lose the value they quote (`11` requirement 7, `12` §3.20, `12` Q10).
- The named comparison methods are declared once per name over `Bindable.NonNull`, an associated type LoomCore 1.1.0 adds; five operator comparisons per closure is the documented ceiling (`03` §3.6, `03` §6.5, `12` §3.21).
- `open` refuses an unmanaged database before it writes anything, and a write-protected file unless `readOnly` is set (`10` §6.1 steps 1 and 2.2).
- Virtual tables and triggers are created in `Migrator.seed` and in one migration; `INSTEAD OF` triggers on views of `Schema` are a documented limit (`09` §6.19, `09` Q11).
- Subscribing to an observation on a closed database ends the sequence normally (`07` §6.5 rule 26, `07` Q16).
- A `live(…)` caller outside every transaction waits until an unverified object has been read again; a busy or interrupted refresh pass is retried three times, 100 ms apart (`08` §6.10 rule 34, `08` §6.3 rule 16, `08` Q8, `08` Q9).
- Loom treats a key as the rowid only when its type is written `Int`, `Int32` or `Int64` (`02` §6.4 rule 6).
- An insert or upsert that a trigger skips with `RAISE(IGNORE)` throws `.unsupported`; a skipped unchecked update reports `.notFound` (`04` §6.1 rule 7, `04` Q9).
- A DEBUG schema mismatch rolls back only the last pending migration and names the ones already committed (`09` §6.3 rule 21, `09` Q12).
- Two `Database` instances on one file in one process are a documented limit (`10` §6.9, `10` Q8).
- No write method is `@discardableResult` (`04` Q8).

From the second pass:

- One query type per number of tables, `Query` to `Query5`, with at most four joins (`03` §3.1, `03` Q5).
- LoomCore 1.1.0 gains the C target `LoomCoreShims` (`12` §3.18).
- `ForeignKeyInfo.to` becomes `String?` (`12` Q7).
- The macros synthesise `Equatable` only; `Hashable` is the author's to write (`01` §6.5).
- `legacy_alter_table` and the double-quoted-string setting are not fields of `DatabaseConfiguration` (`10` Q4).
- `MigrationContext.database` is removed; `seed` is a closure over the `Database` (`09` §3.2, `09` §3.3).
- `user_version` is written inside each migration's transaction and nowhere else (`09` §6.3 rule 20).
- A write-protected file opened without `readOnly` is refused (`10` §6.1 step 1).
- The phase order of §2.

No item is marked **decision** after the second round. What the owner was not asked one by one is the remaining rows of the two tables, "Decisions that changed during review" above and "Changed in the final review" below: corrections that an experiment forced, and the open questions that proceed on a proposed default.

### Changed in the final review

The final review of 2026-12-24 came after the first round of confirmation. It reproduced every finding before fixing it (§5.1). Most rows of the table are corrections an experiment forced, or texts and declarations an implementer would otherwise have had to invent; they were not put to the project owner one by one. The ones that choose between real alternatives, or that change a public name or signature, are listed first; the owner confirmed each of them as specified on 2026-12-24, in the second round ("Confirmed by the project owner" above).

Put to the owner and confirmed:

- `12` Q12 — plain Swift optionals keep Swift's own `== nil` through eight overloads on `Optional where Wrapped: Bindable` that take `_OptionalNilComparisonType`, four for an optional and four for an optional of an optional (chosen) vs the first four alone vs declaring the `SQLNull` operators on a marker protocol that only expression nodes adopt (`12` §3.12). With the eight, one comparison stops compiling: `!= nil` on an optional nested three or more levels deep, outside a `Bool` context. Phase 0, PR 9.
- `03` Q11 — `fetchOne` renders a literal `LIMIT 1`; `limit(_:)` and `offset(_:)` stay bound (`03` §6.2 rule 9). Phase 4.
- `04` Q10 — a row write whose returned row cannot be decoded stays written (`04` §6.1 rule 8). Phase 3.
- `09` Q10 — the supported SQLite versions: deployment targets kept, the migrator suites run on an iOS 17.0 runtime in Phase 2, the floor raised to iOS 17.2 and macOS 14.2 if that library differs in a way a rule depends on.
- The associated type of `DraftProtocol` and `PatchProtocol` is named `OwningRecord`, not `Owner`, and `OwningRecord` joins the reserved model names (`01` §3.3, `01` §6.8 rule 7, `04` §3.1). Phase 1.
- `IdentifiedTableRecord` gains the requirement `upsertUpdatesOnConflict` (`04` §3.1, `01` §5 rule 6). Phase 1.
- `recordingExecutedSQL` gains `allTasks:` and records LoomCore's own transaction statements; `StatementStatistics.prepares` does not count them (`12` §3.15). Phase 0, PR 10.
- Two public signatures of the migration layer: `SchemaDifference.missingTable(_:presentAs:)` and `rebuildTable(_:strict:withoutRowID:_:copying:)` (`09` §3.1, `09` §3.3). Phases 1 and 2.
- A Foundation coding error embedded in a text Loom composes prints its case and the number of coding-path components, not the path (`11` §3). This narrows a rendering that belonged to a decision confirmed in the third pass, in the direction of that decision. Phase 1.
- The `detail` of the `foreignKey`, `indexDefinition` and `trigger` differences is diagnostic text outside the stability promise of `errorDescription` (chosen) vs a fixed format for each (`09` §3.1, `11` §3). Phase 1.
- `Draft.id` gets a default only for a key declared with `typealias RawID` written `UUID` or `Foundation.UUID` (`02` §6.3 rule 5). Phase 1.
- The declarations of `UUIDText` and `EpochMilliseconds`: upper-case text and byte-wise comparison for the first, rounding to the nearest millisecond and clamping for the second (`01` §3.4). Phase 1.
- What Phase 1 delivers beyond the model layer: the declaration of `Live`, the `Schema` value, `isBusy(_:)` and the two step names of `Migrator` (§2).

| Earlier | Now | Why | Spec |
|---|---|---|---|
| `Draft` and `Patch` name their record through an associated type and alias called `Owner` | `OwningRecord`; a model of that name, and a copied type that begins with it, are refused (`table.reservedTypeName`) | Inside `Draft` and `Patch` the alias hides an outer type of the same name: a model named `Owner` gave "type alias 'Owner' references itself", and `Owner.ID` in another model meant that model's own `ID` | `01` §3.3, `01` §6.6, `01` §6.8 rule 7, `04` §3.1 |
| Written types and initial values are copied as written into every generated type | in `Columns`, `Draft`, `Patch` and a composite `ID`, `Self` is written as the model's name; the memberwise `init` and the extensions keep it | In a nested type `Self` is that type: "'ID' is not a member type of struct 'Node.Columns'", "type 'Counter.Draft' has no member 'start'" | `01` §6.8 rule 6, `01` requirement 26, `02` §6.9 rule 1 |
| `upsert` and `save` tell a `DO NOTHING` upsert from a `DO UPDATE` one by a means no spec named | they read `T.upsertUpdatesOnConflict`, which the macro emits after `upsertSQL`; the generated extension has one member order in every printed expansion | A statement that returns no row is otherwise ambiguous, and `updateSQL == selectByIDSQL` does not decide it: a table whose other columns are all `insert: false` but updatable has a real `UPDATE` and a `DO NOTHING` upsert | `04` §3.1, `04` §5.7, `04` §6.7 rule 4, `01` §5 rule 6 |
| Every write statement is stepped to `SQLITE_DONE`, and a write that throws has written nothing | a decoding failure of the returned row leaves the write in place; outside a transaction scope it is committed and observers are notified, inside one it rolls back with the scope | SQLite makes every change of a `RETURNING` statement in its first step, and resetting the abandoned statement ends the autocommit transaction | `04` §6.1 rules 3 and 8, `04` requirement 26, `11` §6.3 |
| `fetchOne` binds its limit (`LIMIT ?`) | it renders a literal `LIMIT 1`; an offset stays bound, and so do the counts of `limit(_:)` and `offset(_:)` | SQLite 3.54.0 compiles a statement with a bound `LIMIT` again on every execution; "one prepared statement for every page" is a statement about LoomCore's cache, not about SQLite's compile work | `03` requirement 7, `03` §6.2 rules 5, 9 and 11, `10` §6.6 rule 2 |
| Several `where` calls render `( p1 ) AND ( p2 )`; `having` had no rendering rule; a second `group(by:)` was unspecified | a left fold into `BinaryOperation`, the text `&&` gives in one closure; `having` folds the same way; `group(by:)` appends | That is what LoomCore renders, and the rule contradicted itself | `03` §6.2 rule 8, `03` §5 rows 25 and 26 |
| "All execution goes through `cached {}`" | every query does; a raw `db.fetch(_:as:)` is cached only inside the caller's own `cached {}` | `10` §6.6 rule 3 said so already | `03` requirement 8, `03` §3.7, `03` §6.3 rule 20 |
| The rows of `03` §5 that only execute are compared through `statement()` | through `recordingExecutedSQL` | `update`, `delete` and `fetchCount` have no public rendering | `03` §11 |
| `.and` / `.or` between operator comparisons is slower than `&&` / `\|\|` (eight terms: 5.8 s against 2.6 s) | no faster: 0.8 to 1.1 times the `&&` / `\|\|` time | The earlier figures did not reproduce | `03` §6.5 rule 30 |
| `UUIDText` and `EpochMilliseconds` were two rows of a table | declared, with letter case, rounding (nearest millisecond, a tie away from zero, clamped), the error for malformed text and the literal forms | An implementer had nothing to build from | `01` §3.4, `01` §6.9 rule 4 |
| Table-level `formerly:` is "used by schema validation and `rebuildTable`"; `SchemaDifference.missingTable(String)` | read by schema validation only, which reports `missingTable(_:presentAs:)` for a pending rename | Nothing read the declared argument, and `rebuildTable` never did | `01` §3.5, `09` §3.1, `09` §6.4 rules 24 and 27 |
| The order of `schema.indexes` was unstated | source order of the struct body; `createIndexSQL()` renders the derived foreign-key indexes after the declared ones | Expansion tests compare byte for byte and `renderDDL()` is compared with a snapshot | `01` §3.6, `09` §6.1 rule 6 |
| Three key diagnostics were named without identifier or message | rows with identifier, severity and message: `table.rawIDWithoutIDProperty`, `table.idTypeWithRawID`, `table.withoutRowIDWithoutKey` | Tests assert them | `01` §6.6, `02` §4.1 |
| Every UUID key gets a `Draft.id` default | only a key declared with `typealias RawID` written `UUID` or `Foundation.UUID`; the default calls the type as it is written | The macro sees spellings. For a bare `var id: UUID` the default would read `UUID(UUID())`, and in a module with its own `UUID` type `ID(UUID())` constructs the wrong one | `02` §6.3 rule 5, `04` §4.1 |
| A keyless foreign-key target throws `.unsupported` "when the schema is rendered or a relationship is resolved" | at DDL rendering and from `resolvedTargetColumns()`; relationship loading never throws it | The loader reads the descriptor's own columns | `02` §6.9 rule 3, `11` §6.8 |
| The DEBUG fault for a view key that yields two rows names "the view and the key" | the view and its key columns, never the key value | The key value is stored data | `02` §6.13 rule 2 |
| `relation.notARelationship` only for `@Relation` without arguments | with or without arguments, on a property that `05` §4.4 classifies as a column (its rule 8 or rule 10) | `@Relation(via:)` on such a property had no diagnostic | `05` §4.4, `05` §4.5 |
| The version column: insert "binds `0`" | writes the literal `0` and binds nothing | It contradicted the generated binder | `01` §3.6 |
| Foundation coding errors embedded in Loom's texts print case and coding path | case and number of coding-path components; the type name alone for a case this build does not know | For a dictionary-typed JSON column a path component is a dictionary key, which is stored data | `11` requirement 7, `11` §3, `08` §6.3 rule 16 |
| `checkViolation(message:)` carries "the expression as written" | SQLite's text, which is the leading identifier alone when an unnamed check starts with a quoted identifier | Measured: two checks on one column give one message | `11` §6.1 rule 7, `11` Q8 |
| The `UNIQUE` message is split on `", "` | `index '` first, then the table from the first item and a split on `", <table>."`; a text that does not fit gives `columns: []`, and for `NOT NULL` `column: ""` | Column and index names may hold commas and dots | `11` §6.1 rules 4 and 5 |
| "No error is retried automatically", without exception | for the calls the application made; the three internal retries are listed | It contradicted the live refresh, the journal-mode statement of `open` and the polling read | `11` §7 |
| "A `LoomError` never quotes a stored or bound value" | true of the messages LoomCore composes and of SQLite's constraint messages; FTS5 query text and JSON paths are bound text that SQLite repeats | Measured | `11` requirement 7, `11` §6.9 |
| `schemaMismatch` prints "one line per difference" | a fixed line for every `SchemaDifference` case; the `detail` that ends three of them is diagnostic text outside the stability promise | The description is called stable and had no format | `11` §3, `09` §3.1 |
| The texts of the bulk-write refusals and of the foreign-key check were left to the implementer; the journal-mode message interpolated an enum, which prints the case name | fixed texts, quoted alike by every spec; the journal-mode message uses the raw values | Tests compare them | `03` §6.4 rule 21, `09` §6.3 rule 17, `10` §6.1 step 2.2, `11` §6.7, `11` §6.8 |
| `Live` arrives in Phase 6, `Schema` in Phase 2, `isBusy(_:)` in no phase | Phase 1 declares the part of `Live` in `08` §3.2, the `Schema` value with `renderDDL()`, `isBusy(_:)` and the two step names of `Migrator` | The expansion of every keyed model names `Loom.Live`; `RelationshipLoader.validate` takes a `Schema`; the description of `.migrationFailed` reads the names | §2, `08` §3.2 |
| `close()` between the two hops of a `live(…)` call, and the end of a refresh pass, were unspecified | each hop resolves the registry again and the call throws `.databaseClosed`; a pass tests for remaining work and clears `refreshTask` in one actor step | A kept reference registered into a cleared registry; with a suspension between test and clearing a registration was stranded in 275 of 400 rounds | `08` §6.1 rule 5, `08` §6.3 rule 14 |
| Nested recording scopes "collect independently and each reports its own region" | each reports its own region, and an inner scope's reads are also part of every enclosing scope's region | The doc comment contradicted the rule on which `07` and `08` depend | `12` §6.3 rule 23, `07` §3.1 |
| A cached statement's region is recorded again after a schema change and for `LIKE ?` | also for `GLOB ?` and, on SQLite 3.54.0, for a bound `LIMIT` | Measured on both libraries | `07` §6.9 rule 38, `12` §6.3 rules 21–22 |
| `db.observe(User.self, id:)` is shown with the `= ?` statement | with the `IN (?)` statement of `find(ids:)` | `observe(_:id:)` fetches through `findRecordingRelationships` | `07` §5 |
| Test plans counted bound ids, wrote `BEGIN IMMEDIATE` and `COMMIT`, and asserted the statements of other tasks through a recording that sees the calling task | statement counts with chunk and padding sizes; LoomCore's exact transaction texts; `recordingExecutedSQL(allTasks: true)` where a refetch, a refresh pass or a polling tick is asserted | `find(ids:)` pads its chunks, and the recording holds LoomCore's own statements | §11 of `02` to `11`, `12` §3.15 |
| `rebuildTable(_:_:copying:)` always creates a `STRICT` rowid table | `rebuildTable(_:strict:withoutRowID:_:copying:)`, the options rendered as for `createTable` | A `strict: false` or `WITHOUT ROWID` table could not be rebuilt to match a fresh install | `09` §3.3, `09` §6.5 rule 30 |
| `renderDDL()` ends a statement with `;` on its last line; the table order is "broken arbitrarily" | the terminator stands on a line of its own; the order is stable (the first table in `Schema.tables` whose targets are placed) | A view that ends in a `--` comment swallowed the `;`; `assertNoPendingModelChanges` compares the text with a snapshot | `09` §3.1, `09` §6.1 rule 8 |
| The set-aside read selects `type`, `name` and `sql` | also `tbl_name` | The rules attach a trigger to its view by `tbl_name` | `09` §5.2, `09` §6.12 rule 43 |
| The three refusals of `addColumn` mirror what SQLite does on a table with rows | the third is SQLite 3.54.0 behaviour; on 3.43.2 the refusal of `addColumn` is the only protection of a `STRICT` table, and the whole-table pass after `ADD COLUMN` does not exist there; the `REFERENCES` restriction applies to a table with rows only | Measured on both libraries | `09` §6.15 rules 51 and 52, `09` requirement 20 |
| Setting the journal mode a file already has "takes no lock and succeeds whatever other connections are doing"; the switch to WAL "leaves `-wal` and `-shm` files" | true in WAL only: a rollback-journal file under another connection's exclusive lock waits and fails busy; the switch creates no side file until the next read | Measured on both libraries | `10` §6.1 step 2.2 |
| `upsert` and `save` are single statements | a `DO NOTHING` upsert runs `selectByIDSQL` as a second statement when the first returned no row | `04` §6.7 rule 4 | `10` §6.5 |
| "The SQLite 3.43 floor could not be run" | measured on 3.54.0 and on 3.43.2; the system library of iOS 17.0 and macOS 14.0 is older than 3.43.2 and was not run | 3.43.2 was released after those two systems shipped | `00`, `09` Q10, §5 |
| `== nil` and `!= nil` are declared on `Expression` and nothing more | also eight overloads on `Optional where Wrapped: Bindable`, which keep the comparison of a plain optional, and of an optional of an optional, Swift's own | `Optional` is an `Expression` when its wrapped type is `Bindable`, so `let has = user.name != nil` was "ambiguous use of operator '!='" in every module that imports LoomCore | `12` §3.12, `12` requirement 13, `12` Q12 |
| `ForeignKeyInfo.to` is the one source-incompatible change of LoomCore 1.1.0 | two changes can stop correct code from compiling; ordinary code meets one, `ForeignKeyInfo.to`. The other is `!= nil` on an optional nested three or more levels deep, outside a `Bool` context | The type checker does not try the `Optional` overloads for a deeper operand | `12` §6.9 rules 43 and 45 |
| `recordingExecutedSQL` records what `exec`, `query` and `execScript` step in the calling task; `prepares` counts every prepare that produced a statement | it records every stepped statement, a failed step included, and LoomCore's own transaction statements under their exact texts; with `allTasks: true`, the statements of every task. `prepares` counts the statements compiled for the caller | Test plans assert `BEGIN` and `COMMIT` and the statements of Loom's detached tasks, and "a second identical round adds nothing to `prepares`" has to hold for a round that opens a transaction | `12` §3.15, `12` §6.7 rule 38 |
| Typed `in` has the wrapped-type variant for `array:` only | for `array:`, `values:` and `subquery:`, plus a subquery of the optional type | The other call shapes resolved to the deprecated untyped overloads, whose warning is an error under `-warnings-as-errors` | `12` §3.13, `12` §6.9 rule 44 |
| The shim target uses the module map SwiftPM generates | a hand-written module map, and its include path in `.bin/doc-check.swift` | `.bin/doc-check` failed on 318 snippets with `missing required module 'LoomCoreShims'` | `12` §3.18 |
| Two sites construct `LoomError.sqlite` directly | three, and at the open site the extended code is read before `sqlite3_close` | A site was missed; closing first loses the code | `12` §6.4 rule 24 |
| The cancellable busy wait "wraps `BEGIN`" | it also maps `.busy` like `.interrupt` when the task is cancelled and narrows the contract of `withInterruptOnCancellation`; a task that is already cancelled throws before `BEGIN` and its body does not run | The change is observable and was missing from the compatibility list | `12` §6.8 rule 40, `12` §6.9 rule 43 |
| The PR list names no test infrastructure | what each PR adds to tests and CI: compile fixtures with their script, an Address Sanitizer step, exit tests, a client test target, the five existing assertions PR 5 changes, a way to make `ROLLBACK` fail | A deliberate use of a deprecated overload cannot live in a test target that builds with `-warnings-as-errors` | `12` §11, `12` §12 |

## 5. Verification of this spec set

### 5.1 Checked by experiment

Claims that the specs depend on and that were checked against a compiler or SQLite, not only reasoned about: Swift 6.4.2 and Apple's SQLite 3.54.0, the system library of macOS 27. One probe program also ran on Apple's SQLite 3.43.2, the library of the iOS 18.6 simulator runtime; a row that names both versions was measured on both, and the differences are listed after the table. A row that names no version was measured on 3.54.0. Isolation claims were checked with `-emit-sil`; `-typecheck` alone does not run the region-isolation checker.

| Claim | Spec |
|---|---|
| `expr == nil` with an available `SQLNull` overload renders `IS NULL`; without one it compiles to the constant `false` | `03` §3.6, `12` §3.12 |
| A query type with a parameter pack of joins: nothing can follow the first `join` in one expression ("pack expansion requires that … have the same shape") | `03` §10 |
| One query type per number of tables: chains with zero to four joins and every clause type-check in under 30 ms; each of 31 mistakes gets its own message in under 200 ms; inferred types match the written ones | `03` §3.1, `03` §6.5, `03` §6.9 rule 45 |
| Chained single-value `select` keeps its type: `observe` picks the deduplicating overload and `.subquery` compiles in the same expression | `03` §3.3 |
| Bulk writes on a joined or projected query, a fifth join, and an optional record as `From` are compile errors with the quoted messages | `03` §3.5, `03` §6.9 rule 41, `03` §3.4 |
| `Fetch`, `FetchOne` and repository `observe` over `some QueryProtocol<…>` bind the `Equatable` overload for records and single values and the plain one for tuples | `07` §3.5, `06` §3.2 |
| A query built from closures that capture a non-`Sendable` object crosses to a detached task | `03` §3.1 |
| Bulk `update { }` needs `isolation:` and a `Sendable` `Updates` to be callable from actor-isolated code | `03` §3.5 |
| Comparing `User.ID` with `File.ID`, and a mismatched subquery `in`, do not compile | `03` §6.6 |
| `@Table(indexes: [.unique(\Tag.ownerID, …)])` fails with "circular reference resolving attached macro"; `#Unique<Tag>(\.ownerID, \.label)` in the body compiles | `01` §3.5 |
| `@Relation(via: \.fileID)` does not compile; `\Revision.fileID` and `\Self.fileID` do | `05` §4.3 |
| `@Column(as:default:)` argument order; `@View` next to `import SwiftUI`; `@Table` on a `private` struct | `01` §6.7, §12, §6.4 |
| Single-value `Codable` and `CodingKeyRepresentable` on a generic `EntityID` encode as the bare raw value and as dictionary keys | `02` §3 |
| `any AnyKeyPath & Sendable` can be stored in a `Sendable` struct and applied after a cast to `AnyKeyPath` | `02` §3, `05` §6.3 |
| A method with `isolation: isolated (any Actor)? = #isolation` on the `@DatabaseActor` class runs its closure in the caller's isolation | `04` §6.13 |
| Upsert with numbered placeholders writes the bound value on conflict and the default on insert | `04` §6.7 |
| Qualified `RETURNING`, `"excluded"`, `WITHOUT ROWID, STRICT` order, a row value `IN (VALUES …)` | `01` §5, `04` §5, `09` §6.1 rule 3, `02` §6.7 rule 3 |
| `SQLITE_IGNORE` on `SQLITE_DELETE` turns `DROP TABLE` into a no-op unless the drop is exempted | `12` §6.2 |
| The update hook reports rows changed by triggers and foreign-key actions, does not report the row removed by `REPLACE`; the commit hook does not fire for a deferred transaction that only read, and fires with nothing changed for an immediate one that wrote nothing | `07` §6.7 |
| `INSERT … ON CONFLICT DO NOTHING RETURNING` returns no row on a `UNIQUE` or key conflict and raises on `CHECK` and `NOT NULL` failures, where `INSERT OR IGNORE` skips the row silently | `04` §6.2 rule 7 |
| A plain class in `@State` does not re-render on mutation and an `@Observable` one does; two initializers bind the `Equatable` overload; a wrapper without a database stays loading and subscribes later; releasing the view cancels the task; `@preconcurrency DynamicProperty` is needed in Swift 6 mode | `07` §3.5, §6.11 |
| `Live` as `@Observable @MainActor @dynamicMemberLookup` with `nonisolated let id`: compiles, `Identifiable`, equal snapshots notify nobody, `id` reads are not tracked | `08` §3, §6.5 |
| `ON DELETE RESTRICT` fails with extended code 1811, `NO ACTION` and a dangling child with 787, all with the message `FOREIGN KEY constraint failed` (3.54.0 and 3.43.2) | `11` §6.1 |
| Apple's SQLite 3.54.0 and 3.43.2 have `DQS_DML`, `DQS_DDL` and `legacy_alter_table` on. With the two string flags off, a misspelt quoted column fails in `UPDATE`, `CREATE INDEX` and `CHECK`; `CREATE VIEW` succeeds and the view fails when read; `"excluded"` still works | `12` §6.10, `10` §6.1 |
| A C target wrapping `sqlite3_db_config` builds with the package for macOS and the iOS simulator | `12` §3.18 |
| `ALTER TABLE … RENAME` across `legacy_alter_table` on and off, `foreign_keys` on and off: what is rewritten in foreign keys, views and triggers; a dangling view makes a rename of an unrelated table fail with the setting off; the setting is not undone by `ROLLBACK` | `12` §6.10 rule 46, `09` §6.11, §6.12 |
| `ADD COLUMN` with `NOT NULL` and no default, or with a non-constant default, succeeds on an empty table and fails on one with rows | `09` §6.15 |
| `CREATE INDEX` on a missing quoted column succeeds while double-quoted strings are on; stored view text has no trailing `;`; `AUTOINCREMENT` counters survive a rebuild only when `sqlite_sequence` is carried over | `09` §6.5 rule 30, §6.3 rule 19 |
| FTS5: the authorizer reports reads under the virtual table's name and the update hook reports writes under the shadow tables' names | `07` §6.13 |
| A statement with `LIKE ?` or `GLOB ?` is re-prepared on every execution that follows a bind and reports its reads again each time, on 3.54.0 and 3.43.2. One with a bound `LIMIT` (`LIMIT ?`, `LIMIT ? OFFSET ?`, a counted subquery with `LIMIT ?`) is on 3.54.0 only. `LIMIT 1`, `LIMIT 1 OFFSET ?`, `LIMIT 5 OFFSET ?`, `= ?`, `> ?` and `IN (?)` are on neither; with `SQLITE_DBCONFIG_ENABLE_QPSG` on, nothing is | `12` §6.3 rules 20–22, `03` §6.2 rule 9, `07` §6.9 rule 38 |
| A class nested in a `@DatabaseActor` type is not isolated unless it says so; `Task.detached { @DatabaseActor in … }` is rejected by the region-isolation checker and `Task.detached { await f() }` is accepted | `07` §3.4, `07` §6.1 rule 4 |
| `some Collection<ID>` cannot be forwarded to `DatabaseActor` ("sending 'ids' risks causing data races"); `some Collection<ID> & Sendable` can, and accepts arrays, sets, slices and dictionary keys | `02` §3 |
| A struct with a stored optional of its own type, and two structs holding each other, are rejected ("recursively contains it"); an array of its own type compiles | `05` §6.7 rule 2 |
| Macros: `Equatable`-only synthesis, a `@Table` struct in a function body, a `private` nested one, a `fileprivate` one | `01` §6.5, §6.4 |
| An `UPDATE`-shaped call that runs a `SELECT` leaves `sqlite3_total_changes` unchanged | `04` §6.3 rule 7 |
| Observation skeleton of `07` and `08` builds without warnings; registration and unregistration reach the actor in either order without leaking an observer; `next()` in a child task of a transaction body throws `.unsupported` also while a sibling holds a nested scope | `07` §6.1, `07` §6.6 rule 29 |
| Restoring connection settings in an unstructured `Task` runs after the migrating task is cancelled | `09` §6.11 rule 42 |
| Switching the journal mode: to WAL under a reader waits through the busy handler; to WAL under a writer, and away from WAL with any other connection open, fail at once with `SQLITE_BUSY`. The mode a file already has: in WAL it succeeds under everything; on a rollback-journal file it succeeds under a reader and under a writer that has not begun to commit, and under another connection's exclusive lock it waits through the busy handler and fails busy (3.54.0 and 3.43.2) | `10` §6.1 step 2 |
| A read transaction that tries to write after another connection committed fails at once with `SQLITE_BUSY_SNAPSHOT` (517), and against a writer with plain `SQLITE_BUSY`; an up-to-date `migrate` succeeds under a WAL writer | `10` §6.3 rule 5, `09` §6.3 rule 22 |
| With double-quoted strings off, `DEFAULT "x"` is still a text constant, and a table whose `CHECK` was stored leniently accepts writes and `ADD COLUMN`, and fails in a column rename, a table rename and `DROP COLUMN` with `error in table …: no such column…` (3.54.0 and 3.43.2) | `09` §6.11 rule 41, `10` §6.1 |
| `#Index<Self>(…)` and `#Unique<Self>(…)` inside a `@Table` struct compile and report a wrong member like the named form | `01` §3.5 |
| `@Entry public var loomDatabase: Database? = nil` type-checks with iOS 17 and macOS 14 as deployment targets | `10` §6.10 |
| Operator comparisons joined by `&&` or `\|\|` in one closure: four take 8–28 ms, five 24–120 ms, six 80–530 ms, seven 0.4–2.4 s, eight 1.8–6.9 s, and nine take 6.5 s in the cheapest case and otherwise fail with "unable to type-check this expression in reasonable time"; twelve spread over six `where` calls take 13 ms. A second set of 92 fixtures, measured in the final review, gave lower times in several rows (five: 20–84 ms, six: 46–292 ms, seven: 0.13–1.3 s) with the same ceiling of five and the same failures at nine; the table keeps the higher figures | `03` §6.5 rule 28 |
| `.and`/`.or` between operator comparisons is no faster than `&&`/`\|\|`: 0.8 to 1.1 times its time at seven and eight terms, and nine terms with literals fail either way | `03` §6.5 rule 30 |
| Named comparisons declared once over `NonNull`: eight terms 1.2 ms, 24 terms 4.5 ms, 48 terms 17 ms, with optional operands too; a method that mirrors LoomCore's overloads takes 260 ms at eight terms over optional columns and fails at twelve | `03` §6.5 rule 30, `03` §10 |
| LoomCore with `associatedtype NonNull = Self` on `Bindable` and `Optional.NonNull = Wrapped.NonNull` builds and passes its 625 tests; types conforming in another module get the default | `12` §3.21 |
| The eight named methods compile in a separate module in Swift 6 mode, render what the operators render for every optionality combination, and fail to compile with the quoted messages for a wrong value type, a wrong entity id and `eq(nil)` | `03` §3.6 |
| An aggregate projection without `GROUP BY` returns one row where the table has three, and one row where the `WHERE` matches none; `HAVING` without `GROUP BY` on a non-aggregate query is an error; `SELECT COUNT(*) FROM (SELECT col FROM t WHERE …)` has the plan of the short form | `03` §6.2 rule 10 |
| Apple's SQLite 3.54.0 and 3.43.2 are built with `ENABLE_UPDATE_DELETE_LIMIT`: `DELETE … ORDER BY … LIMIT 1` deletes one row | `03` §6.4 rule 21 |
| A join alias equal to another table's name is accepted while every column used exists in one of the two tables only, and fails once a column exists in both | `03` §6.9 rule 42 |
| A left join returns the same all-NULL columns for an unmatched row and for a row matched by an all-NULL keyless row | `03` §6.3 rule 15 |
| Passing the tuple a `select` closure returns to a `(repeat each T)` parameter crashes SILGen in Swift 6.4.2; a helper generic over one pack that takes the closure builds and decodes rows | `03` §6.10 rule 46 |
| A struct repository with `var database: Database` compiles; a class with a mutable `database` is rejected | `06` §4 rule 2 |
| Every by-key statement runs with table-qualified key and version predicates; a qualified name is a syntax error on the left of `SET` and in an `INSERT` column list and is accepted in `ON CONFLICT (…)` | `01` §5 rule 1 |
| With double-quoted strings on and a table without `id`: `WHERE "id" = ?1` bound to `'id'` selects, and with `DELETE` deletes, every row; the qualified form fails at prepare with `no such column` | `01` §5 rule 1 |
| An upsert into a table named `excluded` returns the old row and changes nothing, without an error; a column of that name is harmless | `01` §6.2 |
| `INSERT INTO "t" () VALUES ()` and `DEFAULT VALUES … ON CONFLICT` are syntax errors; an upsert whose insert list lacks the rowid key stores a second row | `01` §5 rule 4, `04` §6.2 rule 5 |
| `RETURNING` reports the row before `AFTER` triggers: an insert returns 0 while 42 is stored; an `AFTER INSERT` trigger that deletes the row still yields a returned row | `04` §6.1 rule 6 |
| A `BEFORE` trigger with `RAISE(IGNORE)` makes `INSERT`, both upsert branches, `UPDATE` and `DELETE` return no row and no error; `RAISE(ABORT, 'm')` fails with 1811 and the message `m` | `04` §6.1 rule 7 |
| After the highest key is deleted, a plain rowid table reuses it and an `AUTOINCREMENT` table does not | `04` §6.2 rule 1 |
| The to-many batch of `05` §5.4 searches its index and sorts in a temporary b-tree; the composite `find(ids:)` without outer parentheses searches the key's index for 2 and for 500 rows | `05` §5.4, `02` §6.7 |
| Each default text the macro renders (`TRUE`, `1.0`, `1e-05`, `'it''s'`, `X'dead'`, `9.0e999`, …) is stored verbatim in `sqlite_schema.sql`, passes `ADD COLUMN` on a `STRICT` table with rows and leaves a value of the column's storage class there (3.54.0 and 3.43.2) | `01` §6.9, `09` §6.15 rule 51 |
| With `self.` in the expansion, models with columns named `result`, `qualifier`, `index`, `stmt`, `value`, `row`, `draft`, `database`, `binder`, `patch` and `description` compile; without it: "cannot assign to value: 'qualifier' is a 'let' constant" | `01` §6.8 |
| With `Identifiable` never emitted, a model that states it in its inheritance clause, in an extension or in another file compiles and satisfies `T: Identifiable`; emitting it gives "redundant conformance of 'A' to protocol 'Identifiable'" | `01` §3.5, `02` §6.10 rule 1 |
| Nested models: bare names in the extension do not resolve, qualified ones do; a local type, a generic outer type and a `private` nested type fail with the quoted compiler messages | `01` §6.4, `01` §6.7 |
| `var id: User.ID`, a key through `typealias Serial = Int` and a key with a user type give `primaryKeyIsRowID == false`, and `Draft` then requires `id` | `02` §6.4 rule 6 |
| A memberwise-signature `init` in the body or an extension is an "invalid redeclaration"; `var a: Int { didSet { } }` is a column | `01` §6.1, `01` §6.6 |
| `let _: FileNote = try await db.update(note.id) { … }` does not compile when `note.id` is a `File.ID`; `update(FileNote.self, id:)` does | `04` §6.14 |
| A file that imports only `Loom` compiles generated code that spells `LoomCore.` names | `00` Conventions 8 |
| The `09` §3.1–§3.3 declarations, with `@DatabaseActor` where §3.2 and §3.3 put it, and every worked migration build in Swift 6 mode; without the isolation the build fails with "sending value of non-Sendable type '(inout TableBuilder) -> Void' risks causing data races" | `09` §3.2, `09` §3.3 |
| Two LoomCore instances on one WAL file with a 1.5 s busy timeout: with a transaction body that awaits only `@DatabaseActor` functions, 200 inserts of one instance and one insert of the other commit within 2 ms; when the first body leaves the actor the second fails with `SQLITE_BUSY` after the whole timeout (1.74 s against a 200 ms suspension) and the first resumes only then; `nonisolated(nonsending)` functions behave like isolated ones | `09` §6.13 rule 47, `10` §6.9 |
| The set-aside read with a binary comparison returns views only; with `COLLATE NOCASE` it returns the views and their `INSTEAD OF` triggers; `tbl_name` holds the spelling of the trigger's `ON` clause | `09` §6.12, `09` §6.18 rule 59 |
| `DROP COLUMN` of a foreign-key child column fails when the key is a table constraint and succeeds when it is an inline `REFERENCES`; `foreign_key_list` reports both alike | `09` §6.17 rule 58 |
| On SQLite 3.54.0, `ADD COLUMN … DEFAULT` on a populated `STRICT` table fails with `type mismatch on DEFAULT` for a literal of another storage class, and succeeds on an empty table and on a table that is not `STRICT`; on two million rows the statement takes about 140 ms on a `STRICT` table and under 1 ms otherwise. On 3.43.2 the same statement succeeds on the populated table, the rows that existed hold a value of the wrong class (`quick_check`: `non-INTEGER value in …`), and the next insert that takes the default fails with 3091 | `09` §6.15 rule 51 |
| Reading an unmanaged rollback-journal file before the journal-mode statement leaves it byte-identical; `PRAGMA journal_mode = WAL` changes header bytes 18, 19, 27 and 95 (the two versions, the change counter and the version-valid-for number) and creates neither `-wal` nor `-shm`; both appear at the next statement that reads the file (3.54.0 and 3.43.2) | `10` §6.1 step 2.2 |
| A file with mode 0444 reports `sqlite3_db_readonly` 1 right after opening; `BEGIN IMMEDIATE` succeeds on a read-only connection and the first writing statement fails; a writable file in a directory without write permission is not reported read-only and fails at the first write with extended code 1544 | `10` §6.1 step 1, `10` §8 |
| A read-only open of a WAL database without its `-wal` file fails with `SQLITE_CANTOPEN` at the first read, and of a file that is not a database with `SQLITE_NOTADB` | `10` §6.1 step 2.2 |
| A busy timeout reports extended code 5, never 773 (3.54.0 and 3.43.2). In a rollback-journal mode the classifying read, `BEGIN` and the journal-mode statement fail busy under another connection's exclusive lock, and a writer's `COMMIT` fails busy under a reader; in WAL reads never block | `11` §6.3, `09` §6.13 rule 47, `10` §6.4 |
| Before a statement's first keyword SQLite skips whitespace, `;`, comments and a byte-order mark; `COMMIT`, `END` and `ROLLBACK`, with or without `TRANSACTION`, end the transaction, and `EXPLAIN COMMIT`, `SAVEPOINT`, `RELEASE` and `ROLLBACK TO` do not. LoomCore's `exec("COMMIT")` inside `transaction {}` leaves the earlier statement committed | `09` §6.17 rule 57 |
| An FTS5 table created in `seed` and one created by a migration followed by `'rebuild'` leave identical `sqlite_schema` rows; `CREATE TRIGGER … INSTEAD OF … ON` a view that is set aside fails with `no such table` | `09` §6.19 rules 60–61 |
| SQLite folds only `A`–`Z` when it resolves names (`"É"` and `"é"` are two tables) and reports names as they were written | `09` §6.18 rule 59 |
| A seed that inserts an orphan row with `foreign_keys` off succeeds, and `pragma_foreign_key_check` then reports the row | `09` §6.9 rule 38 |
| LoomCore's `close()` under a suspended transaction: the body's next statement and the statements waiting at the gate throw `databaseClosed`, and the uncommitted work is gone when the file is reopened | `10` §6.8 |
| Six LoomCore decode messages quote the stored value (UUID and date text, integers and reals out of range, raw values without a case); Foundation's `DecodingError` and `EncodingError` are `LocalizedError`s with a `nil` `errorDescription`, and their `String(describing:)` quotes the JSON value | `12` §3.20, `11` §3 |
| With a declared `description`, `String(describing:)`, interpolation and `localizedDescription` of `.migrationFailed` wrapping a `DecodingError` hold no stored value | `11` §3 |
| Text that is not an integer, written into a rowid alias, fails with `SQLITE_MISMATCH` (20) on `STRICT` and ordinary tables; the same value in another `STRICT` column fails with 3091 | `11` §6.1 rule 6 |
| A deferred foreign key fails the statement itself in autocommit (787) and the `COMMIT` inside a transaction, which then stays open | `11` §6.2 |
| A rename with `legacy_alter_table` on rewrites the table's own indexes and the `ON` clause of its own triggers, and no trigger or view body | `12` §6.10 rule 46 |
| `PRAGMA legacy_alter_table = N` and `PRAGMA foreign_keys = N` expire prepared statements also when the value does not change; changing a double-quoted-string flag does, setting it to its current value does not; a statement compiled leniently fails at its next step | `12` §6.10 rules 46 and 48 |
| `SQLITE_READ` passes the innermost view or trigger as its fourth argument: `SELECT COUNT(*)` on a view over a view names both views only there. A trigger may share a table's name | `12` §6.3 rule 19 |
| SQLite spells a table as the schema does in column reads and in the update hook, and as the statement does in whole-table reads and accessors | `12` §6.3 rule 19, `07` §6.14 rule 54 |
| `sqlite3_changes64` still holds the last count after `CREATE TABLE`, `SELECT`, `PRAGMA` and `DROP TABLE` | `12` §6.7 rule 35 |
| A change to a child row of a self-referencing to-many reports the child's rowid only. With the relationship loads recorded in a nested scope, an observer of `Node` 1 has no row filter after its first fetch and emits when child 5 changes; `User` keeps its filter | `07` §6.9 rule 34, `08` §6.8 rule 32 |
| A wrapper task started with `Task {}` inside a `write {}` body fails in 32 and in 70 of 100 subscriptions; with `Task.detached` in none of 200 | `07` §6.11 rule 45 |
| `COMMIT` with a deferred foreign-key violation, and `COMMIT` that cannot get the final lock in `journal_mode=delete`, fire no commit hook and leave the transaction open; a second `COMMIT` fires it. A commit callback followed by a rollback callback costs one refetch and delivers nothing when deduplicating | `07` §6.3 rule 19, `12` §6.1 rule 6 |
| `PRAGMA data_version` returns `SQLITE_BUSY` under another connection's `BEGIN EXCLUSIVE` in `journal_mode=delete` and a value in WAL mode | `07` §6.8 rule 32 |
| Subscribing after `close()`, and `close()` right after `makeAsyncIterator()` (200 of 200 runs), end the sequence normally and leave no service registered | `07` §6.5 rule 26 |
| A `live(…)` call from outside a transaction returns an object another task created inside an open `write {}` only after that scope ended (100 of 100) and never with rolled-back values (50 of 50) | `08` §6.10 rule 34 |
| One type whose fetch fails does not stop the refresh of another; a busy fetch is retried three times 100 ms apart; a pass whose `BEGIN` fails ends after the fourth failure | `08` §6.3 rule 16 |
| Database, tracker and both consumers are released without `close()` once the last observer and live object are gone, with polling on | `07` §6.15 rule 55 |
| Savepoint frames out of step: a release at depth 2 with one frame keeps its rows, a begin at depth 3 pushes nothing, a rollback at depth 3 with two frames drops nothing | `07` §6.2 rule 8 |
| `UPDATE OR REPLACE` and a column declared `ON CONFLICT REPLACE` remove a row without reporting it; `DROP TABLE` of a child with a deferred key and an outstanding violation reports its rows | `07` §6.7, `12` §6.2 rule 16 |
| `await live.name` from another actor is rejected ("non-Sendable type 'KeyPath<User, String>' cannot be sent into main actor-isolated context …"); `await live.value.name` compiles | `08` §6.7 rule 26 |
| The declarations of `07` §3 and `08` §3 build in Swift 6 language mode against LoomCore, with stand-ins for the `12` additions | `07` §3, `08` §3 |
| The preupdate hook is compiled into both measured libraries (3.54.0 and 3.43.2) and exported, a self-declared prototype links and the callback fires; neither the macOS nor the iOS simulator SDK header declares it | `07` §10 |
| One probe program on both libraries, 1,742 observations compared. Identical on 3.54.0 and 3.43.2: the `RENAME` matrix, both forms of `DROP COLUMN`, the first two `ADD COLUMN` restrictions, default texts stored verbatim, the outcomes with double-quoted strings off, `RETURNING`, both upsert branches, `RAISE`, the extended result codes this set names, the statement forms of the transaction guard, the hooks, the authorizer, the FTS5 shadow-table names, and the journal-mode, busy, `data_version` and read-only cases | `09`, `10`, `11`, `12` |
| With `typealias Owner = <Model>` in `Draft` and `Patch`, a model named `Owner` fails with "type alias 'Owner' references itself" and a column typed `Owner.ID` in another model with "cannot convert value of type 'Owner.ID' … to expected argument type 'Pet.Draft.Owner.ID'". With `OwningRecord`, the models `Owner` and `Pet` (`ownerID: Owner.ID`, `owner: Owner?`) compile, and insert, patch, upsert and the to-one load run | `01` §6.8 rule 7 |
| `Self` copied into a nested generated type: `var parentID: Self.ID?` fails with "'ID' is not a member type of struct 'Node.Columns'" and `var count: Int = Self.start` with "type 'Counter.Draft' has no member 'start'". With the model's name written there, `Self.ID`, `Self.ID?`, `[Self]`, a composite-key column `Self.Kind` and `Self.start` compile and run | `01` §6.8 rule 6, `02` §6.9 rule 1 |
| The printed expansions of `UserFile` and `Membership`, with `OwningRecord` and `upsertUpdatesOnConflict`, compile against stand-in protocols and run end to end | `01` §4.1, `02` §4.4 |
| `UUIDText` and `EpochMilliseconds` as declared compile against LoomCore 1.0.1. Upper-case text is bound and either case is read; malformed, hyphen-less, braced and over-long text throw `typeMappingFailed` with a message that holds none of it; `<` on a `UUIDText` column does not compile. 1.2344 s becomes 1234, 1.2346 s becomes 1235, −0.0006 s becomes −1; out-of-range dates are clamped; no integer of two million random values changed on a round trip | `01` §3.4 |
| `ID(UUID())` compiles for `typealias RawID = Foundation.UUID` and fails in a module that declares its own `UUID` type, where `ID(Foundation.UUID())` compiles; `UUID(UUID())` fails with "no exact matches in call to initializer" | `02` §6.3 rule 5 |
| Two and three `where` calls render `WHERE ((a) AND (b))` and `WHERE (((a) AND (b)) AND (c))`, the text of `&&` in one closure; `.where { a \|\| b }.where { c }` renders `((a OR b) AND c)`; two `having` calls fold the same way and two `group(by:)` calls append | `03` §6.2 rule 8, `03` §5 rows 25 and 26 |
| `fetchOne` renders `LIMIT 1` with nothing bound for it, also over `limit(5)`, and `LIMIT 1 OFFSET ?` with an offset; `statement()` of the same query still renders `LIMIT ? OFFSET ?`; executed, it returns the third row for `offset(2)` and `nil` past the end | `03` §6.2 rules 9 and 11 |
| An `UPDATE … RETURNING` whose returned row is not decoded has been executed. Through the C API: after the first step the update hook has fired and a second connection reads the old value; after the reset the commit hook has fired and it reads the new one; a two-row update reset after its first row changed both; inside a transaction `ROLLBACK` restores the old value. On LoomCore 1.0.1: an update whose returned row holds an unknown `enum` raw value throws `typeMappingFailed` and a second connection reads the new value; the old value stays when the error leaves `transaction {}` | `04` §6.1 rules 3 and 8, `11` §6.3 |
| `Stamp`, whose other columns are `insert: false` and updatable: the `DO NOTHING` upsert of an existing key returns no row and its `UPDATE` returns the row. A `DO UPDATE` upsert under a `BEFORE INSERT` trigger with `RAISE(IGNORE)` returns no row and changes nothing | `04` §5.7, `04` §6.7 rule 4 |
| An unnamed `CHECK` that starts with a quoted identifier reports that identifier alone: `CHECK ("size" >= 0)` fails with `CHECK constraint failed: size`, and so does a second check on the column. `CHECK (length("label") > 0)` reports the expression, a named check its name, `CHECK (("size" >= 0))` reports `("size" >= 0)`; `INSERT` and `UPDATE` give the same text | `11` §6.1 rule 7 |
| The parse of the `UNIQUE` and `NOT NULL` messages gives the stated results for `u7.last, first, u7.x.y`, `index 'u5.mixed, idx'`, a dotted table name and a dotted column name; every text was produced by a real constraint | `11` §6.1 rules 4 and 5 |
| The coding path of a dictionary-typed JSON column holds the dictionary key, and `String(describing:)` of the error prints it. The count rendering gives 1 component for an `enum` inside a struct and for a dictionary key, 3 for a dictionary inside a struct, 0 for text that is not JSON. `DecodingError` and `EncodingError` are non-frozen: a `switch` over them needs `@unknown default` | `11` §3, `08` §6.3 rule 16 |
| The thirty `schemaMismatch` lines compile and print as tabulated | `11` §3 |
| SQLite repeats bound text in two messages: `MATCH ?` on an FTS5 table (`no such column: <text>`) and `json_extract(doc, ?)` (`bad JSON path: '<text>'`). Interpolating `Database.JournalMode` prints the case name; its raw value is the upper-case mode | `11` §6.9, `10` §6.1 step 2.2 |
| A slow consumer and the second comparison: the consumer read A, commits produced B and then A, and nothing was delivered; C was delivered; after D and then C nothing was delivered until E. The sequence is A, C, E, and A, A, C, C, E with `includingDuplicates()`, in three runs | `07` §6.4 rule 21 |
| Polling against a second connection, 15 ms interval, 150 rounds, three runs: with the first reading counted as a change every commit was delivered, in WAL and in `journal_mode=delete`. With the first reading only seeding the comparison, 11, 0 and 6 of 150 (WAL) and 2, 2 and 5 of 150 (delete) were never delivered. A commit by a second process was delivered 40 of 40 times in each mode | `07` §6.8 rule 32 |
| The authorizer reports the complete read set again inside `sqlite3_step` whenever SQLite re-prepares the statement (3.54.0 and 3.43.2) | `07` §6.9 rule 38 |
| The part of `Live` that Phase 1 delivers builds alone in Swift 6 mode against LoomCore 1.0.1; an equal snapshot notifies nobody, `apply(nil)` sets `isDeleted` and keeps the value, and a following `apply(row)` revives the object | `08` §3.2 |
| A refresh pass that tests for remaining work and clears `refreshTask` in one actor step strands no registration in 400 rounds; with one suspension between the two, 275 and 277 of 400 | `08` §6.3 rule 14 |
| With the registry resolved again at each hop, `live(T.self, id:)`, `live(row)` and `live(rows)` overtaken by `close()` throw `.databaseClosed` and leave no service registered; `close()` racing a refresh pass applied no change after it in 300 runs | `08` §6.1 rule 5 |
| The repository forwards of `06` §3 and §4 build, and so does a `@Repository` macro written for the test | `06` §3, `06` §4 |
| The four `MigrationTesting` functions build as `@DatabaseActor` statics in a library target that imports `Testing`, and `Issue.record(sourceLocation:)` reports at the caller's line | `09` §3.4 |
| `renderDDL()` with a line feed, `;` and a line feed after each statement runs through LoomCore's `execScript` and creates every object, a view that ends in a `--` comment included; with `;` on the statement's last line the next statement fails with `near "CREATE": syntax error`. SQLite stores an index, and a table that ends in `STRICT` or `WITHOUT ROWID`, created that way with the trailing line feed; a table without a table option and a view have none | `09` §6.1 rule 8 |
| A rebuild of a `WITHOUT ROWID` table that is not `STRICT` succeeds, and `pragma_table_list` reports `wr=1, strict=0` | `09` §6.5 rule 30 |
| `pragma_foreign_key_check` reports `NULL` as the rowid of a `WITHOUT ROWID` child and does not list tables in creation order | `09` §6.3 rule 17, `11` §6.7 |
| `PRAGMA synchronous = NORMAL` under another connection's exclusive lock on a rollback-journal file waits and fails busy | `10` §6.1 step 2.2, `09` §6.13 rule 47 |
| With the `nil` operators of `12` §3.12 added to LoomCore 1.0.1 and no `Optional` overload, `let hasAge = r.age != nil` in a module that imports LoomCore is "ambiguous use of operator '!='"; in a `Bool` context (`if`, `guard`, `-> Bool`) it compiles, which is why LoomCore's own tests do not notice. With the four overloads over `Wrapped?`, a 43-case matrix of plain-optional comparisons and Swift Testing's `#expect(r.age != nil)` are `Bool`, and `x != nil` for an `Int??` (`cache[key]` for a `[String: Int?]`) is still ambiguous. With the four over `Wrapped??` added, that is `Bool` too, `ColumnExpression` comparisons keep their `UnaryOperation` and `BinaryOperation` types, LoomCore's 625 tests pass, and `!= nil` on an `Int???` outside a `Bool` context stays ambiguous | `12` §3.12, `12` §6.9 rule 45 |
| The eight `Optional` overloads do not change type-check times: sixteen predicates of five to eight comparisons took between 0.8 % less and 4.0 % more than with none, and 92 fixtures with the first four differed by −2 % to +5 % at a spread of 4 % between runs | `03` §6.5 rule 29, `12` Q12 |
| The typed `in` overloads: every call shape of the table in `12` §3.13 resolves to the overload named there, without a deprecation warning | `12` §3.13 |
| A recorder prototype in LoomCore: the exact list for a scenario that mixes `exec`, `query`, a script and nested transactions; `prepares` without the transaction statements, so that two cached rounds give 2 prepares and 0 hits, then 2 and 2; a failed step is recorded and a failed prepare is not; the default scope sees child tasks and an unstructured `Task {}` created inside it and no detached task | `12` §3.15, `12` §6.7 rule 38 |
| A task that is already cancelled when it calls `transaction {}`: with `BEGIN` wrapped it throws before its body runs, without the wrap the body runs and its first statement throws | `12` §6.8 rule 40, `12` §6.9 rule 43 |
| With the hand-written module map and the include path, `.bin/doc-check` passes (22 tutorial steps, 297 snippets, 89 `llms.txt` paths), and the build with `-warnings-as-errors` and the DocC build succeed; without the module map 318 snippets fail with `missing required module 'LoomCoreShims'` | `12` §3.18 |
| `open` on a directory, and a read-only `open` of a directory or of a missing file, fail with code 14 and extended code 14 when the code is read before `sqlite3_close` | `12` §6.4 rule 24 |
| A cached statement with a bound `LIMIT` on 3.54.0: three recorded executions take one LoomCore prepare, and one more follows an execution outside a recording scope | `12` §6.3 rules 21–22 |
| Prototypes of PRs 1 to 4, 6 to 10, 12 and the `BEGIN` wrap of PR 11 on a copy of LoomCore: the existing 625 tests and the probes written for the review pass; the hook and teardown probes are clean under Address Sanitizer; a failing `ROLLBACK` is produced with an authorizer that denies it | `12` §11, `12` §12 |

**Where 3.54.0 and 3.43.2 differ.** The probe found these differences. The rule named with each says what Loom does about it.

- `ADD COLUMN` on a `STRICT` table that has rows, with a default of another storage class: 3.54.0 refuses it (`type mismatch on DEFAULT`); 3.43.2 accepts it and leaves values of the wrong class in the rows that existed. `addColumn` refuses it on both (`09` §6.15 rule 51).
- The pass over the whole table after `ADD COLUMN` on a `STRICT` table exists on 3.54.0 only. A table that already holds a row violating a `CHECK` therefore fails there and passes on 3.43.2 (`09` §6.15 rule 51).
- A bound `LIMIT` is compiled again on every execution on 3.54.0 and never on 3.43.2 (`03` §6.2 rule 9, `12` §6.3 rule 22).
- A `TEXT` column added with `DEFAULT TRUE` or `DEFAULT FALSE` to a table with rows: the rows that existed read as text on 3.54.0 and as an integer on 3.43.2 (`09` §6.15 rule 51).
- A `REAL NOT NULL` column added with a non-integral default to a table with rows: on 3.43.2 `quick_check` and `integrity_check` report `NULL value in …` for the rows that existed until a statement rewrites them. The values read correctly on both (`09` §6.15 rule 51).
- The `no such column` message: 3.54.0 appends the quoted name and a hint about string literals, 3.43.2 the bare name. Rules and tests rely on the first three words (`12` §6.10 rule 48, `09` §6.11 rule 41).
- Removing the authorizer expires prepared statements on 3.54.0 and not on 3.43.2 (`12` §6.2 rule 17).
- The order in which `pragma_foreign_key_check` lists rows of different tables (`09` §6.3 rule 17).

### 5.2 To verify in the first spikes

- The system SQLite of iOS 17.0 and macOS 14.0. It is older than the 3.43.2 that was measured (released 2023-10-10, after both systems shipped); its version was not determined and nothing was run on it. `MigratorTests`, `RebuildTableTests` and `MigrationDSLTests` run on an iOS 17.0 simulator runtime in Phase 2, together with a probe of the differences listed at the end of §5.1 (§2 Phase 2 item 5, `09` Q10).
- What was measured on 3.54.0 only: the `CHECK` message forms (`11` §6.1 rule 7), the `NULL` rowid of `pragma_foreign_key_check` for a `WITHOUT ROWID` row, `PRAGMA synchronous` under an exclusive lock, the trailing line feed in stored table text, and how long `ADD COLUMN` takes on a `STRICT` table. Which release between 3.43.2 and 3.54.0 introduced `type mismatch on DEFAULT` was not determined; the test takes either branch (`09` §11).
- The plain-optional matrix of `12` §3.12 on LoomCore's CI toolchain (Xcode 26.4.1). Overload ranking is the compiler's and was measured on Swift 6.4.2 only; the matrix is a test of PR 9 (`12` §11 `NullComparisonTests`).
- LoomCore PR 5 was not built: the five assertions it changes were found by reading the suite. The busy handler of PR 11 was not built; its `BEGIN` wrap was. The other PRs exist as prototypes on a copy of LoomCore, not as reviewed changes.
- The region tests of `12` §11 on 3.43.2: SQLite's behaviour was measured there, the LoomCore prototype ran on 3.54.0 only. The wording of the FTS5 and JSON-path messages on 3.43.2 (`12` §6.10 rule 50).
- The macros: none exists yet, so the replacement of `Self` (`01` §6.8 rule 6), the walk that finds `OwningRecord` in a written type and the four diagnostics the final review added are specified and not run. Only the code they are to produce was compiled.
- The statement lists and counts that test plans assert through `recordingExecutedSQL` (`12` §3.15). LoomCore 1.0.1 has no such function, so they are derived from the rules, not recorded.
- That observers are notified after a write whose returned row could not be decoded (`04` §6.1 rule 8): SQLite's hooks were run, LoomCore's 1.1.0 callbacks do not exist yet.
- Macro expansion cost on a 40-column table (`01` Q5).
- Type-checker budget of the query types with their real bodies; the signatures were measured with stub bodies (`03` §6.5). `Query4` and `Query5` were not built during review; `Query` to `Query3` were.
- The retry limits of a failed live refresh (`08` Q9) and the per-row cost of the update hook (`07` §6.2 rule 7); neither was measured.
- A commit that fails after SQLite's commit hook (`12` §6.1 rule 6) cannot be produced on the system library without a fault-injecting VFS; only the consumer side is tested.
- SwiftUI wrapper behaviour on iOS, tvOS, watchOS and visionOS (checked on macOS only).
- The LoomBench figures behind `00` Goal 3, re-measured on generated CRUD and DSL queries.

### 5.3 Consistency

- Every user example from the original request appears with its expansion or SQL: `UserFile` (`01` §4.1), `CustomerEvent` (`01` §4.2), `UserFileRepository` (`06` §4), `db.from(…).select(\.a, \.b).where { … }` (`03` §5 row 2, with `.fetch()`).
- Deviations from the request are listed in `00` under "Deviations from the original request".
- Names harmonised across specs: `Record`/`TableRecord`/`ViewRecord`/`Identified`/`IdentifiedTableRecord`, `DraftProtocol`/`PatchProtocol`/`Field`, `EntityID`/`EntityIdentifier`, `Query`…`Query5`/`QueryProtocol`/`JoinedRecord`/`Subquery`/`NullableColumns`/`Updates`, `ValueObservation`/`ChangeTracker`/`ObservationService`/`ChangeBuffer`, `Live`/`LiveRegistry`, `TableSchema`/`Schema`/`Migrator`/`MigrationContext`, `DatabaseConfiguration`, `LoomORMError`, `Database.RowChange`/`DatabaseRegion`.
- `12-loomcore-changes.md` is the only place that specifies LoomCore changes; other specs restate and cite it.
- Every spec has a test plan naming Swift Testing suites; executed SQL is asserted through `recordingExecutedSQL` and compared through `normalizedSQL(_:)`.
