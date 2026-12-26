import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/clearurl_engine.dart';

void main() {
  Map<String, dynamic> catalog(Map<String, dynamic> providers) =>
      {'providers': providers};

  test('no rules leave every URL as it is', () {
    const url = 'https://example.com/?utm_source=x';
    expect(ClearUrlRules.none.clean(url), url);
    expect(ClearUrlRules.none.isEmpty, isTrue);
  });

  test('a catalog puts the built-in redirectors first', () {
    final (:rules, :rejected) = ClearUrlRules.parse(catalog({
      'linkedin': {
        'urlPattern': r'linkedin\.com',
        'rules': [r'^trk$'],
      },
    }));
    expect(rejected, isEmpty);
    expect(
      rules.clean('https://www.linkedin.com/safety/go?url=https%3A%2F%2Fexample.org%2F&trk=a'),
      'https://example.org/',
    );
  });

  test('a pattern that is no regular expression is named and left out', () {
    final (:rules, :rejected) = ClearUrlRules.parse(catalog({
      'bad': {'urlPattern': '('},
      'good': {
        'urlPattern': r'example\.com',
        'rules': ['[', r'^utm_source$'],
      },
    }));
    expect(rejected, hasLength(2));
    expect(rejected.first, contains('"bad"'));
    expect(rules.clean('https://example.com/?utm_source=x&id=1'),
        'https://example.com/?id=1');
  });

  test('a catalog with no providers keeps only the built-ins', () {
    final (:rules, :rejected) = ClearUrlRules.parse({});
    expect(rejected, isEmpty);
    expect(rules.isEmpty, isFalse);
    expect(rules.clean('https://example.com/?utm_source=x'),
        'https://example.com/?utm_source=x');
  });

  test('a redirector to a script is not followed', () {
    final (:rules, rejected: _) = ClearUrlRules.parse({});
    const url = 'https://www.google.com/url?q=javascript%3Aalert(1)';
    expect(rules.clean(url), url);
  });

  test('the stripped label names removed keys only', () {
    expect(
      strippedParamLabel('https://a.example/p?b=1&a=2&c=3',
          cleaned: 'https://a.example/p?c=3'),
      'a, b',
    );
    expect(
      strippedParamLabel('https://www.google.com/url?q=x',
          cleaned: 'https://example.org/'),
      '',
    );
  });
}
