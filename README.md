# pepegrillo

pepegrillo is the developer tooling a Zig 0.17 project runs from its build to hold its tree to its
own rules. It has eight tools:

- **lint**: a driver that walks the tree and runs rules over Zig and Markdown files, and generic
  rules a project configures: `forbidden_references`, `file_length`, `magic_numbers`,
  `denied_words`, `unbounded_loop`, `relative_import`, `defer_order`, `unreleased_acquire`,
  `markdown`, `static_alignment`, `global_state`, `undefined_fill`, `type_function_suffix`,
  `kept_options_pointer`, `slow_std`, `fuzz_seeds`, `threads_and_locks`,
  `thread_local`, `dependency_pins` and `standard_terms`.
  `lint.assert_all_resolve` and `lint.assert_all_match` check at compile time that the names a configuration holds still name something, so a rule
  cannot go quiet when what it guards is renamed.
- **complexity**: a cognitive-complexity scorer for every function and `test` block.
- **commit**: a Conventional Commits linter for commit messages, and a `pre-push` hook that runs it
  and then the project's quick checks.
- **tla**: runs the TLC model checker over every TLA+ model under `spec/tla/`, and checks each
  configuration reaches the verdict it expects.
- **lean**: builds the Lean 4 project under `spec/lean/` with lake.
- **instructions**: counts a project's benchmark cases under cachegrind, and fails a case whose
  instructions per operation moved past the project's threshold from a baseline the project
  commits.
- **checkfree**: counts the safety check sites each exported function reaches in the assembly of a
  ReleaseSafe build, and fails a count that differs from the table the project commits.
- **coverage**: runs a project's test binaries under kcov, and prints the share of lines that they
  run in each directory the project names, with a total.

The lint and the complexity score walk each directory they are given and leave out `.zig-cache`,
`zig-out` and `.git`. A project names more with `--skip-directory NAME`, such as `zig-pkg`, where
Zig 0.16 keeps the packages a project fetched.

A project states its settings in its own tool entry points. pepegrillo holds the engines and names
no project.

## Use it from a project

Add pepegrillo as a lazy dependency, pinned by hash:

```bash
zig fetch --save=pepegrillo git+https://github.com/c4milo/pepegrillo#<commit>
```

Then mark it lazy in `build.zig.zon`:

```zig
.pepegrillo = .{
    .url = "git+https://github.com/c4milo/pepegrillo#<commit>",
    .hash = "<hash>",
    .lazy = true,
},
```

In `build.zig`, ask for it only when the project is the root build. A project that depends on this
one then never fetches pepegrillo:

```zig
if (b.pkg_hash.len != 0) return;
const pepegrillo = b.lazyDependency("pepegrillo", .{}) orelse return;
const module = pepegrillo.module("pepegrillo");
```

Each tool is an executable whose root is one of the project's files, importing `module` as
`pepegrillo`:

```zig
// tools/lint.zig
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const rules = pepegrillo.lint.rules;

const file_length = rules.file_length.Rule(.{
    .scope = .{ .extensions = &.{ ".zig", ".sh" }, .include_directories = &.{ "src", "tools" } },
});

const Linter = pepegrillo.lint.Linter(.{file_length});

pub fn main(init: std.process.Init) !void {
    return Linter.main(init);
}
```

```zig
// tools/cognitive_complexity.zig
const std = @import("std");
const pepegrillo = @import("pepegrillo");

pub fn main(init: std.process.Init) !void {
    return pepegrillo.complexity.main(init);
}
```

Six tools, `tla`, `lean`, `instructions`, `checkfree`, `coverage` and `commit`, have one entry
shape. A project that runs one from its own entry point calls `run` with a `pepegrillo.Context`:

```zig
pub fn check_config(comptime project: Config) ?[]const u8
pub fn run(context: *const pepegrillo.Context, comptime project: Config, given: []const []const u8) !u8
pub fn main(init: std.process.Init, comptime project: Config) !void
```

`check_config` names why a configuration cannot run, and `main` makes that a compile error. `run`
reads `given`, the arguments without the program name, writes the report to `context.out`, and
returns the exit status.

## Formal specifications

A project keeps its formal specifications under `spec/`: TLA+ models in `spec/tla/`, one directory
per model, and one Lean 4 project in `spec/lean/`.

```text
spec/
  tla/
    store/
      Store.tla
      Store.cfg
      Store_crash.cfg
      mutants/
        skip_fsync.cfg
  lean/
    lakefile.toml
    lean-toolchain
```

Each `.cfg` file is one TLC run. Its first comment lines say what TLC must conclude, and may name
the module it checks when no `.tla` file's name prefixes its own:

```text
\* expect: violated
\* module: Store
```

A configuration that expects `holds` passes when every invariant and property holds. One that
expects `violated` passes when TLC finds a behavior that breaks one, which shows the property can
fail. A file in `mutants/` expects `violated` unless it says otherwise.

The `tla` tool pins TLC by release and SHA-256:

