## Unreleased

### architect: `draft-document` takes a pattern's languages and frameworks

Fix. A pattern drafted with `draft-document` (v0.56) had no `langs` or `fws`, so a person had to add them by hand, unlike with `architect_server import`.

- New optional arguments `langs` and `fws`: lists of strings, or one string separated by commas. They are sent only when given. For a pattern only: the server refuses them on a guideline, and its message is passed on. `packages/architect` 1.1.0 → 1.2.0.
- **Needs an architect_server that takes them** (2026-12-16). One with the draft route but without the tags answers `Error: Unknown field(s): langs…` and stores nothing; a draft without tags works with both.
- Skill: `architect-brief` step 6 names the two arguments.

Rebuild + reinstall the architect binary (`./build.sh build`) and **build a new plugin** (`./build-plugins.sh`): a skill changed.

### architect: draft a guideline or pattern (`draft-document`)

Feature. A coding agent can now hand over what it learned: `architect draft-document` with `kind` (`guideline`|`pattern`), `title`, `body` and an optional `summary` creates a **draft** in Architect that a person reviews and publishes, edits or deletes in the app. The agent cannot publish it, edit any existing document, or read the draft back (`get-document` answers "not published" until a person publishes it).

- Sends `POST /ext/v1/documents {dir, kind, title, summary?, body}` with `dir` the main checkout of `project_dir` (a worktree path resolves as for the other operations), **one attempt** only. The answer reads `Drafted pattern "<title>" (id <id>, revision A).` and says it is a draft a person publishes.
- Checked before any request: `kind`, `title` and `body` are required, `kind` must be `guideline` or `pattern`, and any other argument is refused.
- Error lines for this operation: 422 "the draft looks like it contains a credential. Remove it and send again.", 429 "too many drafts from this agent in the last hour. Try again later." (20 an hour per token), 413 "the draft is too large (at most 64 KiB)."; a 400 or 409 passes the server's message on. `send-message`'s lines are unchanged.
- The tool description now says when to draft (a reusable solution or a rule worth keeping, not notes on a task) and no longer calls the tool read-only apart from send-message. `packages/architect` 1.0.0 → 1.1.0.
- **Needs an architect_server that serves `POST /ext/v1/documents`** (architect_server, 2026-12-16, decision O-D9). An older server answers with the "this architect tool is too old" line, the wording a route it does not know always gets.
- Skills: `planner-do-task`, `planner-do-sub-task`, `planner-do-parent-task`, `planner-ad-hoc-task`, `unsafe-ad-hoc-task` and `planner-plan` add one sentence to their architect step (draft a pattern or guideline when you found reusable knowledge); `architect-brief` gains a step 6 on how to draft.

Rebuild + reinstall the architect binary (`./build.sh build`) and **build a new plugin** (`./build-plugins.sh`): skills changed.


### filesystem: a worktree path as project_dir works in that worktree

Bug fix. A `project_dir` of `<repo>/.worktrees/<slug>[/<folder>]`, passed to a filesystem server registered on the main checkout, was mapped to the main checkout (`resolveProjectDirAlias`) and every operation worked there: `read-file`, `read-files`, `list-content` and `search-text` returned the main checkout's content, and `edit-file`, `create-file`, `create-directory` and `extract` changed the main checkout's files. Nothing in the result said so. A `--read-only` server did the same for its four reading operations.

- Such a `project_dir` now stands for that folder of the worktree, as if the server were registered on it: `path` is relative to it, `list-content` and `search-text` show paths relative to it, and `.worktrees/...` paths are refused. `project_dir=<repo>/.worktrees/<slug>` with `path=X` is the same file as `project_dir=<repo>` with `path=.worktrees/<slug>/X`.
- Routed, not refused with the equivalent call (as the runners do): the worktree is found with the rules that `.worktrees/<slug>/<path>` already has (`resolveToolPath`), and the git tool treats such a `project_dir` the same way, so one `project_dir` now works for both tools.
- The allowed paths are those of the registered project, mapped into the worktree, so the worktree has exactly the restrictions of the main checkout. The worktree's own `jhsware_code.yaml` is not read.
- Refused, with nothing read or changed in the main checkout: a `.worktrees/<slug>` that is not an existing git worktree directly under the repository's `.worktrees/` (a missing folder, a plain folder, a `.worktrees` folder below the repository root), a folder that does not exist in the worktree, a hidden folder, and any worktree path on a `--read-only` server (it reads only the folder it was started on).
- Unchanged: the main checkout as `project_dir` (plain paths and `.worktrees/<slug>/<path>`), and a server registered on the worktree itself, for both spellings of `project_dir`.
- Code: `worktreeProjectDir` in `filesystem/lib/src/worktree_project_dir.dart`, called from `_handleFileSystem`. The detection is shared: `aliasedWorktree` and `readOnlyWorktreeProjectDirError` in `shared_libs/lib/src/project_dir_resolver.dart` and `remapAllowedPathIntoWorktree` in `shared_libs/lib/src/worktree_paths.dart` replace the copies in the git tool (`impliedWorktreeBranch`, `resolveWorktreeTarget`) and in `worktreeProjectDirMismatch` (the runners); their behaviour and messages are unchanged. New tests: `filesystem/test/worktree_project_dir_test.dart` (19 tests through the real stdio server; 16 failed before the fix).

