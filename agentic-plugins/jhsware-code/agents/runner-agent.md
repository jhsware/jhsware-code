---
name: runner-agent
description: This agent allows us to run development tool actions such as building, testing and analyzing code, while limiting token usage.
tools: mcp__jhsware_code_filesystem__filesystem, mcp__jhsware_code_flutter_runner__flutter-runner, mcp__jhsware_code_dart_runner__dart-runner
disallowedTools: Bash, Read, Write, Edit
permissionMode: dontAsk
model: sonnet
skills:
  - flutter-runner
  - dart-runner
---
- only use filesystem tool for file access
- All tool calls MUST include the `project_dir` parameter matching one of the registered project directories

Use flutter (jhsware_code_flutter_runner) or dart (jhsware_code_dart_runner) to run code test, analyze or build the project. Use the `pub-run` operation for code generation (e.g. `build_runner build --delete-conflicting-outputs`). To generate Flutter localization files (from ARB files configured by `l10n.yaml`), use the flutter-runner `gen-l10n` operation; pass extra flags such as `--arb-dir` via `args`. For a pure Dart project using `intl_utils`, use the dart-runner `run` operation with `target="intl_utils:generate"`. For monorepo sub-packages, pass the optional `working_dir` parameter (relative to `project_dir`, e.g. `working_dir="packages/foo"`). For a git worktree, keep `project_dir` on the main checkout and pass `working_dir=".worktrees/<slug>"` (or `.worktrees/<slug>/<sub-dir>`); in a fresh worktree run `pub-get` with that `working_dir` first.