```zig
// tools/tla.zig
const std = @import("std");
const pepegrillo = @import("pepegrillo");

pub fn main(init: std.process.Init) !void {
    return pepegrillo.tla.main(init, .{
        .tlc_release = "v1.7.4",
        .tlc_sha256 = "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88",
    });
}
```

It runs the jar `$TLA2TOOLS_JAR` names. Without that variable it fetches the release's
`tla2tools.jar` with curl into `$XDG_CACHE_HOME/pepegrillo`, or `$HOME/.cache/pepegrillo`. It
refuses a jar whose SHA-256 is not the pinned one. TLC needs Java 11 or newer.

The `lean` tool runs `lake build` in `spec/lean/`, which must hold the `lean-toolchain` file elan
reads for the Lean release. lake is found on PATH or at `$HOME/.elan/bin/lake`.

```zig
// tools/lean.zig
const std = @import("std");
const pepegrillo = @import("pepegrillo");

pub fn main(init: std.process.Init) !void {
    return pepegrillo.lean.main(init, .{});
}
```

## Instruction counts

The `instructions` tool holds a project's benchmark cases to the instructions each operation
takes. A time needs a machine running nothing else, and a CI runner is never that machine. A count
is the same on a busy runner as on a quiet one, so it can gate a commit. A count sees no cache miss
and no mispredict, and code that spins or polls counts its wait, so a timed benchmark on a quiet
machine still judges what a count cannot see.

A project names its cases:

```zig
// tools/instructions.zig
const std = @import("std");
const pepegrillo = @import("pepegrillo");

pub fn main(init: std.process.Init) !void {
    return pepegrillo.instructions.main(init, .{
        .cases = &.{
            .{ .name = "cache_hit", .arguments = &.{"cache-hit"} },
            .{ .name = "query_build", .arguments = &.{"query-build"}, .rounds = 200 },
        },
        .threshold_per_mille = 20,
    });
}
```

Its build passes the benchmark program to the tool, once to check and once to write the baseline:

```zig
const instructions = b.addExecutable(.{
    .name = "instructions",
    .root_module = b.createModule(.{
        .root_source_file = b.path("tools/instructions.zig"),
        .target = b.graph.host,
        .imports = &.{.{ .name = "pepegrillo", .module = module }},
    }),
});
const check = b.addRunArtifact(instructions);
check.addArtifactArg(bench);
check.setCwd(b.path("."));
b.step("instructions", "Hold the benchmark cases to their counts").dependOn(&check.step);
const rewrite = b.addRunArtifact(instructions);
rewrite.addArg("--rewrite");
rewrite.addArtifactArg(bench);
rewrite.setCwd(b.path("."));
b.step("instructions-rewrite", "Write the counts anew").dependOn(&rewrite.step);
```

Each case runs `<program> <arguments...> <rounds>`: the program runs the case's operation `rounds`
times and exits 0. The tool counts a run of `rounds` twice, and a run of twice as many once. The
long run less a short one is what `rounds` operations cost, since both pay the same setup. When the
two short runs disagree, the case is unstable and fails: a counted case does the same work on every
run.

A case pins the code path it measures, and the build pins the program's optimize mode and CPU,
which the baseline cannot see. valgrind hides AVX-512 and SVE from a program's CPU probe, so a
program that picks its path at run time takes another path under the counter.

`zig build instructions-rewrite` writes `bench/instructions.zon`, which the project commits in a
commit that says why the counts moved:

```zig
.{
    .counter = "cachegrind 3.22.0",
    .zig = "0.16.0",
    .target = "x86_64-linux",
    .cases = .{
        .{ .name = "cache_hit", .rounds = 1000, .instructions = 153000 },
        .{ .name = "query_build", .rounds = 200, .instructions = 246800 },
    },
}
```

`zig build instructions` fails a case whose cost per operation moved past the threshold either
way, a shrink too, so the baseline follows each gain. It prints each finding at its case's line in
the baseline:

```text
bench/instructions.zon:8:12: error: [instructions] cache_hit grew to 160.2 instructions per operation, +4.7% from 153.0, past 2.0%
```

A baseline counted by another counter, Zig release or target is not compared; it is written anew.
The tool needs valgrind, which runs on Linux: `apt-get install valgrind` on a GitHub runner.
Anywhere else it reports that it cannot count, and exits 2.

## Check sites

A ReleaseSafe build keeps Zig's safety checks, and a check inside a vector loop can stop the loop
from staying vector. The `checkfree` tool counts, for each exported function whose name starts with
a project's prefix, the calls and branches to a panic function in it and in every function it
reaches. A failed assertion, `reachedUnreachable`, is not counted. The project pins each count in a
table, and the tool fails when a count differs from its pin, so a change that adds a check or
removes one changes the table in the same commit.

```zig
// tools/checkfree.zig
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const sites = @import("checkfree_sites.zig");

pub fn main(init: std.process.Init) !void {
    return pepegrillo.checkfree.main(init, .{
        .prefix = "lib_",
        .table = "tools/checkfree_sites.zig",
        .pins = &sites.pins,
    });
}
```