Rebuild + reinstall the filesystem binary (`./build.sh build`). The git and runner binaries need no rebuild: the shared code they now call behaves as before. No skill or agent changes, so no new plugin is needed.

### git: a worktree path as project_dir runs in that worktree

Bug fix. A `project_dir` of `<repo>/.worktrees/<slug>[/<project>]`, passed to a git server registered on the main checkout, was mapped to the main checkout (`resolveProjectDirAlias`) and every operation ran there: `merge` merged into the main checkout's branch, `add` and `commit` staged and committed on it, `branch-create` and `branch-switch` switched it, the stash operations took its uncommitted work, `tag-create` tagged its HEAD, `status`, `diff` and `log` reported on it, and `worktree-remove` removed the worktree the caller was in. Nothing in the result said so.

- Such a `project_dir` now stands for its worktree: every operation runs there, as with `worktree=<branch>`, and the result starts with `[worktree <branch>: .worktrees/<slug>]`. The registered project's allowed paths are remapped into the worktree. `worktree-remove` refuses the worktree in `project_dir`, and `worktree-create` without `from` starts at that worktree's HEAD.
- Refused, with nothing run in the main checkout: `branch-create` and `branch-switch` (they would change the branch the worktree was created for; the message points to `worktree-create`), a `worktree=` that names another worktree, a `.worktrees/<slug>` that is not a registered worktree, one with a detached HEAD, one whose branch does not belong to the folder, and any worktree path on a `--read-only` server.
- `worktree=<branch>` is now also accepted by `merge`, `stash`, `stash-apply`, `stash-pop` and `tag-create`. `merge branch=<other> worktree=<branch>` merges `<other>` into the worktree's branch.
- `merge` names the branch it merged into: `Merged <branch> into <current>` instead of `… into current branch` (which hid the bug). On a detached HEAD it still says `current branch`.
- A server registered on the worktree itself (`--project-dir=<repo>/.worktrees/<slug>`) is unchanged.
- Code: `impliedWorktreeBranch` and `impliedWorktreeRefusal` in `git/lib/src/worktree_target.dart`, called from `_handleGit`. New tests: `git/test/git_worktree_project_dir_test.dart` (17 tests through the real stdio server; 16 failed before the fix).

Not changed in this entry: the filesystem tool, which had the same bug (fixed in the entry above).

Rebuild + reinstall the git binary (`./build.sh build`). No skill or agent changes, so no new plugin is needed.

### dart-runner, flutter-runner: reporter option for test

- New `reporter` argument for the `test` operation of both runners: `silent` (default), `failures-only`, `expanded` or `json`. Any other value is refused before anything runs. The commands are `dart test --reporter <reporter> [target] [args...]` and `[fvm] flutter test --reporter <reporter> [target] [args...]`.
- `failures-only` prints each failing test with its error and stack trace, then one summary line; passing tests print nothing. Use it to see why tests failed without running them again. `silent` prints no test results, only the exit code and what the tests print; a test file that does not compile prints nothing.
- dart-runner's default output changes: `test` used to run with package:test's default (`expanded` when piped, a line per test) and now runs with `silent`. Pass `reporter: failures-only` to see failures, or `reporter: expanded` for the old output. flutter-runner's default is unchanged (it already ran with `silent`).
- `compact` and `github` are left out: they are for a terminal and for GitHub Actions. Flutter 3.19.5 and older accept neither `silent` nor `failures-only` (only `compact`, `expanded`, `github`, `json`); on those, pass `reporter: expanded` or `json`.
- flutter-runner lists `reporter` in its input schema only when `test` is registered (`--operations`).
- Shared rule in `shared_libs/lib/src/test_reporters.dart`: `testReporters`, `defaultTestReporter`, `testReporterSchema()`. New tests: `dart_runner/test/test_reporter_test.dart` (real `dart test` runs; the probe project resolves package:test with `pub get --offline`) and `flutter_runner/test/test_reporter_test.dart` (a fake `flutter` on PATH prints its arguments, so no Flutter SDK is needed).

