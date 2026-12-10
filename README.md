# jhsware_code

MCP (Model Context Protocol) servers for AI-assisted development (formerly "Dart Dev MCP").

## Naming convention

Everything in this repository follows one convention, based on the `jhsware_code` prefix:

| Kind | Pattern | Example |
|------|---------|---------|
| Dart package (pubspec `name:`) | `jhsware_code_<tool>` | `jhsware_code_filesystem` |
| MCP tool name (what agents call) | `<tool>` (dashes, easy to type) | `filesystem`, `dart-runner`, `git` |
| Bin entrypoint | `packages/<tool>/bin/<tool>_mcp.dart` | `packages/filesystem/bin/filesystem_mcp.dart` |
| Compiled binary | `jhsware-code-<tool>` (hyphens) | `jhsware-code-filesystem` |
| MCP server key (claude.sh / mcp config) | `jhsware_code_<tool>` | `jhsware_code_filesystem` |

Tool names stay simple and use dashes because they are typed often. Code identifiers (package names, server keys) use snake_case. In config files the two spellings are interchangeable (see Project Configuration).

## Features

This package provides the following MCP servers:

### 1. Filesystem MCP (`packages/filesystem/bin/filesystem_mcp.dart`)
Package `jhsware_code_filesystem`, tool `filesystem`. File system operations with restricted access to allowed paths:
- `list-content` - Recursively list files and directories
- `read-file` - Read a single file with line numbers
- `read-files` - Read multiple files
- `search-text` - Search for text patterns in files
- `create-directory` - Create directories
- `create-file` - Create new files
- `edit-file` - Edit existing files (insert or replace lines; whole-file overwrite requires `overwrite: true`)
- `extract` - Extract lines from one file and insert into another

#### Editing files in a git worktree

