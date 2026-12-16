import 'package:mcp_dart/mcp_dart.dart';

// Definition of the `architect` MCP tool: description, input schema,
// operations and the arguments each operation accepts
// (external-architect-mcp §4, §5). The operation names and the description
// are a contract with the jhsware-code skills (integrations §6): change them
// only with a version bump of `/ext`.

/// Name of the tool; its id in Claude Code is
/// `mcp__jhsware_code_architect__architect`.
const architectToolName = 'architect';

/// Description of the `architect` tool, after external-architect-mcp §4.
/// The last paragraph says when to write (decision O-D7) and when to
/// draft (O-D9).
const architectToolDescription =
    '''Read what Architect holds about this project and what it is held to, send a
message to the architect, and draft a new guideline or pattern for a person to
review. Nothing else is changed.

Start with get-brief. It lists the guidelines, patterns and targets that reach
this project, each with a one-line summary. Read one in full with get-document.

Operations:
- get-brief: what an agent working here is told. Optional: depth (full), lang, fw
- get-document: the text of one guideline or pattern. Requires: document (e.g. G-02)
- list-documents: guidelines and patterns that reach this project. Optional: kind, tag, all
- list-targets: targets that reach this project, and whether it meets each
- get-target: one target. Requires: target (e.g. T-01)
- get-project: where this project sits. Optional: project
- send-message: tell the architect something does not fit. Requires: category
  (question|conflict|gap|correction|proposal), subject, body. Optional: refs
- draft-document: propose a new guideline or pattern as a draft for a person to
  review. Requires: kind (guideline|pattern), title, body. Optional: summary,
  and for a pattern its langs and fws
- message-status: what became of a message. Requires: message
- list-projects: the project directories this tool serves

Send a message when a rule cannot be followed here, when two rules contradict,
when you meet the same problem again with no pattern for it, or when the map or
a document is wrong. Say what you saw and where. Do not send progress reports.
Draft a pattern or guideline when you found a reusable solution or a rule worth
keeping that the library lacks, not for notes on your task. You never publish
it, and get-document does not serve it until a person has.''';

/// The ten operations, in the order of the description.
const architectOperations = [
  'get-brief',
  'get-document',
  'list-documents',
  'list-targets',
  'get-target',
  'get-project',
  'send-message',
  'draft-document',
  'message-status',
  'list-projects',
];

/// The message categories (inbox.md §3).
const architectMessageCategories = [
  'question',
  'conflict',
  'gap',
  'correction',
  'proposal',
];

/// What `draft-document` drafts (O-D9).
const architectDocumentKinds = ['guideline', 'pattern'];

const _common = {'project_dir', 'operation'};
const _paging = {'start_at', 'limit'};

/// The arguments each operation accepts; anything else is refused with
/// `checkUnknownArgs` (as in `packages/git`). `list-projects` does not need
/// `project_dir` and ignores it, since agents pass it out of habit.
final architectAllowedArgsByOperation = <String, Set<String>>{
  'get-brief': {..._common, 'depth', 'lang', 'fw'},
  'get-project': {..._common, 'project'},
  'list-documents': {..._common, 'kind', 'tag', 'all', ..._paging},
  'get-document': {..._common, 'document'},
  'list-targets': {..._common, ..._paging},
  'get-target': {..._common, 'target'},
  'send-message': {..._common, 'category', 'subject', 'body', 'refs'},
  'draft-document': {
    ..._common,
    'kind',
    'title',
    'summary',
    'body',
    'langs',
    'fws',
  },
  'message-status': {..._common, 'message'},
  'list-projects': _common,
};

/// Input schema of the `architect` tool.
final architectToolInputSchema = ToolInputSchema(
  properties: {
    'operation': JsonSchema.string(
      description: 'The operation to perform',
      enumValues: architectOperations,
    ),
    'project_dir': JsonSchema.string(
      description:
          'The project directory you are working in. Must match one of the '
          'registered --project-dir values (a git worktree of it is '
          'accepted). Required for every operation except list-projects.',
    ),
    'depth': JsonSchema.string(
      description:
          'get-brief: "full" appends the texts of the listed documents.',
      enumValues: ['full'],
    ),
    'lang': JsonSchema.string(
      description: 'get-brief: only rules for this language (e.g. dart).',
    ),
    'fw': JsonSchema.string(
      description: 'get-brief: only rules for this framework (e.g. flutter).',
    ),
    'project': JsonSchema.string(
      description: "get-project: another project's id (default: this one).",
    ),
    'kind': JsonSchema.string(
      description:
          'list-documents: only guidelines or only patterns. '
          'draft-document: what to draft.',
      enumValues: architectDocumentKinds,
    ),
    'tag': JsonSchema.string(description: 'list-documents: only this tag.'),
    'all': JsonSchema.boolean(
      description:
          'list-documents: the whole published library, not only what '
          'reaches this project.',
    ),
    'start_at': JsonSchema.integer(
      description: 'Lists: zero-based offset (see "More: start_at=").',
    ),
    'limit': JsonSchema.integer(
      description: 'Lists: items per page (default 30, at most 100).',
    ),
    'document': JsonSchema.string(
      description: 'get-document: a code (e.g. G-02) or an id.',
    ),
    'target': JsonSchema.string(
      description: 'get-target: a code (e.g. T-01) or an id.',
    ),
    'category': JsonSchema.string(
      description: 'send-message: what kind of message this is.',
      enumValues: architectMessageCategories,
    ),
    'subject': JsonSchema.string(
      description: 'send-message: one line, at most 160 characters.',
    ),
    'title': JsonSchema.string(
      description: "draft-document: one line, the document's title.",
    ),
    'summary': JsonSchema.string(
      description:
          'draft-document: optional one-line summary, at most 160 characters.',
    ),
    'body': JsonSchema.string(
      description:
          'send-message: Markdown, at most 8 KiB. What you saw, where '
          '(files, lines), and what you suggest. draft-document: the '
          "document's text, Markdown, at most 64 KiB. Never a credential.",
    ),
    'langs': JsonSchema.array(
      items: JsonSchema.string(),
      description:
          'draft-document: the languages a pattern is for, e.g. ["Dart"]. '
          'Leave out when it holds for any; not for a guideline.',
    ),
    'fws': JsonSchema.array(
      items: JsonSchema.string(),
      description:
          'draft-document: the frameworks a pattern is for, e.g. '
          '["Flutter"]. Leave out when it holds for any; not for a guideline.',
    ),
    'refs': JsonSchema.array(
      items: JsonSchema.string(),
      description:
          'send-message: codes of the documents and targets the message is '
          'about, e.g. ["G-02", "T-01"].',
    ),
    'message': JsonSchema.string(
      description: 'message-status: the code (e.g. M-012) or id of a message.',
    ),
  },
  required: ['operation'],
);