Rebuild + reinstall the dart-runner and flutter-runner binaries (`./build.sh build`). No skill or agent changes, so no new plugin is needed.

### architect: new external MCP for architect_server

New package `packages/architect` (`jhsware_code_architect`), binary `jhsware-code-architect`, server key `jhsware_code_architect`, one tool `architect` (tool id `mcp__jhsware_code_architect__architect`). A coding agent reads what an architect_server has published about its project and sends the architect a message; it can change nothing in Architect. Design: architect_server `docs/architecture/external-architect-mcp.md`.

- Nine operations over `/ext/v1`: `get-brief`, `get-project`, `list-documents`, `get-document`, `list-targets`, `get-target`, `send-message`, `message-status`, `list-projects`. The project is sent as `?dir=<main checkout>` (a worktree path resolves to it). Results are text with a `Project dir:` header; lists are one line per item and end `More: start_at=<n>`; errors are one `Error: …` line.
- Configuration: `--project-dir=` (required, must exist), `--server-url=`, `--token=`, `--ca-cert=`, `--insecure`, each with an `ARCHITECT_SERVER_*` fallback; default URL `https://localhost:9470`, default CA `~/.architect/public/ca.crt` when it exists. Unknown arguments are an error (unlike the planner package). Without a token it starts and answers every operation with "not configured". The token is never printed.
- HTTP: CA-pinned `IOClient`, Bearer token, 30 s timeout; reads make two attempts on a connection error, `send-message` one.
- `build.sh` builds `jhsware-code-architect`. `claude.sh` has an `architect` selector (also in `all`), its own `--architect-server-url=`, `--architect-token=`, `--architect-ca-cert=` (and `ARCHITECT_SERVER_URL`, `ARCHITECT_SERVER_TOKEN`, `ARCHITECT_SERVER_CA_CERT`), puts the token only in the server's `env`, warns without one, and redacts it when printing the config.
- Tests: `packages/architect/test/` (config, every operation and error against an in-process fake server, retries, stdio end to end) and `test/servers/architect_mcp_test.dart` (start-up, unknown flag, the token never in stderr).

Build + install the new binary (`./build.sh build`, then install `bin/jhsware-code-architect` like the others). Issue a token on the architect_server host with `architect_server token issue --name "claude-code on <host>" --owner <email>`. No skill or agent change in this entry.

### filesystem, git: --read-only; dart-runner, flutter-runner: --operations

