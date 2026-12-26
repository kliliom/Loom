# Type-checker budget fixtures

Predicates that must type-check within the budget of `Specs/03-query-dsl.md` §6.5, 200 ms for one
expression, and two that measure where the budget ends. They are the `TypeCheckerBudgetTests` entry of
`03-query-dsl.md` §11.

This directory is not a SwiftPM target and must stay out of `Package.swift`: the package build never
compiles it.

## Running

```sh
.bin/type-check-budget
LOOM_TYPE_CHECK_BUDGET_SCRATCH=.build-tcb .bin/type-check-budget
```

The script builds the package (`swift build`, in `.build` unless `LOOM_TYPE_CHECK_BUDGET_SCRATCH` names
another scratch path) and type-checks each file on its own against the built `Loom` and `LoomCore`
modules with the `LoomMacros` plugin loaded, in Swift 6 mode, as `.bin/compile-fail` does. The output of
each compile is kept in `<scratch>/type-check-budget/<file>.log`.

Exit codes: `0` clean, `1` an expression over the budget or an error, `2` the script could not set up.

## The files

| File | Checked with | Fails the script |
|---|---|---|
| every `.swift` file here except `CeilingFixtures.swift` | `-Xfrontend -warn-long-expression-type-checking=200` | on any such warning, and on any error |
| `Tests/LoomDatabaseTests/JoinChains.swift` with the models of `Tests/LoomDatabaseTests/Models` | the same | the same; skipped with a note while the file does not exist |
| `CeilingFixtures.swift` | `-Xfrontend -debug-time-expression-type-checking` | never |

- `BudgetFixtures.swift` holds what the test plan lists: 30 predicates within §6.5 rule 28, the 6-term
  and 8-term `||` predicates written the three ways that stay cheap, twelve operator comparisons over
  six `where` calls, and 24 and 48 named comparisons.
- `LeftJoinedFixtures.swift` holds a predicate the spec puts inside the budget and the compiler does
  not; its header says which rule it contradicts. The script fails on it until that is settled.
- `CeilingFixtures.swift` holds the 6-term and 8-term `||` predicates as single operator chains. The
  script prints the time of each, found through the `// ceiling: <n>` comment on the line above the
  expression. A chain the type checker gives up on is reported as that. An 8-term chain under 200 ms
  prints a notice: the compiler or LoomCore's overloads have changed and §6.5 rule 28 is due for a new
  measurement.

## Writing a fixture

- A file declares its own models and imports only `Foundation` and `Loom`.
- One expression per statement, written `_ = …`: the budget is per expression, and the warning names
  the line the expression starts on.
- The times are wall-clock times of the type checker. Run the script on a machine that is not busy
  before reading a figure near the budget as a regression.
- `swift format lint --strict` covers the files like any other source file.
