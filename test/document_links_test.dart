import 'package:flutter_test/flutter_test.dart';
import 'package:universal_document_viewer/src/common/document_links.dart';

void main() {
  group('normalizeExternalLink', () {
    String? n(String? s) => normalizeExternalLink(s)?.toString();

    test('keeps allowed schemes', () {
      expect(n('https://example.com/a?b=1#c'), 'https://example.com/a?b=1#c');
      expect(n('HTTP://example.com'), 'http://example.com');
      expect(n('mailto:a@b.com'), 'mailto:a@b.com');
      expect(n('tel:+15551234'), 'tel:+15551234');
    });

    test('adds https to a bare host and mailto to a bare e-mail', () {
      expect(n('www.example.com'), 'https://www.example.com');
      expect(n('  example.com/page '), 'https://example.com/page');
      expect(n('someone@example.org'), 'mailto:someone@example.org');
      expect(n('www.example.com:8080/x'), 'https://www.example.com:8080/x');
      expect(n('example.com:8443'), 'https://example.com:8443');
    });

    test('refuses unsafe, empty, internal and relative targets', () {
      expect(n(null), isNull);
      expect(n(''), isNull);
      expect(n('#section'), isNull);
      expect(n('javascript:alert(1)'), isNull);
      expect(n('file:///etc/passwd'), isNull);
      expect(n('intent://scan#Intent;end'), isNull);
      expect(n('other.docx'), isNull);
      expect(n('../a.pdf'), isNull);
      expect(n('100@1.25'), isNull);
      expect(n('https://'), isNull);
    });
  });
}