Start-up flags that make a tool read-only by what it registers and what it can reach (for architect_server's reviewing agents). Off by default: without them every tool behaves exactly as before.

- `jhsware-code-filesystem --read-only`: registers only `list-content`, `read-file`, `read-files`, `search-text` (enum, description and schema). Dot-paths are readable except `.git` and `.worktrees` at any depth; no `.worktrees/<slug>` addressing. Every path is resolved on disk, symbolic links included, and one whose real location is outside the project or its allowed paths, inside `.git`/`.worktrees`, or a broken link, is refused ("links outside the project are not followed"). `list-content` lists links without descending; `search-text` drops matches reached through a link out.
- `jhsware-code-git --read-only`: registers only `status`, `branch-list`, `stash-list`, `tag-list`, `remote-list`, `worktree-list`, `log`, `diff`, `signing-status`; no `worktree=`; a `diff` `target` starting with `-` is refused. Every git command the process runs gets `-c core.hooksPath=/dev/null -c core.fsmonitor=false --no-optional-locks` and `GIT_LFS_SKIP_SMUDGE=1`, `GIT_OPTIONAL_LOCKS=0`; `diff` and `log` also `--no-ext-diff --no-textconv` (`setReadOnlyGit` / `hardenedGitArgs` in `git_runner.dart`).
- `jhsware-code-dart-runner` / `jhsware-code-flutter-runner --operations=<list>`: registers only the listed operations plus `get_output`, `list_sessions`, `cancel`; an unknown name exits with code 1 and names it on stderr.
- Shared: `ServerArguments.readOnly` / `.operations`, `registeredOperations`, `runnerSessionOperations`, `operationNotRegisteredError` (`operation_filter.dart`), `validateRelativePath`/`isHiddenPath` `allowDotPaths`, `resolveToolPath` `readOnly`, and `real_path.dart` (`resolveRealPath`, `realPathInside`, `readOnlyRealPathError`). `McpStdioTestClient` gains `listTools`, `describeTool`, `operationEnum`, and returns JSON-RPC errors from `callTool` as text.
- The tool definitions of filesystem, dart-runner and flutter-runner moved to `lib/src/*_tool_definition.dart`; git's description and schema are now built per operation list (same text for the full list).
- New tests: `shared_libs/test/operation_filter_test.dart`, `read_only_paths_test.dart`; `filesystem/test/read_only_test.dart`; `git/test/git_read_only_test.dart` (a hostile repository: committed hooks, fsmonitor, external diff driver, textconv, each beside an unguarded control); `dart_runner/test/operations_flag_test.dart`, `flutter_runner/test/operations_flag_test.dart`.

Rebuild + reinstall the filesystem, git, dart-runner and flutter-runner binaries (`./build.sh build`). No skill or agent changes, so no new plugin is needed.

### flutter-runner: gen-l10n for localization files

- New `gen-l10n` operation: runs `[fvm] flutter gen-l10n [args...]` so an agent can generate localization files from the ARB files configured by `l10n.yaml`. Extra flags (`--arb-dir`, `--output-dir`, …) go in `args`; `working_dir` works as for the other operations. It runs synchronously, like `pub-get`, and is not refused by the worktree package-config guard (it reads `l10n.yaml` and the ARB files, not the package config).
- dart-runner is unchanged: there is no `dart gen-l10n` (it needs the Flutter SDK). Pure Dart projects using `intl_utils` already work through `run` with `target="intl_utils:generate"`.
- New test in `packages/flutter_runner/test/worktree_working_dir_test.dart`.

Rebuild + reinstall the flutter-runner binary (`./build.sh build`). `agents/runner-agent.md` changed, so a new plugin must be built.

### fetch: markdown headings and robots.txt on a non-default port

- `fetch-and-transform` (`html-to-markdown`, `fetch-to-markdown`) no longer mangles headings. `cleanMarkdown` called `replaceAll` with a `$1` replacement, which Dart inserts literally (`# Private` became `$1\ne`), and its pattern stopped one character short of the end of the line. It now uses `replaceAllMapped` and only adds a blank line after a heading that is directly followed by text.
- The robots.txt check reads robots.txt from the scheme, host and explicit port of the page. Before, it dropped the port, so a page on `http://host:8080/` was checked against `http://host/robots.txt`.
- New tests: `packages/fetch/test/convert_markdown_test.dart`, `packages/fetch/test/fetch_helpers_test.dart`.

Rebuild + reinstall the fetch binary (`./build.sh build`) so `bin/jhsware-code-fetch` has this. No skill or agent changes, so no new plugin is needed.

### fetch: read private GitHub repositories through a credential broker of the host

- New env var `GITHUB_BROKER_SOCK`: the path of the unix socket of a GitHub credential broker of the host (set by sysops_server for agent sessions). `fetch`, `fetch-links` and the URL operations of `fetch-and-transform` send `https` URLs of `github.com`, `www.github.com`, `raw.githubusercontent.com` and `api.github.com` (exact host, no user info, default port) to the broker first (`POST /v1/fetch`, protocol v1).
- Broker content is the page (no robots.txt check, no other request); a broker error is shown and the URL is not fetched directly; `handled: false` falls back to the direct fetch. A broker that is unreachable, answers other than 200, gives invalid JSON or times out (35 s) also falls back to the direct fetch, and a 401/403/404 then adds "GitHub credentials of the host were not available for this request."
- The fetch server never receives or stores a token; the broker adds it. The socket path is never logged or shown to the model; the startup log shows `githubBroker=on|off`. The tools take no token argument, and their descriptions say how to address private repositories and never to put a token in a URL. Without the env var nothing changes.
- `fetch` returns non-HTML content of the broker (a README, a source file) without the "cannot be simplified to markdown" prefix.
- The `fetch-and-transform` URL operations (`fetch-to-markdown`, `html-to-links`) now refuse a scheme other than `http` or `https`, as `fetch` does.
- All four fetch paths go through `fetchPage` (`packages/fetch/lib/src/page_fetcher.dart`); the client is `packages/fetch/lib/src/github_broker_client.dart`. `convert_operations.dart` was split (`convert_url_operations.dart`, `convert_links.dart`).
- New tests in `packages/fetch/test/` with a fake broker on a unix socket: the client, the page fetcher and the fetch server end to end.

Rebuild + reinstall the fetch binary (`./build.sh build`, or the release build) so `bin/jhsware-code-fetch` has this. No skill or agent changes, so no new plugin is needed.

### dart-runner / flutter-runner: pub-overrides for git worktrees

- New `pub-overrides` operation. With `working_dir=.worktrees/<slug>` (or `.worktrees/<slug>/<sub-dir>`) it writes a `pubspec_overrides.yaml` that re-points relative `path:` dependencies leaving the worktree (local development packages next to the repository) to the package they reach from the main checkout. Paths inside the repository are left alone.
- `pubspec_overrides.yaml` replaces the pubspec's whole `dependency_overrides`, so those are carried over. An untracked `pubspec_overrides.yaml` in the main checkout takes their place, as it does there.
- `pubspec_overrides.yaml` is added to the worktree's root `.gitignore` (commit that change on the branch). The generated file starts with a marker line; a file without it is never overwritten.
- If `pubspec_overrides.yaml` is tracked by git, the operation refuses with a warning: untrack it on the base branch (`git rm --cached`, add it to `.gitignore`, commit) before working in a worktree.
- Refused outside a worktree. Run it before `pub-get` in a fresh worktree; the package-config guard message says so.
- dart-runner's command helpers moved to `packages/dart_runner/lib/src/dart_commands.dart`.

Rebuild + reinstall the runner binaries (`build.sh`) to pick this up.

### git: worktree-list tolerates broken worktrees

- `worktree-list` no longer fails when git cannot run in one of the listed worktrees. That worktree is listed with a `[broken]` flag, followed by a `Broken: git status failed in <path>: <git error>` line per broken worktree and a hint on how to fix it. All other worktrees are listed as before.
- The usual cause is a repository that was moved while a worktree outside it was left on disk: the worktree's `.git` file still points at the old location. Git lists such a worktree as healthy, and `git worktree prune` does not remove it while its directory exists.
- The fix is manual: `git worktree repair <path>` run in the main checkout, or delete the worktree directory and run `git worktree prune`. The tool does not repair or prune these worktrees itself.

Rebuild + reinstall the git binary (`build.sh`) to pick this up.

### planner: refuse create-project for git worktree paths

- `create-project` refuses a `local_path` inside `.worktrees/<slug>` (the worktree root or any folder below it) and sends no request to planner_server. The error names the main checkout path: planner projects belong to the main checkout, so use that project's `project_dir`. `.worktrees-backup/...` and a bare `<root>/.worktrees` are not affected.
- When `project_dir` does not resolve and the path is inside `.worktrees/<slug>`, the error now adds a hint: pass the main checkout's `project_dir`, and do not create a planner project for a worktree.
- The tool description's `create-project` line states the rule.
- planner_server does not check this yet; the same rule for the server is tracked in the planner_server project.

Rebuild + reinstall the planner binary (`jhsware-code-planner`, `build.sh`) to pick this up. When the planner runs from source, the change applies after the MCP server restarts.

### dart-runner / flutter-runner: run in git worktrees

- `working_dir=.worktrees/<slug>` (or `.worktrees/<slug>/<sub-dir>`) runs the command inside a git worktree, from a session whose `project_dir` is the main checkout. The path rules are the filesystem tool's: only an existing worktree, no hidden segments or `..` after the slug, refused when `project_dir` is itself a worktree, and nothing is created. A sub-folder project maps to `<repo>/.worktrees/<slug>/<project>`.
- In a fresh worktree, run `pub-get` with the same `working_dir` first. The package-config guard refuses the package-resolving operations until then.
- A worktree-side `project_dir` that is aliased to the registered main checkout is now refused, because it would run on the main checkout's files. The error names the equivalent `project_dir` + `working_dir` call. `get_output`, `list_sessions` and `cancel` are not affected, and neither are sessions registered on the worktree path.
- Toolchain selection (`shell.nix` / `flake.nix`, FVM) stays anchored on the registered project dir. A branch that changes the toolchain pin still runs with the main checkout's toolchain.
- `resolveWorkingDir` moved to `shared_libs/lib/src/working_dir.dart`. New test-only library `package:jhsware_code_shared_libs/testing.dart` (`McpStdioTestClient`). New end-to-end tests for both runners; the flutter-runner package-config guard is now covered by a test.
- The skills `planner-do-parent-task` and `planner-do-sub-task` and the `runner-agent` now run the runners in the worktree (rebuild the plugin).

Rebuild + reinstall the runner binaries (`build.sh`) to pick this up.

### git: worktree operations and unstage

- New `unstage` operation (`files`, or `all=true` / `files: ["."]`). Changes only the index (`git restore --staged`; `git rm --cached` without `-f` in a repository without commits).
- New `worktree-list`, `worktree-create` (`branch`, `from`), `worktree-merge` (`branch`, `into`, `abort`) and `worktree-remove` (`branch`, `delete_branch`). Worktrees live at `<repo>/.worktrees/<branch-slug>`.
- `worktree-create` reuses an existing worktree for the branch, copies the project config and links `.fvm` with a byte-for-byte parity check (fail closed), and hides them through anchored entries in the shared `info/exclude`.
- `worktree-merge` is two-phase: it first merges the base into the branch inside the worktree (conflicts stay there; resolve and commit with `worktree=<branch>`, or `abort=true`), then lands the branch with `--no-ff` in the main checkout. It never switches the main checkout and refuses when it has tracked changes.
- `worktree-remove` has no force option: it refuses dirty, locked, main and the session's own worktree, and deletes the branch only with `git branch -d`.
- New `worktree` parameter on `status`, `add`, `unstage`, `commit`, `diff` and `log` runs them inside a worktree, with the main checkout's allowed paths. Only when `project_dir` is the main checkout.
- The tool definition moved to `packages/git/lib/src/git_tool_definition.dart` (`gitToolDescription`, `gitValidOperations`, `gitAllowedArgsByOperation`); staging lives in `staging_operations.dart`.

### filesystem: edit files in git worktrees

- Paths of the form `.worktrees/<slug>/<path>` read and edit files in a git worktree, with the same allowed paths as the main checkout. Only when `project_dir` is the main checkout.
- `.worktrees` and `.worktrees/<slug>` cannot be created or changed with the filesystem tool; only the git tool creates and removes worktrees.
- `read-files` denial text is now `Not allowed for: <path>. ...`.

Rebuild + reinstall the git and filesystem binaries (`build.sh`) to pick this up.

### Runners refuse package-resolving operations in a fresh git worktree

A worktree at `<root>/.worktrees/<slug>` has no `.dart_tool/` until `pub get`
runs there. Dart then walks up the directory tree, finds the main checkout's
package config and resolves local `package:` imports to the main checkout's
sources instead of the worktree's. `dart-runner` (`analyze`, `test`, `run`,
`pub-run`) and `flutter-runner` (`analyze`, `test`, `run`, `build`,
`pub-run`) now return an error that tells the caller to run `pub-get` first.
Rebuild + reinstall the runner binaries to pick this up.