When `project_dir` is the main checkout of a git repository, a path of the form `.worktrees/<slug>/<path>` reads or edits `<path>` in the git worktree at `<repo>/.worktrees/<slug>` (see [Working in a git worktree](#working-in-a-git-worktree)). `<path>` is the same project-relative path as in the main checkout, and the same allowed paths apply: `.worktrees/feat-foo/packages/x.dart` is allowed exactly when `packages/x.dart` is.

- Only existing git worktrees directly under `.worktrees/` are accepted.
- Only the git tool creates and removes worktree folders (`worktree-create` / `worktree-remove`). The filesystem tool cannot create or change `.worktrees` or `.worktrees/<slug>` itself, and it has no delete operation.
- Reading bare `.worktrees` returns a pointer to the git `worktree-list` operation. `list-content` and `search-text` skip hidden folders, so address a worktree explicitly as `.worktrees/<slug>/<path>`.
- In a session registered on a worktree project path, `.worktrees/...` paths are refused; use plain project-relative paths there.

A `project_dir` inside a worktree (`<repo>/.worktrees/<slug>`, or a folder below it), passed to a server registered on the main checkout, works in that worktree and never in the main checkout:

- `path` is relative to that `project_dir`, and `list-content` and `search-text` show paths relative to it. `project_dir=<repo>/.worktrees/feat-foo` with `path=lib/x.dart` is the same file as `project_dir=<repo>` with `path=.worktrees/feat-foo/lib/x.dart`.
- The allowed paths are those of the registered project, mapped into the worktree. The worktree's own `jhsware_code.yaml` is not read.
- `.worktrees/...` paths are refused, as in a session registered on a worktree.
- Refused, with nothing read or changed: a `.worktrees/<slug>` that is not an existing git worktree directly under the repository's `.worktrees/`, a folder that does not exist in the worktree, a hidden folder, and any worktree path on a `--read-only` server.

### 2. Git MCP (`packages/git/bin/git_mcp.dart`)
Package `jhsware_code_git`, tool `git`. Git version control operations with SSH/GPG signing support:
- `status` - Show working tree status
- `branch-create` - Create a new branch
- `branch-list` - List all branches
- `branch-switch` - Switch to a branch
- `merge` - Merge a branch into the current branch; the result names it (`Merged <branch> into <current>`)
- `add` - Stage files for commit (`files`, or `all=true` for all changes)
- `unstage` - Unstage files and keep the working tree changes (`files`, or `all=true` / `files: ["."]` for all staged files in the allowed paths)
- `commit` - Commit staged changes (supports SSH and GPG signing)
- `stash` - Stash current changes
- `stash-list` - List all stashes
- `stash-apply` - Apply a stash
- `stash-pop` - Apply and remove a stash
- `tag-create` - Create a new tag
- `tag-list` - List all tags
- `remote-list` - List remotes with their fetch/push URLs
- `worktree-list` - List worktrees with branch, short HEAD and `main` / `locked` / `prunable` / `dirty` flags
- `worktree-create` - Create (or reuse) the worktree for `branch` at `<repo>/.worktrees/<branch-slug>`; a new branch starts at `from` (default: HEAD)
- `worktree-merge` - Merge the worktree `branch` into the branch checked out in the main checkout (`into`, default: that branch), in two phases; `abort=true` aborts a conflicted sync
- `worktree-remove` - Remove the clean worktree for `branch`; `delete_branch=true` also deletes the branch if it is fully merged
- `log` - Show commit history
- `diff` - Show changes
- `signing-status` - Check SSH/GPG signing configuration

`unstage` changes only the index (`git restore --staged`). In a repository without commits it uses `git rm --cached` without `-f`, so git refuses when the staged content differs from the working tree.

#### Working in a git worktree

A worktree lets an agent work on a branch without switching the main checkout. Worktrees live at `<repo>/.worktrees/<branch-slug>`. The slug replaces characters outside `A-Z a-z 0-9 . _ -` with `-` (`feat/foo` → `.worktrees/feat-foo`). `.worktrees/` is added to the repository's shared `info/exclude`, so it never shows up as untracked.

Pass `worktree=<branch>` to `status`, `add`, `unstage`, `commit`, `diff`, `log`, `merge`, `stash`, `stash-apply`, `stash-pop` or `tag-create` to run them inside that branch's worktree. `merge branch=<other> worktree=<branch>` merges `<other>` into the worktree's branch. The worktree gets exactly the allowed paths of the registered project, and responses start with `[worktree <branch>: .worktrees/<slug>]`.

A `project_dir` inside a worktree (`<repo>/.worktrees/<slug>[/<project>]`), passed to a session registered on the main checkout, means the same thing: every operation runs in that worktree, never in the main checkout, and the response starts with the same line. In that case:

- `branch-create` and `branch-switch` are refused: they would change the branch the worktree was created for. Use `worktree-create` to start a new branch.
- A `worktree=` that names another worktree is refused.
- A path whose `.worktrees/<slug>` is not a registered worktree, has a detached HEAD, or has another branch checked out than the one the folder is named for, is refused. Nothing falls back to the main checkout.

Workflow:

1. **Create**: `worktree-list` first. Reuse the worktree if one exists for the branch. Otherwise run `worktree-create branch=<branch>` (optionally `from=<ref>` for a new branch). Calling it again for the same branch returns the existing worktree.
2. **Edit**: use the filesystem tool with `.worktrees/<slug>/<path>`, where `<path>` is the same project-relative path as in the main checkout (see the Filesystem MCP section).
3. **Test**: `dart-runner` / `flutter-runner` with `working_dir=.worktrees/<slug>` (or `.worktrees/<slug>/<sub-dir>`) and `project_dir` on the main checkout. In a fresh worktree, run `pub-get` with that `working_dir` first.
4. **Commit**: `add` and `commit` with `worktree=<branch>`.
5. **Merge**: `worktree-merge branch=<branch>`.
   - *Phase A (sync, in the worktree)*: if the base has commits that the branch lacks, the base is merged into the branch inside the worktree. Conflicts stay in the worktree, and the call lists the conflicted files as `.worktrees/<slug>/<file>`. Resolve them with the filesystem tool, run `add` and `commit` with `worktree=<branch>`, and call `worktree-merge` again. Or call `worktree-merge branch=<branch> abort=true` to abort that sync merge.
   - *Phase B (land, in the main checkout)*: `git merge --no-ff <branch>`. After phase A the branch contains the base, so this cannot conflict. If it fails anyway, the merge in the main checkout is aborted.
6. **Remove**: `worktree-remove branch=<branch>`, optionally with `delete_branch=true`. The worktree and branch are kept after a merge until you remove them.

Guard rails:

- No force options. `worktree-remove` runs `git worktree remove` without `--force` and deletes the branch only with `git branch -d`, never `-D`. An unmerged branch is kept and the result says so.
- The main checkout is never switched to another branch. `into` must be the branch checked out there. `worktree-merge` refuses when the main checkout has a detached HEAD, a merge or rebase in progress, or uncommitted changes to tracked files.
- `worktree-merge` refuses when the worktree has uncommitted changes (untracked files included) or a merge or rebase in progress (for example an unresolved sync; the error lists the conflicted files and next steps). It does nothing when the branch has no new non-merge commits.
- `worktree-remove` refuses the main worktree, a worktree outside `.worktrees/`, a locked worktree, a worktree with uncommitted changes (untracked files included; ignored files do not count), a worktree with a merge or rebase in progress, and the worktree that the call's `project_dir` lies in (a session registered there, or a worktree path passed as `project_dir`). A registered worktree whose folder is gone is pruned.
- Config parity at create: the project's `jhsware_code.yaml` / `jhsware-code.yaml` is copied into the worktree's project folder and compared byte by byte. If they differ, or the copy fails, a newly created worktree is rolled back (fail closed). `.fvm` is linked from the original project. The copied config and the `.fvm` link are hidden through anchored entries in the shared `info/exclude`. Side effect: an untracked config file at the same path in the main checkout is hidden from `git status` too.
- `worktree-create` never deletes an existing path. A path that exists but is not the worktree for that branch is reported, not replaced.

Runners: call `dart-runner` / `flutter-runner` with `project_dir` on the main checkout and `working_dir=.worktrees/<slug>[/<sub-dir>]` (see the Flutter Runner MCP section). A session registered directly on a worktree path (`--project-dir=<repo>/.worktrees/<slug>[/<project>]`) also works. In such a session, paths are plain project-relative paths: the filesystem tool and the runners refuse `.worktrees/...` paths, and the git tool refuses `worktree=`.

#### Monorepo support

The Git MCP auto-detects the enclosing git repository by walking upward from the `--project-dir` until a `.git` entry is found. This means you can point `--project-dir` at any sub-directory of a monorepo and git operations work transparently — no configuration is required.

Path-based access control (the `git:` list in `jhsware_code.yaml`) stays anchored at the project directory. Even though git runs from the parent repo root, you can only stage and commit files inside your project's allowed paths.

If no `.git` is found all the way up to the filesystem root, the server returns a clear error: `No git repository found. Searched for a .git directory starting at "<projectDir>" and walking up to the filesystem root without success. Run "git init" here or in a parent directory.`


### 3. Planner MCP (`packages/planner/bin/planner_mcp.dart`)
Package `jhsware_code_planner`, tool `planner`. Task and step management for AI-assisted development. The planner is a **client**
that proxies every operation to a running **planner_server** over HTTPS — it
requires a server URL and a service token (or mTLS client cert) and keeps no local
database (see [Planner server connection](#planner-server-connection)). Operations:
- Projects: `list-projects`, `create-project` (neither needs `project_dir`)
- Task operations: `add-task`, `show-task`, `update-task`, `list-tasks`
- Step operations: `add-step`, `show-step`, `update-step`
- Memory: `show-task-memory`, `update-task-memory`
- Backlog items: `add-item`, `show-item`, `update-item`, `list-items`
- Slates: `add-slate`, `show-slate`, `update-slate`, `list-slates`
- Timeline: `log-commit`, `log-merge`, `get-timeline`, `get-audit-trail`
- Parent task pattern with sub-task references

`create-project` refuses a `local_path` inside `.worktrees/<slug>`; in a worktree session use the main checkout's `project_dir`.

### 4. Code Index MCP (`packages/code_index/bin/code_index_mcp.dart`)
Package `jhsware_code_code_index`, tool `code-index`. Layered code indexing for token-efficient codebase exploration. Maintains a persistent SQLite index with five information layers (metadata → short summary → symbols → per-symbol descriptions → public API). Uses `package:analyzer` for Dart files; delegates to Haiku for LLM-generated summaries. Stale detection on every read via XXH3 hashing.
- `auto-scan` - Scan project tree and produce an indexing plan
- `auto-index` - Layer-aware indexing of a file
- `get-file` / `get-files` - Retrieve layered file data (selectable layers 0–4)
- `search` - Full-text search across names, descriptions, exports, and external symbols
- `usages` - Search external symbol usages by symbol, module, or dot-path
- `dependents` / `dependencies` - Import graph queries
- `search-annotations` - Search TODO/FIXME/HACK/NOTE/DEPRECATED annotations
- `overview` - Compact listing of all indexed files
- `stats` - Aggregate index statistics
- `diff` - Report changed/added/deleted files
- `is-allowed` - Check if a path is within allowed paths
- `prune-stores` - Report/remove orphaned stores under the data root
### 5. Dart Runner MCP (`packages/dart_runner/bin/dart_runner_mcp.dart`)
Package `jhsware_code_dart_runner`, tool `dart-runner`. Run Dart programs with polling for long-running processes:
- `analyze` - Run `dart analyze`
- `test` - Run `dart test` (`reporter`, see below)
- `run` - Run `dart run`
- `format` - Run `dart format`
- `pub-get` - Run `dart pub get`
- `get_output` - Poll for process output
- `list_sessions` - List active sessions
- `cancel` - Cancel a running session

### 6. Flutter Runner MCP (`packages/flutter_runner/bin/flutter_runner_mcp.dart`)
Package `jhsware_code_flutter_runner`, tool `flutter-runner`. Run Flutter programs via FVM with polling:
- `analyze` - Run `fvm flutter analyze`
- `test` - Run `fvm flutter test` (`reporter`, see below)
- `run` - Run `fvm flutter run`
- `build` - Run `fvm flutter build`
- `get_output` - Poll for process output
- `list_sessions` - List active sessions
- `cancel` - Cancel a running session

Both runners take `reporter` for `test`: `silent` (the default: no test results, only the exit code), `failures-only` (each failing test with its error and stack trace, nothing for passing tests; use it to see why tests failed without running them again), `expanded` (a line for every test) or `json` (machine-readable events). Any other value is refused. Flutter 3.19.5 and older accept only `expanded` and `json` of these.

Both runners can run inside a git worktree from a session on the main checkout (see [Working in a git worktree](#working-in-a-git-worktree)):

- `working_dir=.worktrees/<slug>` (or `.worktrees/<slug>/<sub-dir>`) runs the command inside the worktree. `<sub-dir>` is the same project-relative path as in the main checkout. The path rules are the same as for the filesystem tool: only an existing worktree, no hidden segments or `..` after the slug, and refused when `project_dir` is itself a worktree. The runners never create or remove worktrees.
- In a fresh worktree, run `pub-get` with the same `working_dir` first. Until then the package-resolving operations are refused.
- Keep `project_dir` on the main checkout. When only the main checkout is registered, a worktree path passed as `project_dir` is refused with the equivalent `working_dir` call, because the command would otherwise run on the main checkout's files.
- Toolchain selection (`shell.nix` / `flake.nix`, `.fvm`) uses the registered project dir. A branch that changes the toolchain pin still runs with the main checkout's toolchain.


### 7. Fetch MCP (`packages/fetch/bin/fetch_mcp.dart`)
Package `jhsware_code_fetch`, tools `fetch`, `fetch-links`, `fetch-and-transform`. URL fetching with HTML to Markdown conversion:
- `fetch` - Fetch URL content with optional Markdown conversion
- `fetch-links` - Extract links from a URL
- `fetch-and-transform` - Fetch and convert HTML content

**Private GitHub repositories.** When the env var `GITHUB_BROKER_SOCK` is set (by sysops_server for agent sessions), it holds the path of the unix socket of a credential broker of the host. The fetch server then sends GitHub URLs to the broker first:

- Only `https` URLs of exactly `github.com`, `www.github.com`, `raw.githubusercontent.com` or `api.github.com` go to the broker (protocol v1: `POST /v1/fetch` with `{"url": "..."}` over the socket).
- The broker answers `handled: false` (the URL is fetched directly, without credentials), the GitHub content (used as the page; no robots.txt check, no other request), or an error (shown to the model; no direct fetch).
- When the broker cannot be reached or gives an invalid answer, the URL is fetched directly; a 401, 403 or 404 then says that GitHub credentials of the host were not available.

The fetch server never receives or stores a token: the broker makes the GitHub request and adds the token itself, and the socket path is never logged or shown to the model. Without `GITHUB_BROKER_SOCK` nothing changes. The `fetch-and-transform` URL operations refuse a scheme other than `http` or `https`, as `fetch` does.

### 8. Apple Mail MCP (`packages/apple_mail_mcp/bin/apple_mail_mcp.dart`)
Package `jhsware_code_apple_mail`, tool `apple-mail`. Read-only Apple Mail operations for listing, searching, and exporting emails (macOS only).

### 9. Architect MCP (`packages/architect/bin/architect_mcp.dart`)
Package `jhsware_code_architect`, tool `architect`, binary `jhsware-code-architect`, server key `jhsware_code_architect` (tool id `mcp__jhsware_code_architect__architect`). A **client** of an **architect_server**: it reads what is published about a project and sends messages to the architect's inbox, and can change nothing in Architect (see [Architect server connection](#architect-server-connection) and [packages/architect/README.md](packages/architect/README.md)). Operations:
- Read: `get-brief`, `get-project`, `list-documents`, `get-document`, `list-targets`, `get-target`
- Write one thing: `send-message`; then `message-status`
- `list-projects` (no `project_dir` needed)

The project is sent to the server as its folder (`?dir=`); a git worktree path resolves to the main checkout.

## CLI Arguments

All MCP servers share a common CLI argument format:

```bash
dart run packages/<package-dir>/bin/<tool>_mcp.dart \
  --project-dir=/path/to/project1 \
  --project-dir=/path/to/project2 \
  --planner-data-root=/path/to/data \
  --prompts-file=/path/to/prompts.yaml
```

### Common Arguments
- `--project-dir=PATH` - Path to a project directory (required, can be repeated for multi-project sessions)
- `--planner-data-root=PATH` - Root directory for the code-index data (required for code_index)
- `--prompts-file=PATH` - Path to prompts YAML file (optional)
- `--help, -h` - Show help message
- `--read-only` (filesystem, git) and `--operations=<list>` (dart-runner, flutter-runner) - see below

### Read-only and restricted modes (`--read-only`, `--operations`)

Both flags are off by default; without them every tool behaves as before. They make "this agent cannot change code" a property of the tool rather than a line in a prompt: a tool started this way does not list, and cannot run, any other operation. architect_server starts its agents' code tools this way (`--read-only --project-dir=<the project's folder in Architect's own worktree>`; the runners with `--operations=pub-get,analyze,test`) and checks each tool's `operation` enum through `tools/list` before using it.

**`jhsware-code-filesystem --read-only`**

- Registers only `list-content`, `read-file`, `read-files` and `search-text`. The description and schema name nothing else, and any other operation is refused.
- Dot-paths are readable (`.github/workflows/ci.yml`, `.gitlab-ci.yml`, a committed `.env`), except `.git` and `.worktrees` at any depth. There is no `.worktrees/<slug>/...` addressing, and a `project_dir` inside `.worktrees/<slug>` is refused when the server was started on the main checkout: the server reads only the folder it was started on.
- Every path is resolved on disk, symbolic links included. A path whose real location is outside the project folder or the allowed paths of `jhsware_code.yaml`, one that resolves into `.git` or `.worktrees`, and a broken link are refused ("links outside the project are not followed"). `list-content` lists links without descending into them (`<path> -- type: link (not followed: ...)` for one that leads out); `search-text` drops matches reached through a link out, and passes its `pattern` to grep with `-e`, so a pattern is never read as an option.

**`jhsware-code-git --read-only`**

- Registers only `status`, `branch-list`, `stash-list`, `tag-list`, `remote-list`, `worktree-list`, `log`, `diff` and `signing-status`. There is no `worktree=` argument: the server reads only the folder it was started on. For the same reason a `project_dir` inside `.worktrees/<slug>` is refused when the server was started on the main checkout. A `diff` `target` that starts with `-` is refused, since it would be an option such as `--output=<file>` or `--ext-diff`.
- Every git command the server runs gets `-c core.hooksPath=/dev/null -c core.fsmonitor=false --no-optional-locks`, with `GIT_LFS_SKIP_SMUDGE=1` and `GIT_OPTIONAL_LOCKS=0` in its environment; `diff` and `log` also get `--no-ext-diff --no-textconv`. Repository hooks, an fsmonitor, and an external diff driver or text conversion that a committed `.gitattributes` selects therefore never run, LFS files stay pointers, and `status` does not rewrite the index. Clean/smudge filters defined in the developer's own git configuration still apply. (`git diff` may still refresh a stale index entry, as git honours optional locks only in `status`; with hooks off this runs nothing.)

**`jhsware-code-dart-runner` / `jhsware-code-flutter-runner --operations=<list>`**

- Registers only the listed operations, and always `get_output`, `list_sessions` and `cancel` beside them, because `analyze` and `test` answer with a `session_id` whose output is read with `get_output`. Any other operation is refused. `--operations a,b` works too, and a repeated flag adds to the list.
- An unknown name exits with code 1 and prints it and the valid operations on stderr.
- Architect passes `--operations=pub-get,analyze,test`, because a freshly checked-out worktree has no resolved dependencies. `pub-overrides` is not in that list: in Architect's worktree, path dependencies outside the repository do not resolve, by design (architect_server `docs/design/integrations.md` §2.6).

`code-index` needs no flag. `--help` of each tool documents its flag.


### Database Path Inference
The code-index database path is automatically inferred from `--planner-data-root`:
- Code Index: `[planner-data-root]/projects/[project-dir-name]/db/code_index.db`

### Planner server connection

The `planner` server is a thin client for a separate **planner_server** and keeps
no local database. Point it at the server and authenticate with a service token
(or an mTLS client certificate):

- `--server-url=URL` - planner_server base URL (default `https://localhost:9444`)
- `--token=TOKEN` - service (bearer) token used to authenticate the MCP
- `--ca-cert=PATH` - pin the planner_server CA certificate (recommended in prod)
- `--client-cert=PATH` / `--client-key=PATH` - mTLS client certificate + key
- `--insecure` - skip TLS verification (development only)

Each flag has an env-var fallback: `PLANNER_SERVER_URL`, `PLANNER_SERVER_TOKEN`,
`PLANNER_SERVER_CA_CERT`, `PLANNER_SERVER_CLIENT_CERT`, `PLANNER_SERVER_CLIENT_KEY`,
`PLANNER_SERVER_INSECURE`.

Issue a service token on the planner_server host (printed once):

```bash
planner_server token issue --name <label> --kind mcp [--owner you@example.com]
```

### Architect server connection

The `architect` server is a client for an **architect_server** (`/ext/v1`).
It starts without a token too, and then answers every operation with one
"not configured" line, so a missing Architect never stops a session.

- `--server-url=URL` - architect_server base URL (default `https://localhost:9470`)
- `--token=TOKEN` - `mcp` token; prefer the environment (`env` of the MCP config)
- `--ca-cert=PATH` - trust this CA (default `~/.architect/public/ca.crt` when it exists)
- `--insecure` - skip TLS verification (development only)

Environment fallbacks: `ARCHITECT_SERVER_URL`, `ARCHITECT_SERVER_TOKEN`,
`ARCHITECT_SERVER_CA_CERT`, `ARCHITECT_SERVER_INSECURE=true`. Unlike the other
servers, **any unknown argument is an error**. Issue a token on the
architect_server host (printed once):

```bash
architect_server token issue --name "claude-code on <host>" --owner <email>
```

### Project Configuration
Each project directory can contain a `jhsware_code.yaml` configuration file that specifies allowed paths per tool:

```yaml
filesystem:
  - packages
  - test
  - README.md
  - pubspec.yaml
git:
  - .
code-index:
  - packages
```

Each key is an MCP tool name and its value is a flat list of paths, relative to the project directory. A tool that is not listed gets full project access; a tool listed with no paths gets no access.

Backwards compatibility:

- The legacy file name `jhsware-code.yaml` is still accepted. If both files exist, `jhsware_code.yaml` wins.
- Hyphen and underscore spellings of a key are interchangeable: `code_index:` matches the `code-index` tool and the other way around. Existing config files keep working without changes.

### Tool Parameter: project_dir
All tool operations require a `project_dir` parameter that must match one of the registered `--project-dir` values. This enables multi-project sessions where each tool invocation specifies which project it operates on.

## Installation

```bash
# Clone the repository
git clone https://github.com/jhsware/dart_dev_mcp.git jhsware_code
cd jhsware_code

# Get dependencies for the workspace
dart pub get
```

## Usage with Claude Desktop

Use the `claude.sh` script to launch Claude with the MCP servers. The servers are
registered under `jhsware_code_<tool>` keys (e.g. `jhsware_code_filesystem`) and
expose simple tool names (`filesystem`, `git`, `dart-runner`, ...). The `planner`
server is a client for a separate **planner_server**, so it needs the server URL
and a service token — pass them as flags or via environment variables:

```bash
export PLANNER_SERVER_TOKEN=...     # issued on the planner_server host

./claude.sh all \
  --project-dir=/path/to/project \
  --planner-data-root=/path/to/data \
  --server-url=https://localhost:9444
```

`--planner-data-root` is for the code-index server; the planner server reads
`--server-url` / `--planner-token` (or `PLANNER_SERVER_URL` / `PLANNER_SERVER_TOKEN`).
Run `./claude.sh --help` for CA-pinning and mTLS options.

The `architect` server has its own options, since `--server-url` and
`--ca-cert` are Planner's. Its token goes only into the server's `env` block,
and `claude.sh` redacts it when it prints the config:

```bash
export ARCHITECT_SERVER_TOKEN=...   # architect_server token issue ...

./claude.sh architect,fs \
  --project-dir=/path/to/project \
  --architect-server-url=https://localhost:9470 \
  --architect-ca-cert="$HOME/.architect/public/ca.crt"
```

`--architect-token=` works too, as do `ARCHITECT_SERVER_URL` and
`ARCHITECT_SERVER_CA_CERT`. Without a token, `claude.sh` warns, and the tool
answers every operation with "not configured".

## Building binaries

`./build.sh build` compiles every server to `bin/` as `jhsware-code-<tool>`
(for example `jhsware-code-filesystem`, `jhsware-code-git`,
`jhsware-code-dart-runner`). `./build.sh release-macos` signs and packages them
into `bin/jhsware-code-installer.pkg` installing to `/usr/local/bin`.

## Security

The file system and git MCP servers only allow access to paths specified in each project's `jhsware_code.yaml` (or legacy `jhsware-code.yaml`) configuration file. This prevents unauthorized access to sensitive files.

All tool invocations require a valid `project_dir` parameter that must match a registered project directory, providing isolation between projects in multi-project sessions.
For agents that must not change code, start the tools with `--read-only` (filesystem, git) and `--operations=<list>` (runners); see [Read-only and restricted modes](#read-only-and-restricted-modes---read-only---operations).


## Development

```bash
# Run tests for a package
dart test packages/planner
dart test packages/filesystem

# Analyze code
dart analyze packages/shared_libs
dart analyze packages/planner

# Format code
dart format packages/
```

## License

MIT
