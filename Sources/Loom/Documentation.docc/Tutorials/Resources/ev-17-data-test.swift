import Foundation
import Loom
import LoomTesting
import Testing

@testable import Catalogue

/// The output of `renderDDL()` when release 1 shipped.
let release1Schema = """
  CREATE TABLE "user" (
    "id" INTEGER PRIMARY KEY,
    "name" TEXT NOT NULL
  ) STRICT
  ;
  CREATE TABLE "file" (
    "id" BLOB NOT NULL,
    "path" TEXT NOT NULL,
    PRIMARY KEY ("id")
  ) STRICT
  ;
  CREATE TABLE "user_file" (
    "id" BLOB NOT NULL,
    "user_id" INTEGER NOT NULL,
    "file_id" BLOB NOT NULL,
    "size" INTEGER NOT NULL,
    "count" INTEGER NOT NULL,
    PRIMARY KEY ("id"),
    FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    FOREIGN KEY ("file_id") REFERENCES "file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  ;
  CREATE INDEX "idx_user_file_user_id" ON "user_file" ("user_id")
  ;
  CREATE INDEX "idx_user_file_file_id" ON "user_file" ("file_id")
  ;
  CREATE TABLE "attributes" (
    "id" INTEGER PRIMARY KEY,
    "user_file_id" BLOB NOT NULL,
    "key" TEXT NOT NULL,
    "value" TEXT NOT NULL,
    FOREIGN KEY ("user_file_id") REFERENCES "user_file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  ;
  CREATE INDEX "idx_attributes_user_file_id" ON "attributes" ("user_file_id")
  ;

  """

@Test func migratedSchemaMatchesAFreshInstall() async throws {
  try await MigrationTesting.assertMigratedSchemaMatchesFresh(
    CatalogueDatabase.migrator,
    initialSchema: release1Schema
  )
}

@Test func rebuildFillsInMissingMediaTypes() async throws {
  let migrator = CatalogueDatabase.migrator
  let db = try await MigrationTesting.database(migrator: migrator, initialSchema: release1Schema, applying: 1)
  try await db.exec(
    """
    INSERT INTO "file" ("id", "path", "media_type")
    VALUES (x'01', '/a.pdf', 'application/pdf'), (x'02', '/b', NULL)
    """
  )

  try await MigrationTesting.applyNext(of: migrator, to: db)

  let mediaTypes = try await db.fetch(#"SELECT "media_type" FROM "file" ORDER BY "path""#, as: String.self)
  #expect(mediaTypes == ["application/pdf", "application/octet-stream"])
  await db.close()
}