### BREAKING: jhsware_code naming convention (packages, tools, binaries)

All packages now follow one convention based on the `jhsware_code` prefix.
Dart packages are `jhsware_code_<tool>` (snake_case), MCP tool names keep
their simple, easy-to-type dash form (`dart-runner`, `code-index`), compiled
binaries are `jhsware-code-<tool>`, and MCP server keys are
`jhsware_code_<tool>`.

**Package renames (pubspec `name:`):**
- `dart_dev_mcp` (root) → `jhsware_code`
- `filesystem_mcp` → `jhsware_code_filesystem`
- `git_mcp` → `jhsware_code_git`
- `dart_runner_mcp` → `jhsware_code_dart_runner`
- `flutter_runner_mcp` → `jhsware_code_flutter_runner`
- `fetch_mcp` → `jhsware_code_fetch`
- `planner_mcp` → `jhsware_code_planner`
- `code_index_mcp` → `jhsware_code_code_index`
- `apple_mail_mcp` → `jhsware_code_apple_mail`

**Tool names (dash form kept):**
- Tool names stay simple with dashes: `filesystem`, `git`, `planner`, `fetch`,
  `dart-runner`, `flutter-runner`, `code-index`, `apple-mail`,
  `fetch-and-transform`.
- `fetch_links` → `fetch-links` to match the dash convention.

