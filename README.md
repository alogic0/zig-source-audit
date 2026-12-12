# zig-source-audit

Zig 0.17.0 source metrics, import graphs and configurable architecture checks.
One independent `source_audit` library and a `zig-source-audit` CLI, using only
the Zig standard library. Initial qualified host: Linux x86_64.

```sh
zig build install
zig-out/bin/zig-source-audit --root /path/to/project --include src --json
zig build run -- --root /path/to/project --include src --rules architecture.json
```

The CLI reports function/test spans, bytes, decisions, switch arms, nesting,
dense control-flow lines, literal imports, reverse dependencies and cycles.
Metrics advise review; they do not calculate a difficulty score or impose size
thresholds. The graph follows literal file imports and optional module bindings.
The compiler's full build graph remains outside its scope.

Boundary rules are consumer-owned JSON. Constraints inside one selector are
ANDed, selector lists are ORed, and the first matching rule labels a violation:

```json
{"schema_version":1,"rules":[
  {"name":"core independence","from":[{"prefix":"src/core/","tests":"exclude"}],
   "deny":[{"prefix":"src/ui/"},{"tests":"only"}]}
]}
```

Selectors support `exact`, `prefix`, `suffix`, `contains`, `exclude_paths` and
`tests` (`any`, `only`, `exclude`). Violations include the complete reachable
import chain. Production inline-test imports are excluded from the graph, and
test files are not traversed as intermediate dependencies. Explicitly selected
test origins can still be checked. No product-specific paths are built in.

## Checking domain dependencies

Version 0.2.0 adds two optional sections to the same rules file. For example,
allow one parser to import the output writer while keeping other crossings
closed. Save this as `architecture.json` and run the command above.

```json
{
  "rules": [],
  "imports": {
    "modules": [
      {"name": "writer", "path": "src/io/write.zig"},
      {"name": "std", "path": null}
    ],
    "strict_modules": true,
    "include_inline_tests": true
  },
  "architecture": {
    "domains": [
      {"name": "parser", "root": "src/parser"},
      {"name": "io", "root": "src/io"}
    ],
    "permissions": [
      {"source": "src/parser/main.zig", "target": "src/io/write.zig"}
    ],
    "forbid_cycles": true
  }
}
```

- Each module name has one binding across the scan. A path must identify a
  scanned file. Use `null` for external modules. Strict mode rejects missing
  bindings as configuration errors. Mapped imports participate in all graph
  checks, keep their original names and count once alongside literal aliases.
- Domain roots are canonical relative files or directories. The longest
  matching root owns each file. Use `.` for a fallback. Duplicate names or
  roots and unassigned files are configuration errors.
- Omit `permissions` to explore the graph. Set it to `[]` to forbid all direct
  crossings. Otherwise list exact file pairs. Add an `"exception"` field with
  a nonempty reason to mark a temporary allowance. Unapproved imports, obsolete
  permissions and exceptions, unresolved imports and undeclared modules fail
  this check. Scan the complete policy scope to avoid false stale entries.
- Domain cycles are advisory unless `forbid_cycles` is true. JSON adds
  `architecture.pairs` with import counts and examples, `architecture.cycles`
  with component members and a concrete witness, plus `violations`,
  `exceptions`, `approved` and `failed` within `architecture`. Direct permissions
  never override the transitive deny rules in `rules`.

Repeat `--include`/`--exclude` with canonical relative paths; selection defaults
to the whole root. Git, build/package caches, node_modules and vendor directories
are skipped, as are symlinks. Admission is bounded at 100,000 files, 16 MiB per
file, 256 MiB total source and 1 MiB of rule JSON. Oversized input fails without
a partial report. Exit status: 0 success, 1 syntax/rule failures, 2 usage/IO or
admission errors. By default missing local imports and cycles are advisory.
JSON output is sorted and reproducible for fixed inputs.

## Library

Add `.source_audit = .{ .path = "../zig-source-audit" }` during development, or
pin the verified source archive. Copy it to `vendor/`, run
`zig fetch vendor/zig-source-audit-0.2.0.tar.gz`, and compare the printed hash
with the distribution receipt. Add a `.source_audit` dependency with
`.url = "file:vendor/zig-source-audit-0.2.0.tar.gz"` and `.hash` set to that
verified hash. The command uses a filesystem path; relative `file:` URLs belong
in the manifest. Commit both files and check the consumer with an empty global
cache. Wire the module into a consuming root:

```zig
const dep = b.dependency("source_audit", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("source_audit", dep.module("source_audit"));
```

```zig
const audit = @import("source_audit");
var report = try audit.analyze(allocator, &.{
    .{ .path = "src/example.zig", .text = "fn example() void {}" },
});
defer report.deinit();
```

The owned report copies inputs and retains all output data until `deinit`.
It records invalid syntax per file, and returns allocation/path/duplicate-source
errors. `report.check(rules)` returns diagnostics owned by the same report.
Use `audit.analyzeWithConfig(allocator, input, imports)` for module bindings
and `report.checkArchitecture(policy)` for the domain result. The types
`audit.imports.Options` and `audit.architecture.Policy` match the JSON sections
above. See `tests/package/main.zig` for a complete caller.
The original `structure`, `imports` and `readability` modules are also exported;
their allocating low-level APIs are intended for a caller-owned report arena.
See [DESIGN.md](DESIGN.md) for exact scope and lifetime boundaries.

```sh
zig fmt --check build.zig build.zig.zon src tests
zig build test check --summary all
zig build test check -Doptimize=ReleaseSafe --summary all
cd tests/package
zig build test --summary all
zig build test -Doptimize=ReleaseSafe --summary all
```

The CLI can also run as `zig run src/main.zig -- ...`, allowing canonical source
snapshots in tooling that launches standalone Zig programs. Source notices are
in [NOTICE](NOTICE); code is [MIT licensed](LICENSE). Consumer acceptance remains
separate from provider tests. No network service or external runtime is needed.
