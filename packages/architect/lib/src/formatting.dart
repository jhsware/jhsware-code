// Text forms of the JSON answers of `/ext/v1` (external-architect-mcp §5).
// The brief and documents are text already and are not touched here.
// Lists are one line per item and end with `More: start_at=<n>` when the
// paging envelope (rest-api §1) says there is more.

/// `GET /ext/v1/projects/{p}`: `{id, name, kind, classes, ecosystems,
/// purpose, depends_on, depended_on_by}`.
String formatProject(Map<String, dynamic> project) {
  final id = _text(project['id']);
  final name = _text(project['name']);
  return [
    name.isEmpty || name == id ? id : '$name ($id)',
    'Kind: ${_orNotSet(project['kind'])}',
    'Classes: ${_list(project['classes'])}',
    'Ecosystems: ${_list(project['ecosystems'])}',
    'Purpose: ${_orNotSet(project['purpose'])}',
    'Depends on: ${_list(project['depends_on'])}',
    'Depended on by: ${_list(project['depended_on_by'])}',
  ].join('\n');
}

/// `GET /ext/v1/documents`: one line per document,
/// `G-01  guideline  <title> — <summary>  [<langs, fws>]`.
String formatDocuments(Map<String, dynamic> envelope) {
  final rows = _rows(envelope['documents']);
  final lines = [
    for (final row in rows)
      [
        '${_line(row['code'])}  ${_line(row['kind'])}  ${_line(row['title'])}',
        if (_line(row['summary']) case final s when s.isNotEmpty) ' — $s',
        if ([..._strings(row['langs']), ..._strings(row['fws'])]
            case final scope when scope.isNotEmpty)
          '  [${scope.join(', ')}]',
      ].join(),
  ];
  if (lines.isEmpty) lines.add('No published guideline or pattern found.');
  return _withMore(lines, envelope, rows.length);
}

/// `GET /ext/v1/projects/{p}/targets`: one line per active target,
/// `T-01  <state>  <title>`.
String formatTargets(Map<String, dynamic> envelope) {
  final rows = _rows(envelope['targets']);
  final lines = [
    for (final row in rows)
      '${_line(row['code'])}  ${_targetState(row['state'])}  '
          '${_line(row['title'])}',
  ];
  if (lines.isEmpty) lines.add('No active target reaches this project.');
  return _withMore(lines, envelope, rows.length);
}

/// `GET /ext/v1/targets/{t}`: `{code, title, why, why_pending, refs}`.
String formatTarget(Map<String, dynamic> target) {
  final why = _text(target['why']);
  final refs = _rows(target['refs']);
  return [
    '${_line(target['code'])}  ${_line(target['title'])}',
    target['why_pending'] == true || why.isEmpty
        ? 'Why: not yet written by the architect.'
        : 'Why: $why',
    if (refs.isEmpty) 'References: none',
    if (refs.isNotEmpty) 'References:',
    for (final ref in refs)
      '  ${_line(ref['code'])}  ${_line(ref['kind'])}  ${_line(ref['title'])}',
  ].join('\n');
}

/// `POST /ext/v1/messages`: `{id, code}`, for a new message and a resend.
String formatSent(Map<String, dynamic> answer) =>
    'Sent as ${_text(answer['code']).isEmpty ? _text(answer['id']) : _text(answer['code'])}.';

/// `POST /ext/v1/documents`: `{id, kind, title, letter}` (O-D9).
///
/// ```
/// Drafted pattern "Retry with backoff" (id 3f2a…, revision A).
/// It is a draft: a person reviews and publishes it in Architect. ...
/// ```
String formatDrafted(Map<String, dynamic> answer) {
  final kind = _line(answer['kind']);
  final letter = _line(answer['letter']);
  return [
    'Drafted ${kind.isEmpty ? 'document' : kind} "${_line(answer['title'])}" '
        '(id ${_line(answer['id'])}'
        '${letter.isEmpty ? '' : ', revision $letter'}).',
    'It is a draft: a person reviews and publishes it in Architect. '
        'get-document serves it only once it is published.',
  ].join('\n');
}

/// `GET /ext/v1/messages/{id}`: `{code, status, resolution?,
/// resolution_note?, became?: [{type, code?, label?}]}`, laid out as in
/// inbox.md §6:
///
/// ```
/// M-012  closed, converted
/// Went to: P-08 Retry with backoff (draft)
/// Note: Good catch. ...
/// ```
String formatMessageStatus(Map<String, dynamic> message) {
  final resolution = _text(message['resolution']);
  final became = [
    for (final item in _rows(message['became']))
      if ([_line(item['code']), _line(item['label'])].where((s) => s.isNotEmpty)
          case final parts)
        parts.isEmpty ? _line(item['type']) : parts.join(' '),
  ];
  final note = _text(message['resolution_note']);
  return [
    '${_line(message['code'])}  ${_line(message['status'])}'
        '${resolution.isEmpty ? '' : ', $resolution'}',
    if (became.isNotEmpty) 'Went to: ${became.join(', ')}',
    if (note.isNotEmpty) 'Note: $note',
  ].join('\n');
}

String _targetState(Object? state) => switch (state) {
  'none' => 'not met (no item yet)',
  'item' => 'not met (item in Planner)',
  'met' => 'met',
  _ => _line(state),
};

String _withMore(List<String> lines, Map<String, dynamic> envelope, int shown) {
  if (envelope['has_more'] == true) {
    final start = _int(envelope['start_at']) ?? 0;
    final count = _int(envelope['count']) ?? shown;
    lines.add('More: start_at=${start + count}');
  }
  return lines.join('\n');
}

List<Map<String, dynamic>> _rows(Object? value) => [
  if (value is List)
    for (final row in value)
      if (row is Map) row.cast<String, dynamic>(),
];

List<String> _strings(Object? value) => [
  if (value is List)
    for (final v in value)
      if (_line(v) case final s when s.isNotEmpty) s,
];

String _list(Object? value) {
  final items = _strings(value);
  return items.isEmpty ? 'none' : items.join(', ');
}

String _orNotSet(Object? value) {
  final text = _text(value);
  return text.isEmpty ? 'not set' : text;
}

String _text(Object? value) => value == null ? '' : value.toString().trim();

/// [value] on one line: list rows must not break across lines.
String _line(Object? value) => _text(value).replaceAll(RegExp(r'\s+'), ' ');

int? _int(Object? value) => switch (value) {
  final int i => i,
  final num n => n.toInt(),
  final String s => int.tryParse(s),
  _ => null,
};
