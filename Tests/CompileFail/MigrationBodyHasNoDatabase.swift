// expect-error: value of type 'MigrationContext' has no member 'database'
//
// `09-schema-and-migrations.md` Requirement 7 and §3.3: `MigrationContext` gives a migration body no access to the
// `Database`. A body therefore cannot use `@Table` types, which describe the current schema and not the schema at
// that point in history; everything it does goes through the name-based DSL.

import Loom

let migration = Migration("001-reads-through-the-database") { m in
  _ = m.database
}