**Binary renames** (rebuild + reinstall required):
- `file-edit-mcp` → `jhsware-code-filesystem`, `git-mcp` → `jhsware-code-git`,
  `dart-runner-mcp` → `jhsware-code-dart-runner`, `flutter-runner-mcp` →
  `jhsware-code-flutter-runner`, `fetch-mcp` → `jhsware-code-fetch`,
  `planner-mcp` → `jhsware-code-planner`, `code-index-mcp` →
  `jhsware-code-code-index`, `apple-mail-mcp` → `jhsware-code-apple-mail`.
- `apple_mail_mcp` is now part of the standard build.
- The installer package is `bin/jhsware-code-installer.pkg`.

**Entrypoint rename:** `packages/filesystem/bin/file_edit_mcp.dart` →
`packages/filesystem/bin/filesystem_mcp.dart` (a deprecated forwarder remains).

**Backwards compatible project config:** the permission file is now
`jhsware_code.yaml`, but the legacy `jhsware-code.yaml` name is still accepted
(preferred name wins when both exist). Config keys are matched with hyphens
normalised to underscores, so `code-index:` and `code_index:` both address the
`code-index` tool. Existing project permission files need no changes.

**Not renamed on purpose:** the code-index data root stays `~/.code-index`
(existing stores keep working), and operation names (e.g. `read-file`,
`branch-create`) keep their hyphenated form.

