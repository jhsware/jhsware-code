import 'package:jhsware_code_fetch/fetch_mcp.dart';
import 'package:test/test.dart';

void main() {
  group('cleanMarkdown', () {
    test('a heading survives', () {
      expect(cleanMarkdown('# Private\n\nSome text'), '# Private\n\nSome text');
    });

    test('a heading directly followed by text gets a blank line', () {
      expect(cleanMarkdown('## Title\nSome text'), '## Title\n\nSome text');
    });

    test('a heading at the end survives', () {
      expect(cleanMarkdown('Some text\n\n### Last\n'), 'Some text\n\n### Last');
    });
  });

  test('html-to-markdown keeps the headings', () {
    final html =
        '<html><body><h1>Private</h1><p>Body</p><h2>Next</h2></body></html>';
    expect(
      convertHtmlToMarkdown(html, true, true),
      '# Private\n\nBody\n\n## Next',
    );
  });
}
