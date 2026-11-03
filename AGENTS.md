# Working on zig-source-audit

Use `.zigversion`. Read DESIGN.md before changing metrics, ownership or rules.
Keep the analysis library independent of IO and product paths. The CLI owns file
selection and limits; consumers own their architecture rules. Preserve stable
source-relative paths, explicit unresolved imports and advisory metric semantics.

Format touched Zig, run `zig build test check` in Debug and ReleaseSafe, exercise
the separate package caller, and check the actual CLI on synthetic fixtures.
Use testing-allocator/fault-injection checks for owned-result changes. Record
what was executed and keep provider checks separate from consumer acceptance.

Commit each verified slice with a temporary complete message and `git commit -F`;
remove the message afterward using `rm -- path`. Preserve unrelated edits.
Do not push or publish unless requested.