### BREAKING: planner is now a remote client (planner_remote → planner)

The `planner` MCP no longer opens a local `planner.db`. It is now a thin client
that proxies every operation to a separate **planner_server** over HTTPS.

- Package `planner_remote_mcp` renamed to `planner_mcp` (binary `planner-mcp`);
  the old local SQLite `planner` package was removed.
- Requires a planner_server URL and a service token (or an mTLS client cert):
  `--server-url` / `PLANNER_SERVER_URL` and `--token` / `PLANNER_SERVER_TOKEN`,
  plus optional `--ca-cert`, `--client-cert` / `--client-key`, and `--insecure`.
- `--planner-data-root` is no longer used by the planner (still used by code-index).
- Issue a service token on the planner_server host:
  `planner_server token issue --name <label> --kind mcp`.

### BREAKING: code-index rewrite (layered storage, MCP-driven invalidation)

**Removed operations:**
- `index-file` — replaced by `auto-index` with layer-aware parameters
- `show-file` — replaced by `get-file` with selectable layers
- `file-summary` — replaced by `get-file` with `layers: [0, 1]`

**New operations:**
- `auto-scan` — walk the project tree, compare hashes, return a structured indexing plan. Supports `since` (mtime pre-filter) and `rebuild: true` (clean rebuild).
- `get-file` — retrieve a single file's layered data (layers 0–4). Default: `[0, 1, 4]`. Includes `needs_reindex` stale detection.
- `get-files` — batched version of `get-file` for multiple paths.
- `usages` — search external symbol usages by symbol, module, dot-path pattern, or kind.
- `is-allowed` — check whether a path is inside the `code-index` allowed paths.

**Changed operations:**
- `auto-index` — now layer-aware; accepts `layers`, `short_summary`, `symbol_summaries`. Computes layer 0 + 2 deterministically for Dart files via `package:analyzer`.
- `search` — now also matches against external symbol usages via FTS.

**Other changes:**
- Database uses clean-rebuild semantics instead of schema migrations. If the on-disk schema version differs, the DB is discarded and rebuilt.
- Added `package:analyzer` dependency for deterministic Dart parsing (replaces regex-based `dart_parser.dart`).
- External symbol usages stored in dot-path notation (`module.source_path.symbol`) for cross-reference queries.
- Layered information model: metadata (0), short summary (1), symbols (2), per-symbol summaries (3), public API (4).
- `jhsware-code.yaml` allowed-path enforcement extended to all operations. Out-of-scope paths return structured `out_of_scope` responses.

## 0.1.0

- Initial version.
