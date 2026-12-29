import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:markdown/markdown.dart' as md;

/// Общие операции Markdown → HTML/DOM для конвертеров OmniForge.
abstract final class MarkdownHtml {
  /// Markdown → HTML-фрагмент (GFM: таблицы, зачёркивание, автолинки,
  /// fenced code, tagfilter для небезопасных тегов).
  static String fragment(String markdown) {
    if (markdown.trim().isEmpty) return '';
    return md
        .markdownToHtml(
          markdown,
          extensionSet: md.ExtensionSet.gitHubFlavored,
          enableTagfilter: true,
        )
        .trim();
  }

  /// Полный автономный HTML5-документ с базовыми стилями.
  static String document(
    String title,
    String fragmentHtml, {
    String language = 'ru',
  }) {
    final safeTitle = escapeHtml(
      title.trim().isEmpty ? 'Документ' : title.trim(),
    );
    final lang = language.trim().isEmpty ? 'ru' : language.trim();
    return '<!DOCTYPE html>\n'
        '<html lang="${escapeHtml(lang)}">\n'
        '<head>\n'
        '<meta charset="utf-8">\n'
        '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
        '<title>$safeTitle</title>\n'
        '<style>\n'
        'body{font-family:-apple-system,"Segoe UI",Roboto,Arial,sans-serif;line-height:1.55;max-width:960px;margin:2rem auto;padding:0 1rem;color:#1f2328;}\n'
        'pre{background:#f6f8fa;padding:12px;overflow:auto;border-radius:6px;}\n'
        'code{font-family:Consolas,"Courier New",monospace;}\n'
        'table{border-collapse:collapse;margin:1rem 0;}\n'
        'th,td{border:1px solid #d0d7de;padding:6px 10px;}\n'
        'blockquote{border-left:4px solid #d0d7de;margin:0;padding:0 1rem;color:#57606a;}\n'
        'img{max-width:100%;}\n'
        '</style>\n'
        '</head>\n'
        '<body>\n$fragmentHtml\n</body>\n'
        '</html>\n';
  }

  /// Разбирает HTML-фрагмент в DOM-узлы тела.
  static List<dom.Node> parseFragmentNodes(String html) {
    if (html.trim().isEmpty) return const <dom.Node>[];
    final document = html_parser.parse('<body>$html</body>');
    return document.body?.nodes ?? const <dom.Node>[];
  }

  /// Узлы тела из Markdown-фрагмента.
  static List<dom.Node> nodesFromMarkdown(String markdown) =>
      parseFragmentNodes(fragment(markdown));

  static String escapeHtml(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  static String escapeXmlText(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  static String escapeXmlAttr(String input) =>
      escapeXmlText(input).replaceAll('"', '&quot;').replaceAll("'", '&apos;');

  /// Сериализует DOM-узел в корректный XML/XHTML (все теги закрыты,
  /// небезопасные теги/атрибуты удаляются).
  static String toXml(dom.Node node) {
    final buffer = StringBuffer();
    _writeXml(node, buffer);
    return buffer.toString();
  }

  static const Set<String> _voidTags = <String>{
    'area',
    'base',
    'br',
    'col',
    'embed',
    'hr',
    'img',
    'input',
    'link',
    'meta',
    'param',
    'source',
    'track',
    'wbr',
  };

  static const Set<String> _dropTags = <String>{
    'script',
    'style',
    'iframe',
    'object',
    'embed',
    'form',
    'input',
    'button',
    'select',
    'textarea',
    'noscript',
    'template',
    'svg',
    'canvas',
    'head',
    'title',
    'meta',
    'link',
    'base',
  };

  static void _writeXml(dom.Node node, StringBuffer buffer) {
    if (node is dom.Text) {
      buffer.write(escapeXmlText(node.data));
      return;
    }
    if (node is dom.Comment) return;
    if (node is! dom.Element) return;
    final tag = (node.localName ?? '').toLowerCase();
    if (tag.isEmpty || _dropTags.contains(tag)) return;
    buffer.write('<$tag');
    for (final entry in node.attributes.entries) {
      final rawKey = entry.key.toString();
      final key = rawKey.contains(':')
          ? rawKey.substring(rawKey.lastIndexOf(':') + 1)
          : rawKey;
      final lowerKey = key.toLowerCase();
      if (lowerKey.startsWith('on')) continue;
      if (key.contains(' ')) continue;
      final value = entry.value;
      if (lowerKey == 'href' || lowerKey == 'src') {
        final normalized = value.trim().toLowerCase();
        if (normalized.startsWith('javascript:') ||
            normalized.startsWith('vbscript:')) {
          continue;
        }
      }
      if (tag == 'a' && lowerKey == 'target') continue;
      if (tag == 'input' || tag == 'meta' || tag == 'link') continue;
      buffer.write(' $key="${escapeXmlAttr(value)}"');
    }
    if (_voidTags.contains(tag)) {
      buffer.write(' />');
      return;
    }
    buffer.write('>');
    for (final child in node.nodes) {
      _writeXml(child, buffer);
    }
    buffer.write('</$tag>');
  }
}
