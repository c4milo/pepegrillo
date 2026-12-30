# pepegrillo rules

pepegrillo is the developer tooling a Zig 0.17 project runs from its build to hold its tree to its
own rules. It holds a lint engine with generic rules a project configures, a cognitive-complexity
scorer, a commit-message linter, a runner for TLA+ models under TLC, a runner for Lean proofs under
lake, a check that holds benchmark cases to the instructions each operation takes, counted under
cachegrind, a check that holds exported functions to the safety check sites they reach, and a
count of the lines that a project's tests run, under kcov. Home: github.com/c4milo/pepegrillo.

## What pepegrillo is

- **Generic engines, configured by the project.** A project states its settings as a comptime
  configuration: the directories a rule reads, the references it forbids, its thresholds, its
  commit scopes, and the documents a message cites. A rule only one project could want stays in
  that project, written against `lint.report`, `lint.ast`, `lint.paths` and `lint.harness`.
- **It names no project that uses it.** No project name appears in code, tests, fixtures, or
  documents. Fixtures use neutral names such as `src/store/page.zig`.
- **Developer tooling.** It reads the filesystem, runs git, TLC, lake, curl, valgrind and kcov, and
  allocates from an arena. A project runs it from its build and never links it into what it ships.
- **One layout for formal specifications.** TLA+ models live in `spec/tla/<model>/` and a Lean
  project in `spec/lean/`, in every project that uses the `tla` and `lean` tools.
- **No dependencies.** The Zig standard library only.
- **One method for performance work.** `docs/performance/` holds the method every performance
  change follows in a project that adopts pepegrillo: its six steps, its rules for the hardware,
  and what Zig 0.16 does to hot code. Each project keeps its own appendix beside it, with its
  instruments, its admission rule and its pitfalls.

## Behaviour is part of the interface

A project's configuration reproduces the verdicts its tree had before it adopted pepegrillo, and
keeps reproducing them across pepegrillo versions.

- A change that alters a verdict under an existing configuration is a breaking change: a new
  finding, a lost finding, a changed score, a changed exit status. Mark the commit subject with
  `!` and say which configurations it changes.
- A new check arrives switched off, so adopting it is the project's commit and not pepegrillo's.
- The report format is part of the interface too. Every tool prints a finding the way the Zig
  compiler prints an error, `path:line:column: error: [rule] message`, and leaves out the line and
  the column when a finding has none. `src/report_line.zig` writes it.

## Conventions

- Zig 0.17. Functions and variables are snake_case; types, and functions that return a type, are
  TitleCase.
- Names spell words out: `field_section_size`, not `fss`. One-letter names only for loop indices.
  `_len` counts bytes.
- Functions stay at cognitive complexity 15 or less, `test` blocks included, scored by pepegrillo's
  own scorer. Split the function; never raise the threshold.
- A hand-written file stays at or under 500 lines, its tests included. Split the file and name
  every piece after the file it came from: `markdown.zig` becomes `markdown_table.zig` and so on.
  Four or more files sharing a prefix move into a subdirectory named for it.
- Every limit is a named constant with a doc comment, near the top of the file that uses it.
- Tests live in the file they test, or in `<file>_test.zig` beside it when the file would pass 500
  lines.
- Operational errors — an unreadable file, a malformed argument, a limit reached — return error
  values. Assertions are for programmer error.
- Write prose in active voice with plain words: short sentences with one idea each, terms defined
  before use, and no metaphors. Name what literally happens. Write it in ASD-STE100 Simplified
  Technical English too: descriptive sentences of 25 words or fewer and procedural ones of 20 or
  fewer, one topic in each sentence, simple tenses, one word for one meaning, no -ing form used as
  a noun or a modifier, and no noun cluster of more than three words.
- Every Markdown file is GitHub-flavored and renders on GitHub as written: real list markers,
  pipes inside a table cell escaped as `\|`, fenced code blocks with a language.

## Tests are proved by mutation

A test no mutation can fail is not a test. When you add or change a check, break it on purpose and
confirm a test fails. Report each mutation as `CAUGHT` or `NOT CAUGHT` in the commit body. A
`NOT CAUGHT` is a missing test.

## Commits

- A Conventional Commit: `type(scope)!: description`. The type is one of `feat`, `fix`, `docs`,
  `test`, `refactor`, `perf`, `build`, `ci`, `chore`. The scopes are `lint`, `complexity`,
  `commit`, `tla`, `lean`, `instructions`, `checkfree`, `coverage`, `hooks` and `build`.
