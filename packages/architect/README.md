# jhsware_code_architect

The Architect MCP server (tool name: `architect`, binary
`jhsware-code-architect`, server key `jhsware_code_architect`, tool id
`mcp__jhsware_code_architect__architect`). It gives a coding agent three
things, over HTTPS to an **architect_server** (`/ext/v1`):

- **Read** what is published: the project's brief, the guidelines and
  patterns that reach it, the targets a person has activated, and the
  project's place on the map.
- **Send a message** to the architect's inbox, and ask later what became of it.
- **Draft a new guideline or pattern** (`draft-document`) when the agent found
  a reusable solution or a rule worth keeping. A person reviews it and
  publishes, edits or deletes it in the Architect app.

That draft is the only change it can make: it never publishes, never edits an
existing document, and does not read reviews. Its token is of kind `mcp`,
which the server lets reach `/ext/*` only.

The design, and the contract with architect_server, is in the architect_server
repository: `docs/architecture/external-architect-mcp.md`.
## Usage

```bash
export ARCHITECT_SERVER_TOKEN=...     # issued on the architect_server host
dart run packages/architect/bin/architect_mcp.dart \
  --project-dir=/path/to/project \
  --server-url=https://localhost:9470 \
  --ca-cert=/path/to/ca.crt
```

| Flag | Environment | Default |
|---|---|---|
| `--project-dir=` (repeatable, required, must exist) | — | — |
| `--server-url=` | `ARCHITECT_SERVER_URL` | `https://localhost:9470` |
| `--token=` | `ARCHITECT_SERVER_TOKEN` | none |
| `--ca-cert=` | `ARCHITECT_SERVER_CA_CERT` | `~/.architect/public/ca.crt` when that file exists |
| `--insecure` | `ARCHITECT_SERVER_INSECURE=true` | off (development only) |

- Only the `--flag=value` form is accepted. **Any other argument is an
  error**, so a mistyped `--server-url` never falls back to localhost.
- Put the token in the environment (`env` of the MCP config), not on the
  command line. `claude.sh` does so and redacts it when it prints the config.
- **Without a token** the server still starts, and every operation (except
  `list-projects`) answers
  `Error: architect is not configured (set ARCHITECT_SERVER_URL and ARCHITECT_SERVER_TOKEN).`
  A missing Architect must not stop a coding session.

Issue a token on the architect_server host (printed once; the name is what
the architect sees as the sender of a message):

```bash
architect_server token issue --name "claude-code on <host>" --owner <email>
```

From another machine, the server's certificate must name the host the agent
connects to (`architect_server cert server --san <host>`), and the agent is
given the server's `public/ca.crt`.

## Operations

`project_dir` is required for every operation except `list-projects`. A path
inside a git worktree (`<repo>/.worktrees/<slug>`) resolves to the main
checkout, which is the folder sent to the server as `?dir=`.

| Operation | Arguments | Returns | Server route |
|---|---|---|---|
| `get-brief` | `depth?` (`full`), `lang?`, `fw?` | What an agent working here is told | `GET /ext/v1/projects/-/brief?dir=` |
| `get-project` | `project?` (another project's id) | Kind, classes, ecosystems, purpose, depends on, depended on by | `GET /ext/v1/projects/-?dir=` or `/ext/v1/projects/{id}` |
| `list-documents` | `kind?`, `tag?`, `all?`, `start_at?`, `limit?` | Published guidelines and patterns that reach this project (`all: true`: the whole library) | `GET /ext/v1/documents?dir=` |
| `get-document` | `document` (code or id) | The published text | `GET /ext/v1/documents/{d}` |
| `list-targets` | `start_at?`, `limit?` | Active targets reaching this project and its state in each | `GET /ext/v1/projects/-/targets?dir=` |
| `get-target` | `target` (code or id) | Title, why, what it references | `GET /ext/v1/targets/{t}` |
| `send-message` | `category`, `subject`, `body`, `refs?` | The message's code | `POST /ext/v1/messages` |
| `draft-document` | `kind` (`guideline`\|`pattern`), `title`, `body`, `summary?`, and for a pattern `langs?`, `fws?` | The draft's id and revision letter | `POST /ext/v1/documents` |
| `message-status` | `message` (code or id) | Status, resolution, note, what it was handed to | `GET /ext/v1/messages/{id}` |
| `list-projects` | — | The registered project directories (answered locally) | — |

Results are text: `Project dir: <dir>`, a blank line, then the answer. The
brief and documents are passed through unchanged; lists are one line per
item and end with `More: start_at=<n>` when there is more (default 30 per
page, at most 100). Errors are one line, `Error: <message>`.

Reads make two attempts on a connection error; the writes make one:
`send-message` (the server answers a resend within a day with the earlier
message's code) and `draft-document` (a second attempt could leave a second
draft).

`draft-document` sends the main checkout as `dir`, which only tells the
architect where the agent was working. The draft has no code until a person
publishes it, so `get-document` answers "not published" for its id until then.
It needs an architect_server that serves `POST /ext/v1/documents`; an older
one answers with the "too old" error.

## Tests

```bash
cd packages/architect && dart test
```

Config parsing, every operation and every error against an in-process fake
server, and one end-to-end run over stdio.
