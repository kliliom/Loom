// swift-format-ignore-file
//
// The `CREATE TABLE` and `CREATE INDEX` statements of every model of `ExpectedStatics.swift`, in the order
// of that list, as the hand-written expansions of `Fixtures` render them (`ExpectedStaticsTests.renderedDDL()`).
// The output of the real macros must render the same text.

let expectedDDL = #"""
  CREATE TABLE "user" (
    "id" INTEGER PRIMARY KEY,
    "name" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "file" (
    "id" BLOB NOT NULL,
    "path" TEXT NOT NULL,
    PRIMARY KEY ("id")
  ) STRICT
  CREATE TABLE "attributes" (
    "id" INTEGER PRIMARY KEY,
    "user_file_id" BLOB NOT NULL,
    "key" TEXT NOT NULL,
    "value" TEXT NOT NULL,
    FOREIGN KEY ("user_file_id") REFERENCES "user_file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  CREATE INDEX "idx_attributes_user_file_id" ON "attributes" ("user_file_id")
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
  CREATE INDEX "idx_user_file_user_id" ON "user_file" ("user_id")
  CREATE INDEX "idx_user_file_file_id" ON "user_file" ("file_id")
  CREATE TABLE "audit_log" (
    "id" INTEGER PRIMARY KEY,
    "created_at" TEXT DEFAULT (CURRENT_TIMESTAMP),
    "payload" TEXT NOT NULL,
    "actor" TEXT NOT NULL,
    "revision" INTEGER NOT NULL DEFAULT 0
  ) STRICT
  CREATE TABLE "group" (
    "id" INTEGER PRIMARY KEY,
    "name" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "membership" (
    "user_id" INTEGER NOT NULL,
    "group_id" INTEGER NOT NULL,
    "role" TEXT NOT NULL,
    PRIMARY KEY ("user_id", "group_id"),
    FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    FOREIGN KEY ("group_id") REFERENCES "group" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  CREATE INDEX "idx_membership_group_id" ON "membership" ("group_id")
  CREATE TABLE "setting" (
    "id" TEXT NOT NULL,
    "value" TEXT NOT NULL,
    PRIMARY KEY ("id")
  ) STRICT
  CREATE TABLE "counter" (
    "id" INTEGER PRIMARY KEY,
    "hits" INTEGER NOT NULL
  ) STRICT
  CREATE TABLE "log_line" (
    "message" TEXT NOT NULL,
    "at" REAL NOT NULL
  ) STRICT
  CREATE TABLE "user_profile" (
    "id" INTEGER PRIMARY KEY,
    "bio" TEXT NOT NULL,
    FOREIGN KEY ("id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  CREATE TABLE "favorite" (
    "user_id" INTEGER NOT NULL,
    "file_id" BLOB NOT NULL,
    PRIMARY KEY ("user_id", "file_id"),
    FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    FOREIGN KEY ("file_id") REFERENCES "file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  CREATE INDEX "idx_favorite_file_id" ON "favorite" ("file_id")
  CREATE TABLE "stamp" (
    "id" INTEGER PRIMARY KEY,
    "tag" TEXT NOT NULL DEFAULT 'x'
  ) STRICT
  CREATE TABLE "coupon" (
    "code" TEXT NOT NULL,
    "discount" INTEGER NOT NULL,
    PRIMARY KEY ("code")
  ) STRICT
  CREATE TABLE "ticket" (
    "id" TEXT NOT NULL,
    "title" TEXT NOT NULL,
    PRIMARY KEY ("id")
  ) STRICT
  CREATE TABLE "serial" (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "label" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "ledger" (
    "id" INTEGER PRIMARY KEY,
    "note" TEXT NOT NULL
  ) WITHOUT ROWID, STRICT
  CREATE TABLE "slot" (
    "index" INTEGER NOT NULL,
    "stmt" TEXT NOT NULL,
    "result" INTEGER NOT NULL,
    "value" TEXT NOT NULL,
    PRIMARY KEY ("index", "stmt", "result")
  ) STRICT
  CREATE TABLE "node" (
    "id" INTEGER PRIMARY KEY,
    "parent_id" INTEGER,
    "name" TEXT NOT NULL,
    FOREIGN KEY ("parent_id") REFERENCES "node" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  CREATE INDEX "idx_node_parent_id" ON "node" ("parent_id")
  CREATE TABLE "twig" (
    "id" INTEGER PRIMARY KEY,
    "parent_id" INTEGER,
    "root_id" INTEGER,
    FOREIGN KEY ("parent_id") REFERENCES "twig" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    FOREIGN KEY ("root_id") REFERENCES "twig" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  CREATE INDEX "idx_twig_parent_id" ON "twig" ("parent_id")
  CREATE INDEX "idx_twig_root_id" ON "twig" ("root_id")
  CREATE TABLE "writer" (
    "id" INTEGER PRIMARY KEY,
    "name" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "document" (
    "id" INTEGER PRIMARY KEY,
    "author_id" INTEGER NOT NULL,
    "editor_id" INTEGER,
    "owner_id" INTEGER NOT NULL,
    "title" TEXT NOT NULL,
    FOREIGN KEY ("author_id") REFERENCES "writer" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    FOREIGN KEY ("editor_id") REFERENCES "writer" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  CREATE INDEX "idx_document_author_id" ON "document" ("author_id")
  CREATE INDEX "idx_document_editor_id" ON "document" ("editor_id")
  CREATE INDEX "idx_document_owner_id" ON "document" ("owner_id")
  CREATE TABLE "reader" (
    "id" INTEGER PRIMARY KEY
  ) STRICT
  CREATE TABLE "attachment" (
    "id" INTEGER PRIMARY KEY,
    "owner_id" INTEGER,
    FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  CREATE INDEX "idx_attachment_owner_id" ON "attachment" ("owner_id")
  CREATE TABLE "revision" (
    "id" INTEGER PRIMARY KEY,
    "file_id" BLOB NOT NULL,
    "previous_file_id" BLOB,
    FOREIGN KEY ("file_id") REFERENCES "file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    FOREIGN KEY ("previous_file_id") REFERENCES "file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  CREATE INDEX "idx_revision_file_id" ON "revision" ("file_id")
  CREATE INDEX "idx_revision_previous_file_id" ON "revision" ("previous_file_id")
  CREATE TABLE "soft_link" (
    "id" INTEGER PRIMARY KEY,
    "file_id" BLOB NOT NULL,
    "user_id" INTEGER NOT NULL,
    "collector_id" INTEGER
  ) STRICT
  CREATE TABLE "collector" (
    "id" INTEGER PRIMARY KEY
  ) STRICT
  CREATE TABLE "channel" (
    "id" INTEGER PRIMARY KEY,
    "name" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "channel_line" (
    "channel_id" INTEGER NOT NULL,
    "text" TEXT NOT NULL,
    FOREIGN KEY ("channel_id") REFERENCES "channel" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  CREATE INDEX "idx_channel_line_channel_id" ON "channel_line" ("channel_id")
  CREATE TABLE "owner" (
    "id" INTEGER PRIMARY KEY,
    "name" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "pet" (
    "id" INTEGER PRIMARY KEY,
    "owner_id" INTEGER NOT NULL,
    "mood" TEXT NOT NULL,
    FOREIGN KEY ("owner_id") REFERENCES "owner" ("id") ON DELETE CASCADE ON UPDATE CASCADE
  ) STRICT
  CREATE INDEX "idx_pet_owner_id" ON "pet" ("owner_id")
  CREATE TABLE "squad" (
    "user_id" INTEGER NOT NULL,
    "group_id" INTEGER NOT NULL,
    PRIMARY KEY ("user_id", "group_id"),
    FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    FOREIGN KEY ("group_id") REFERENCES "group" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
  ) STRICT
  CREATE INDEX "idx_squad_group_id" ON "squad" ("group_id")
  -- keyless_child: unsupported: Foreign key "keyless_child"."keyless_id" references "keyless", which has no primary key
  CREATE INDEX "idx_keyless_child_keyless_id" ON "keyless_child" ("keyless_id")
  CREATE TABLE "tag" (
    "id" INTEGER PRIMARY KEY,
    "owner_id" INTEGER NOT NULL,
    "label" TEXT NOT NULL,
    "created_at" REAL NOT NULL,
    FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    CHECK (length("label") > 0)
  ) STRICT
  CREATE UNIQUE INDEX "uq_tag_owner_id_label" ON "tag" ("owner_id", "label")
  CREATE INDEX "idx_tag_created_at" ON "tag" ("created_at")
  CREATE TABLE "coverage_item" (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "code" TEXT NOT NULL UNIQUE,
    "headline" TEXT NOT NULL,
    "note" TEXT,
    "quantity" INTEGER NOT NULL DEFAULT 0,
    "ratio" REAL NOT NULL DEFAULT 1.0,
    "created_at" TEXT DEFAULT (CURRENT_TIMESTAMP),
    "owner_id" INTEGER,
    "file_id" BLOB NOT NULL,
    "legacy_id" INTEGER,
    "rank" INTEGER NOT NULL,
    "score" REAL NOT NULL,
    FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE SET NULL ON UPDATE NO ACTION,
    FOREIGN KEY ("file_id") REFERENCES "file" ("id") ON DELETE CASCADE ON UPDATE CASCADE,
    FOREIGN KEY ("legacy_id") REFERENCES "legacy_user" ("pk") ON DELETE RESTRICT ON UPDATE CASCADE,
    CHECK ("quantity" >= 0),
    CHECK (length("code") > 0)
  ) STRICT
  CREATE INDEX "idx_coverage_item_rank" ON "coverage_item" ("rank")
  CREATE INDEX "idx_coverage_item_score_rank" ON "coverage_item" ("score", "rank")
  CREATE UNIQUE INDEX "uq_coverage_headline" ON "coverage_item" ("headline", "note")
  CREATE INDEX "idx_coverage_item_file_id" ON "coverage_item" ("file_id")
  CREATE INDEX "idx_coverage_item_legacy_id" ON "coverage_item" ("legacy_id")
  CREATE TABLE "loose" (
    "id" INTEGER PRIMARY KEY,
    "raw" NOT NULL,
    "label" TEXT
  ) WITHOUT ROWID
  CREATE TABLE "defaults_row" (
    "id" INTEGER PRIMARY KEY,
    "zero" INTEGER NOT NULL DEFAULT 0,
    "minus_five" INTEGER DEFAULT -5,
    "yes" INTEGER NOT NULL DEFAULT TRUE,
    "no" INTEGER NOT NULL DEFAULT FALSE,
    "one" REAL NOT NULL DEFAULT 1.0,
    "minus_half" REAL NOT NULL DEFAULT -0.5,
    "small" REAL NOT NULL DEFAULT 1e-05,
    "large" REAL NOT NULL DEFAULT 1e+30,
    "quoted" TEXT NOT NULL DEFAULT 'it''s',
    "empty" TEXT NOT NULL DEFAULT '',
    "status" TEXT NOT NULL DEFAULT 'draft',
    "bytes" BLOB NOT NULL DEFAULT X'dead',
    "uuid" BLOB NOT NULL DEFAULT X'00112233445566778899aabbccddeeff',
    "epoch" REAL NOT NULL DEFAULT 0.0,
    "epoch_text" TEXT DEFAULT '1970-01-01 00:00:00.000',
    "tags" TEXT NOT NULL DEFAULT '[]',
    "counts" TEXT NOT NULL DEFAULT '{"a":1}',
    "uuid_text" TEXT NOT NULL DEFAULT '00112233-4455-6677-8899-AABBCCDDEEFF',
    "epoch_millis" INTEGER NOT NULL DEFAULT 0,
    "fixed" TEXT NOT NULL DEFAULT 'x'
  ) STRICT
  CREATE TABLE "represented" (
    "id" INTEGER PRIMARY KEY,
    "token" TEXT NOT NULL,
    "optional_token" TEXT,
    "seen_at" INTEGER NOT NULL,
    "left_at" INTEGER,
    "created_at" TEXT NOT NULL,
    "payload" TEXT NOT NULL,
    "number" TEXT NOT NULL,
    "ratio" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "every_type" (
    "id" INTEGER PRIMARY KEY,
    "int" INTEGER NOT NULL,
    "int32" INTEGER NOT NULL,
    "int64" INTEGER NOT NULL,
    "bool" INTEGER NOT NULL,
    "float" REAL NOT NULL,
    "double" REAL NOT NULL,
    "string" TEXT NOT NULL,
    "data" BLOB NOT NULL,
    "uuid" BLOB NOT NULL,
    "date" REAL NOT NULL,
    "text_date" TEXT NOT NULL,
    "optional_int" INTEGER,
    "optional_string" TEXT,
    "optional_data" BLOB,
    "status" TEXT NOT NULL,
    "optional_status" TEXT,
    "tags" TEXT NOT NULL,
    "counts" TEXT NOT NULL,
    "mood" TEXT NOT NULL,
    "file_id" BLOB
  ) STRICT
  CREATE TABLE "initial_values" (
    "id" INTEGER PRIMARY KEY,
    "count" INTEGER NOT NULL,
    "tags" TEXT NOT NULL,
    "note" TEXT,
    "kind" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "tally" (
    "id" INTEGER PRIMARY KEY,
    "count" INTEGER NOT NULL
  ) STRICT
  CREATE TABLE "hygiene" (
    "id" INTEGER PRIMARY KEY,
    "result" INTEGER NOT NULL,
    "qualifier" TEXT NOT NULL,
    "index" INTEGER NOT NULL,
    "stmt" TEXT NOT NULL,
    "value" TEXT,
    "row" INTEGER NOT NULL,
    "draft" INTEGER NOT NULL,
    "table_name" TEXT NOT NULL,
    "schema" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "marker" (
    "id" INTEGER PRIMARY KEY,
    "v" INTEGER NOT NULL DEFAULT 0
  ) STRICT
  CREATE TABLE "hashed" (
    "id" INTEGER PRIMARY KEY,
    "name" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "case_blind" (
    "id" INTEGER PRIMARY KEY,
    "name" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "case_blind_elsewhere" (
    "id" INTEGER PRIMARY KEY,
    "name" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "case_blind_unstated" (
    "id" INTEGER PRIMARY KEY,
    "name" TEXT NOT NULL
  ) STRICT
  CREATE TABLE "identifiable_plain" (
    "id" INTEGER PRIMARY KEY
  ) STRICT
  CREATE TABLE "identifiable_inherited" (
    "id" INTEGER PRIMARY KEY
  ) STRICT
  CREATE TABLE "identifiable_same_file" (
    "id" INTEGER PRIMARY KEY
  ) STRICT
  CREATE TABLE "identifiable_other_file" (
    "id" INTEGER PRIMARY KEY
  ) STRICT
  """#
