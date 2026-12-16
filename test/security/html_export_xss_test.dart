import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/export/published_page.dart';
import 'package:notes/markdown/document_export.dart';

void main() {
  const expectedCsp = '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; img-src data:; style-src \'unsafe-inline\';">';

  group('documentHtml link and CSP hardening', () {
    test('includes restrictive Content-Security-Policy meta tag in head', () {
      final html = documentHtml('# Hello', const [], title: 'Note');
      expect(html, contains(expectedCsp));
    });

    test('blocks dangerous link schemes and renders plain text instead of anchors', () {
      const md = '[js](javascript:alert(1)) '
          '[JS](JAVASCRIPT:alert(2)) '
          '[vb](vbscript:msgbox(1)) '
          '[data](data:text/html,<script>alert(1)</script>) '
          '[file](file:///etc/passwd) '
          '[note](note:abc) '
          '[wiki](wiki:Home) '
          '[proto-rel](//evil.example/x)';
      final html = documentHtml(md, const []);
      expect(html, isNot(contains('<a ')));
      expect(html, isNot(contains('javascript:')));
      expect(html, isNot(contains('JAVASCRIPT:')));
      expect(html, isNot(contains('vbscript:')));
      expect(html, isNot(contains('data:text/html')));
      expect(html, isNot(contains('file:///')));
      expect(html, contains('js'));
      expect(html, contains('JS'));
      expect(html, contains('vb'));
      expect(html, contains('data'));
      expect(html, contains('file'));
      expect(html, contains('proto-rel'));
    });

    test('allows http, https, mailto, and fragment-only links', () {
      const md = '[web](https://example.com/a?x=1) '
          '[plain](http://example.org) '
          '[mail](mailto:user@example.com) '
          '[sec](#heading-1)';
      final html = documentHtml(md, const []);
      expect(html, contains('<a href="https://example.com/a?x=1">web</a>'));
      expect(html, contains('<a href="http://example.org">plain</a>'));
      expect(html, contains('<a href="mailto:user@example.com">mail</a>'));
      expect(html, contains('<a href="#heading-1">sec</a>'));
    });
  });

  group('publishedPageHtml CSP and image data URI filtering', () {
    test('includes restrictive Content-Security-Policy meta tag in head', () {
      final html = publishedPageHtml(title: 'Published', document: 'Hello');
      expect(html, contains(expectedCsp));
    });

    test('rejects SVG, HTML, and remote image sources while keeping safe raster base64 data URIs', () {
      final md = '![svg-img](data:image/svg+xml;base64,PHN2ZyBvbmxvYWQ9YWxlcnQoMSk+PC9zdmc+) '
          '![html-img](data:text/html,<script>alert(1)</script>) '
          '![remote-img](https://tracker.example/pixel.png) '
          '![png-img](data:image/png;base64,AAAA) '
          '![jpeg-img](DATA:image/jpeg;base64,/9j/4AAQ) '
          '![webp-img](data:image/webp;base64,UklGRg==)';
      final html = publishedPageHtml(
        title: 'Images',
        document: md,
        pages: [Uint8List.fromList([0x89, 0x50, 0x4E, 0x47])],
      );

      expect(html, isNot(contains('data:image/svg+xml')));
      expect(html, isNot(contains('data:text/html')));
      expect(html, isNot(contains('https://tracker.example/pixel.png')));
      expect(html, contains('<em>svg-img</em>'));
      expect(html, contains('<em>html-img</em>'));
      expect(html, contains('<em>remote-img</em>'));

      expect(html, contains('src="data:image/png;base64,AAAA"'));
      expect(html, contains('src="DATA:image/jpeg;base64,/9j/4AAQ"'));
      expect(html, contains('src="data:image/webp;base64,UklGRg=="'));
      expect(html, contains('src="data:image/png;base64,${base64Encode([0x89, 0x50, 0x4E, 0x47])}"'));
    });

    test('also strips dangerous link schemes from published document body', () {
      final html = publishedPageHtml(title: 'XSS', document: '[click](javascript:alert(1))');
      expect(html, isNot(contains('href="javascript:')));
      expect(html, contains('click'));
    });
  });
}