The project's build emits the assembly of the objects it names and passes each file:

```zig
const object = b.addObject(.{ .name = "kernels", .root_module = kernels, .use_llvm = true });
const check = b.addRunArtifact(checkfree);
check.addFileArg(object.getEmittedAsm());
b.step("checkfree-check", "Hold the kernels to their check sites").dependOn(&check.step);
```

Build the objects ReleaseSafe for a named target, so every host gives the same counts. `zig build
checkfree-check -- --record` prints the table the files give. A finding names the table:

```text
tools/checkfree_sites.zig: error: [checkfree] lib_crc32_avx2 reaches 6 check sites; the table pins 5
```

## Line coverage

The `coverage` tool counts the lines that a project's test binaries and other programs run. It
runs each program under kcov, merges the runs, and prints the share of lines in each directory
that the project names, with a total. A line that two programs run counts once.

```zig
// tools/coverage.zig
const std = @import("std");
const pepegrillo = @import("pepegrillo");

pub fn main(init: std.process.Init) !void {
    return pepegrillo.coverage.main(init, .{
        .directories = &.{ "src/store", "src/wire" },
    });
}
```

The project's build makes each test binary in Debug with LLVM, and passes it to the tool:

```zig
const coverage = b.addExecutable(.{
    .name = "coverage",
    .root_module = b.createModule(.{
        .root_source_file = b.path("tools/coverage.zig"),
        .target = b.graph.host,
        .imports = &.{.{ .name = "pepegrillo", .module = module }},
    }),
});
const store_tests = b.addTest(.{
    .root_module = b.createModule(.{
        .root_source_file = b.path("src/store/store.zig"),
        .target = target,
        .optimize = .Debug,
    }),
    .use_llvm = true,
});
const check = b.addRunArtifact(coverage);
check.addArtifactArg(store_tests);
check.setCwd(b.path("."));
b.step("coverage", "Count the lines that the tests run").dependOn(&check.step);
```

kcov reads the line table that the compiler writes. Zig's own x86-64 backend writes an incomplete
table, so set `use_llvm = true`. Zig compiles only the functions that code references, so a
function that no test references has no line to count and does not lower the share. A test that
calls `std.testing.refAllDecls` on a file makes the functions of that file count.

The tool prints one line for each directory, and the total at its output directory:

```text
src/store: note: [coverage] 91.6% of 1204 lines
src/wire: note: [coverage] 84.1% of 1816 lines
zig-out/coverage: note: [coverage] total 87.1% of 3020 lines
```

A share rounds down to a tenth of a percent, so a share under 100% never prints as 100.0%. kcov's
HTML report is at `zig-out/coverage/merged/index.html`. The tool deletes `zig-out/coverage` before
each run, because kcov adds a new run to the lines that an earlier run left there. When a program
fails, the tool prints the report, then the end of the program's output, and exits 1.

The tool pins the major release of kcov, 43 by default, in `kcov_release`. Another release can
count other lines. kcov runs on Linux:

- Ubuntu 26.04 has kcov 43: `apt-get install kcov`.
- Ubuntu 24.04 has no kcov package. Build kcov 43 from its source, or run the tool in a container.
- In a container, kcov needs ptrace: `--cap-add=SYS_PTRACE --security-opt seccomp=unconfined`.

## Guides

`docs/` holds the guides that every project that uses pepegrillo shares. The package ships them.

- [`docs/performance/`](docs/performance/performance.md) holds the method for each performance
  change.
- [`docs/api.md`](docs/api.md) holds the rules for a public API: TigerStyle first, then the idioms
  of Zig 0.16's standard library, then a project decision that names its reason.
- [`docs/design_principles.md`](docs/design_principles.md) holds the principles that each program
  follows: TigerStyle first, then one event loop on each core, no secret in clear, and code in
  domains.

[`docs/migrate.md`](docs/migrate.md) lists each name and signature that the API change of
2026-11-07 renamed or changed, so that a project moves in one pass.

A project's build adds the `guide` step with `add_guide_step` from pepegrillo's `build.zig`. The
step installs each guide, at the commit the project pins, to `zig-out/docs/`: the method to
`performance/`, the API guide to `api.md` and the principles to `design_principles.md`. A guide that pepegrillo adds later joins the step
with no change in the project.

```zig
// build.zig
const pepegrillo = b.lazyDependency("pepegrillo", .{}) orelse return;
const pepegrillo_build = b.lazyImport(@This(), "pepegrillo") orelse return;
pepegrillo_build.add_guide_step(b, pepegrillo);
```

## Try an unpushed change

`zig build --fork=<path to a pepegrillo checkout>` builds the project against that checkout in
place of the pinned commit.

## Develop pepegrillo

- `zig build test` runs the lint and the complexity score over pepegrillo itself, every unit test,
  and the format check.
- `zig build hooks` installs the `pre-push` hook in this clone. Before each push it checks the commit
  messages, the format and the lint.

`CLAUDE.md` holds the conventions.
