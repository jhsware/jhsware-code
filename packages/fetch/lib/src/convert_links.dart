import 'package:html/parser.dart' as html_parser;
import 'package:html/dom.dart';

/// Extract links from HTML
String extractLinks(String html, String? baseUrl) {
  final document = html_parser.parse(html);
  final links = document.querySelectorAll('a[href]');

  final result = <Map<String, String>>[];

  for (final link in links) {
    final href = link.attributes['href'] ?? '';
    if (href.isEmpty) continue;

    // Check if it's in a nav element
    var isNav = false;
    Element? parent = link.parent;
    while (parent != null) {
      if (parent.localName == 'nav' ||
          parent.localName == 'header' ||
          parent.localName == 'footer') {
        isNav = true;
        break;
      }
      parent = parent.parent;
    }

    final text = link.text.trim();

    // Resolve relative URLs if baseUrl provided
    String resolvedHref = href;
    if (baseUrl != null &&
        !href.startsWith('http://') &&
        !href.startsWith('https://')) {
      try {
        final base = Uri.parse(baseUrl);
        resolvedHref = base.resolve(href).toString();
      } catch (_) {
        // Keep original href if resolution fails
      }
    }

    result.add({
      'text': text,
      'url': resolvedHref,
      'type': isNav ? 'nav' : 'content',
    });
  }

  // Format as readable output
  final buffer = StringBuffer();
  buffer.writeln('Found ${result.length} links:\n');

  for (final link in result) {
    final navIndicator = link['type'] == 'nav' ? ' [nav]' : '';
    buffer.writeln('- ${link['text']}: ${link['url']}$navIndicator');
  }

  return buffer.toString();
}
