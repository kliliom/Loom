import LoomTesting
import Testing

/// `normalizedSQL(_:)` (`00-overview.md` Conventions 1, `09-schema-and-migrations.md` §3.4).
@Suite struct NormalizedSQLTests {
  @Test func collapsesWhitespaceRuns() {
    #expect(normalizedSQL("SELECT  a,\n\t b   FROM\r\n t") == "SELECT a, b FROM t")
  }

  @Test func trims() {
    #expect(normalizedSQL("  \n SELECT 1 \t\n") == "SELECT 1")
    #expect(normalizedSQL("") == "")
    #expect(normalizedSQL(" \n ") == "")
  }

  @Test func noSpaceInsideParenthesesOrBeforeCommas() {
    #expect(normalizedSQL(#"( "user_file"."size" > ? )"#) == #"("user_file"."size" > ?)"#)
    #expect(normalizedSQL("IN ( ? , ? )") == "IN (?, ?)")
    #expect(normalizedSQL("( ( a = ? ) AND ( b = ? ) )") == "((a = ?) AND (b = ?))")
    #expect(normalizedSQL("f(  )") == "f()")
  }

  @Test func keepsSpacesThatSeparateTokens() {
    #expect(normalizedSQL("WHERE (a) AND (b)") == "WHERE (a) AND (b)")
    #expect(normalizedSQL("VALUES (?, ?), (?, ?)") == "VALUES (?, ?), (?, ?)")
  }

  @Test func leavesStringLiteralsAlone() {
    #expect(normalizedSQL("SELECT 'a  ( b ) , c'  ,  x") == "SELECT 'a  ( b ) , c', x")
    #expect(normalizedSQL("SELECT 'it''s  ( '  FROM t") == "SELECT 'it''s  ( ' FROM t")
  }

  @Test func leavesQuotedIdentifiersAlone() {
    #expect(normalizedSQL(#"SELECT "a  ,  b"  FROM  "t ( x )""#) == #"SELECT "a  ,  b" FROM "t ( x )""#)
    #expect(normalizedSQL("SELECT `a  b` ,  [c  ( d ]  FROM t") == "SELECT `a  b`, [c  ( d ] FROM t")
    #expect(normalizedSQL(#"SELECT "a ""  b"  ,  c"#) == #"SELECT "a ""  b", c"#)
  }

  @Test func multiLineDDLBecomesOneLine() {
    let ddl = """
      CREATE TABLE "user" (
        "id" INTEGER PRIMARY KEY,
        "name" TEXT NOT NULL
      ) STRICT
      """
    #expect(normalizedSQL(ddl) == #"CREATE TABLE "user" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT"#)
  }

  @Test func isIdempotent() {
    let once = normalizedSQL("SELECT ( a , b )  FROM  t  WHERE x IN ( ? , ? )")
    #expect(normalizedSQL(once) == once)
  }
}