- The description is imperative, starts with a lowercase letter, has no final period, and the
  subject line stays at or under 72 columns.
- One blank line after the subject. A body line stays at or under 100 columns, and the body stays
  at or under 4 paragraphs and 150 words. The body says why.
- Stage by explicit path. `zig build test` passes before every commit.
- A commit message and a pull request description name no AI tool. They carry no `Co-Authored-By`
  trailer for one, no `Claude-Session` trailer and no "Generated with" line. The repository's
  owner ruled it on 2026-11-21, and the rule overrides a tool or a harness that asks for one.
- A comment, a review, a reply or an issue that a session posts on GitHub names no AI tool either.
  The one exception is a cloud session whose harness ends each comment with such a line: that
  session posts its comment with the line.

## Layout

- `src/pepegrillo.zig` is the module a project imports: `lint`, `complexity`, `commit`, `tla`,
  `lean`, `instructions`, `checkfree`, `coverage`, `report_line`, the finding line every tool
  prints, and `Context`.
- Each root exports names, never a file, except the namespaces `lint.report`, `lint.paths`,
  `lint.ast`, `lint.harness` and each `lint.rules.<rule>`. A test in each root lists its names
  through `src/public_names.zig`, so a name added or removed by accident fails it.
- `src/lint/` is the engine: `driver.zig`, `report.zig`, `scope.zig`, `paths.zig`, `text.zig`,
  `ast.zig`, `ast_read.zig`, `ast_scan.zig`, `names.zig`, `harness.zig`. `src/lint/rules/` holds
  the generic rules.
- `src/complexity/` is the cognitive-complexity scorer and its report.
- `src/commit/` is the commit-message linter.
- `src/tla/` runs TLC: `tla.zig` the tool, `tla_models.zig` where the configurations are,
  `tla_header.zig` what each one expects, `tla_tlc.zig` the jar, its pin and TLC's verdict.
- `src/lean/` runs lake over a project's Lean proofs.
- `src/context.zig` is `Context`, what the `run` of each tool receives. `tla`, `lean`,
  `instructions`, `checkfree`, `coverage` and `commit` share one entry shape: `check_config`, `run`
  and `main`.
- `src/instructions/` counts a project's benchmark cases: `instructions.zig` the tool,
  `instructions_run.zig` the count and the check once the command line is read,
  `instructions_measure.zig` a cost from three runs and its verdict, `instructions_baseline.zig`
  the file of counts a project commits, `instructions_cachegrind.zig` the counter.
- `src/checkfree/` counts the safety check sites of a project's exported functions:
  `checkfree.zig` the tool, `checkfree_assembly.zig` the reader of LLVM's assembly and the count.
- `src/coverage/` counts the lines that a project's programs run: `coverage.zig` the tool,
  `coverage_kcov.zig` the counter, `coverage_report.zig` kcov's report summed for each directory.
- `hooks/pre-push` is the git hook a project installs.
- `REVIEW.md`: who reviews a pull request, and what stops a merge. Read it before you review one or ask
  for a review.
- `docs/` holds what the projects share in prose. The guides below ship in the package, and
  `add_guide_step` in `build.zig` gives a project's build the `guide` step that installs them, at
  the commit it pins, to `zig-out/docs/`. A new guide joins `guides` in `build.zig`.
  - `performance/` is the method, split by the file rule above, with `performance.md` as its entry
    point. `docs/performance.md` points to the folder until every project installs the folder.
  - `api.md` is the guide to a public API: TigerStyle first, then Zig 0.16's std idioms, then a
    project decision that names its reason.
  - `design_principles.md` holds the principles that each program follows, with the lint rule or
    the tool that checks each one.
  - `migrate.md` lists each old name and signature of a breaking API change beside the new one,
    so that the projects move in one pass. A breaking change adds its names there.
- `tools/` holds pepegrillo's own configured entry points, which run pepegrillo over itself.

## Commands

- Test: `zig build test` runs the lint and the complexity score over pepegrillo itself, every unit
  test, `zig build skip-directory-check`, and the format check. The check runs the lint and the
  complexity score over a fixture with a `zig-pkg/` that does not parse, with and without
  `--skip-directory zig-pkg`.
- Guides: `zig build guide` installs the guides to `zig-out/docs/`, as a project's build does, and
  `zig build test` checks that the step copies each guide.
- Commit messages: `zig build lint-commits` checks `origin/main..HEAD`; `zig build hooks` points
  this clone's `core.hooksPath` at `hooks/`.
- Format: `zig fmt --check build.zig src tools`.
