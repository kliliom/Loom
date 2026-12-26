# Compile-fail fixtures

Programs that must not compile, and a few that must. They pin what the type system and the macros
refuse: the `CompileFailTests` entries of the test plans in `Specs/` (`03-query-dsl.md` §11 describes
the mechanism; `01`, `02`, `04`, `05` and `06` list further cases).

This directory is not a SwiftPM target and must stay out of `Package.swift`: the package build never
compiles it.

## Running

```sh
.bin/compile-fail                                   # all fixtures
.bin/compile-fail Tests/CompileFail/Some.swift      # chosen fixtures
LOOM_COMPILE_FAIL_SCRATCH=.build-cf .bin/compile-fail
```

The script builds the package (`swift build`, in `.build` unless `LOOM_COMPILE_FAIL_SCRATCH` names
another scratch path), then type-checks each fixture on its own against the built `Loom` and `LoomCore`
modules with the `LoomMacros` plugin loaded, in Swift 6 mode. Macro diagnostics and errors inside
expansions are therefore the real compiler's. The output of each compile is kept in
`<scratch>/compile-fail/<fixture>.log`.

Exit codes: `0` clean, `1` a fixture did not behave as it promises, `2` the script could not set up
(no modules, no plugin, no fixtures, no positive control).

## Writing a fixture

One mistake per file. The file starts with what it expects:

| First line(s) | Meaning |
|---|---|
| `// expect-error: <text>` | the compile must fail, and an error must contain `<text>` |
| `// expect-warning: <text>` | the compile must succeed, and a warning must contain `<text>` |
| `// expect-success` | the compile must succeed with no warning (`-warnings-as-errors`) |

A file may start with several `expect-error` lines (or several `expect-warning` lines); each must be
met. After them, a comment says which spec entry the fixture pins and why the program is wrong.

- Quote enough of the diagnostic to tell it from any other error the file could produce. `error:`
  alone is for the cases where a spec says the wording is not asserted.
- A fixture whose output contains `reasonable time` fails whatever it expects: the type checker gave
  up, which is never the diagnostic a fixture wants (`03-query-dsl.md` §11).
- Fixtures are invalid at the type level only. They parse, and `swift format lint --strict` covers them
  like any other source file.
- `Control_*.swift` are the positive controls. They prove that the search paths and the plugin work, so
  that a broken setup cannot make every other fixture "fail as expected", and they check that
  expansions compile without warnings. Keep at least one.
- `MacroDiagnostic_*.swift` check that a diagnostic of the macros reaches the compiler's output with
  its message. The complete set of macro diagnostics, with positions and fix-its, is in
  `Tests/LoomMacrosTests`.
- `Message_*.swift` are the message fixtures of `03-query-dsl.md` §6.9 rule 45: a mistake inside a
  closure of a chain written as one expression, which must be reported with the message of the
  mistake. Keep the chain one expression and quote the message, not `error:`.
- `Repository_*.swift` are the `CompileFailTests` entries of `06-repositories.md` §11: what a
  repository does not have for its entity, and what the `Sendable` and `database` rules of §4 refuse.
  `Control_Repository.swift` is their positive control, and `Control_LiveOnAnotherActor.swift` that of
  `LiveDynamicMemberOnAnotherActor.swift` (`08-live-objects.md` §6.7 rule 26).
- The compiler expands the member role of a macro when it needs the members. With `-typecheck` it
  never does for an enum nobody uses, so a fixture for a diagnostic of that role on an enum refers to
  a member (`MacroDiagnostic_RepositoryOnEnum.swift`).
- A case that needs an API of a later phase is added with that phase. Do not approximate it with a
  stand-in.
