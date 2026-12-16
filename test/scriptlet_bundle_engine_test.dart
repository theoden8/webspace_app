// Reading uBlock Origin's scriptlets out of its modules (CB-024). The sample
// modules below are written here in the shape uBO's are; with UBO_CHECKOUT
// naming a uBO checkout, the last test holds the converter to what node
// builds from the real modules, function by function.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/scriptlet_bundle_engine.dart';

const _base = '''
export const registeredScriptlets = [];
export const registerScriptlet = (fn, details) => {
    registeredScriptlets.push(details);
};
''';

const _safeSelf = r'''
import { registerScriptlet } from './base.js';
/* global scriptletGlobals */
export function safeSelf() {
    if ( scriptletGlobals.safeSelf ) { return scriptletGlobals.safeSelf; }
    const re = /[}{'"`]/g;
    return { re, tag: `a${ { b: '}' }.b }c` };
}
registerScriptlet(safeSelf, {
    name: 'safe-self.fn',
});
''';

const _entry = r'''
import './prune.js';
import { registerScriptlet } from './base.js';
import { safeSelf } from './safe-self.js';
import { urlSkip } from '../urlskip.js';

class RangeParser {
    constructor(s) { this.s = s; }
    test(n) { return n / 2 > 1; }
}
registerScriptlet(RangeParser, {
    name: 'range-parser.fn',
});

async function waitFn(ms = 0) {
    return new Promise(r => { setTimeout(r, ms); });
}
registerScriptlet(waitFn, {
    name: 'wait.fn',
    priority: 100,
});

registerScriptlet(urlSkip, {
    name: 'url-skip.fn',
});

export const builtinScriptlets = [];
builtinScriptlets.push({
    name: 'remove-node.js',
    fn: removeNode,
    requiresTrust: true,
    dependencies: [
        'safe-self.fn',
        'range-parser.fn',
    ],
});
function removeNode(selector = '') {
    return safeSelf() && selector;
}

function setConstant(chain = '', value = '') {
    const safe = safeSelf();
    // a } in a comment, and "a quote's" in a string
    return [ chain, value, safe, new RangeParser('1'), waitFn ];
}
registerScriptlet(setConstant, {
    name: 'set-constant.js',
    aliases: [
        'set.js',
    ],
    dependencies: [
        safeSelf,
        RangeParser,
        waitFn,
    ],
});
''';

const _prune = '''
import { registerScriptlet } from './base.js';
import { safeSelf } from './safe-self.js';

function trustedPrune(paths = '') {
    const safe = safeSelf();
    return paths.split(/ +/).length + (safe ? 1 : 0);
}
registerScriptlet(trustedPrune, {
    name: 'trusted-prune.js',
    requiresTrust: true,
    world: 'ISOLATED',
    dependencies: [
        safeSelf,
    ],
});
''';

const _urlSkip = '''
export function urlSkip(url, blocked) {
    return blocked ? '' : url;
}
''';

Map<String, String> _modules({String entry = _entry}) => {
      scriptletEntryModule: entry,
      'resources/base.js': _base,
      'resources/safe-self.js': _safeSelf,
      'resources/prune.js': _prune,
      'urlskip.js': _urlSkip,
    };

List<Scriptlet> _read(Map<String, String> modules) =>
    switch (convertUboScriptlets(modules)) {
      ScriptletsRead(:final scriptlets) => scriptlets,
      ScriptletsUnreadable(:final why) => fail('unreadable: $why'),
    };

String _why(Map<String, String> modules) =>
    switch (convertUboScriptlets(modules)) {
      ScriptletsRead() => fail('read a release it should refuse'),
      ScriptletsUnreadable(:final why) => why,
    };

void main() {
  _releaseTests();

  test('CB-024: every registered function is read with its details', () {
    final byName = {for (final s in _read(_modules())) s.name: s};
    expect(byName.keys, unorderedEquals([
      'safe-self.fn', 'range-parser.fn', 'wait.fn', 'url-skip.fn',
      'set-constant.js', 'trusted-prune.js', 'remove-node.js',
    ]));
    final set = byName['set-constant.js']!;
    expect(set.aliases, ['set.js']);
    expect(set.dependencies, ['safe-self.fn', 'range-parser.fn', 'wait.fn']);
    expect(set.trusted, isFalse);
    expect(set.source, startsWith("function setConstant(chain = '', value = '') {"));
    expect(set.source, endsWith('waitFn ];\n}'));
    expect(byName['trusted-prune.js']!.trusted, isTrue);
    final remove = byName['remove-node.js']!;
    expect(remove.dependencies, ['safe-self.fn', 'range-parser.fn']);
    expect(remove.trusted, isTrue);
    expect(remove.source, startsWith("function removeNode(selector = '') {"));
    expect(byName['range-parser.fn']!.source, startsWith('class RangeParser {'));
    expect(byName['wait.fn']!.source, startsWith('async function waitFn('));
    expect(byName['url-skip.fn']!.source,
        startsWith('function urlSkip(url, blocked) {'));
  });

  test('CB-024: braces and quotes inside strings, templates and regexes '
      'do not end a function early', () {
    final safe = _read(_modules()).firstWhere((s) => s.name == 'safe-self.fn');
    expect(safe.source, startsWith('function safeSelf() {'));
    expect(safe.source, endsWith("c` };\n}"));
  });

  test('CB-024: a module of unknown shape fails the whole release', () {
    expect(
        _why(_modules(entry: _entry.replaceFirst(
            "name: 'set-constant.js',", "name: 'set-constant.js',\n    newKey: 1,"))),
        contains('unknown detail'));
    expect(
        _why(_modules(entry: _entry.replaceFirst(
            '        waitFn,\n    ],', '        missingFn,\n    ],'))),
        contains('missingFn'));
    expect(
        _why(_modules(entry: _entry.replaceFirst("'set.js'", "'safe-self.fn'"))),
        contains('registered twice'));
    expect(
        _why(_modules(entry: _entry.replaceFirst(
            'class RangeParser {', 'class RangeParser { /* open'))),
        contains('does not lex'));
    expect(
        _why(_modules(entry: _entry.replaceFirst(
            "        'range-parser.fn',\n    ],", "        'set.js',\n    ],"))),
        contains('set.js'));
    expect(_why({scriptletEntryModule: _base}), contains('no scriptlet'));
  });

  test('CB-024: imports resolve inside src/js and nowhere else', () {
    expect(scriptletImportsOf(_entry, path: scriptletEntryModule),
        ['resources/prune.js', 'resources/base.js', 'resources/safe-self.js',
          'urlskip.js']);
    for (final spec in [
      '../../outside.js', 'https://example.com/x.js', '/root.js', './x.mjs',
      './a//b.js',
    ]) {
      expect(
          scriptletImportsOf("import '$spec';", path: scriptletEntryModule),
          isNull, reason: spec);
    }
  });

  test('CB-024: the scriptlet JSON carries what the engine reads', () {
    final prune =
        _read(_modules()).firstWhere((s) => s.name == 'trusted-prune.js');
    expect(scriptletJson(prune), {
      'name': 'trusted-prune.js',
      'aliases': <String>[],
      'source': prune.source,
      'dependencies': ['safe-self.fn'],
      'trusted': true,
    });
  });

  final checkout = Platform.environment['UBO_CHECKOUT'];
  test('CB-024: a real uBO release converts as node builds it', () async {
    final root = Directory(checkout!);
    final modules = <String, String>{};
    final pending = [scriptletEntryModule];
    while (pending.isNotEmpty) {
      final path = pending.removeLast();
      if (modules.containsKey(path)) continue;
      final source = File('${root.path}/src/js/$path').readAsStringSync();
      modules[path] = source;
      pending.addAll(scriptletImportsOf(source, path: path)!);
    }
    final ours = {for (final s in _read(modules)) s.name: s};
    final node = await Process.run(
        'node', ['test/js/helpers/ubo_scriptlets_dump.mjs', root.absolute.path]);
    expect(node.exitCode, 0, reason: '${node.stderr}');
    final theirs = jsonDecode(node.stdout as String) as Map<String, dynamic>;
    expect(ours.keys.toSet(), theirs.keys.toSet());
    for (final MapEntry(:key, :value) in theirs.entries) {
      final s = ours[key]!;
      expect(s.source, value['source'], reason: key);
      expect(s.aliases, value['aliases'], reason: key);
      expect(s.dependencies, value['dependencies'], reason: key);
      expect(s.trusted, value['trusted'], reason: key);
    }
  }, skip: checkout == null ? 'UBO_CHECKOUT names no uBO checkout' : false);
}

void _releaseTests() {
  test('CB-024: a release is named by a plain version tag only', () {
    expect(uboReleaseTag({'tag_name': '1.77.4'}), '1.77.4');
    for (final reply in [
      {'tag_name': '1.77.5b3'},
      {'tag_name': '../main'},
      {'tag_name': 177},
      {'name': '1.77.4'},
      '1.77.4',
      null,
    ]) {
      expect(uboReleaseTag(reply), isNull, reason: '$reply');
    }
    expect(uboModuleUrl('1.77.4', path: 'resources/scriptlets.js').toString(),
        'https://raw.githubusercontent.com/gorhill/uBlock/1.77.4/src/js/resources/scriptlets.js');
  });

  test('CB-025: only uBO\'s own lists are trusted', () {
    for (final url in [
      'https://ublockorigin.github.io/uAssets/filters/filters.txt',
      'https://ublockorigin.github.io/uAssets/filters/quick-fixes.txt',
      'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters.txt',
    ]) {
      expect(listTrustedForScriptlets(url), isTrue, reason: url);
    }
    for (final url in [
      'http://ublockorigin.github.io/uAssets/filters/filters.txt',
      'https://ublockorigin.github.io.evil.test/uAssets/filters/filters.txt',
      'https://ublockorigin.github.io/other/filters.txt',
      'https://ublockorigin.github.io:8443/uAssets/filters/filters.txt',
      'https://raw.githubusercontent.com/someone/uAssets/master/filters.txt',
      'https://raw.githubusercontent.com/uBlockOrigin/uAssets',
      'https://easylist.to/easylist/easylist.txt',
      'https://filters.adtidy.org/extension/ublock/filters/14.txt',
      '',
    ]) {
      expect(listTrustedForScriptlets(url), isFalse, reason: url);
    }
  });

  test('CB-027: an update waits for a tap where App Review applies', () {
    expect(
        scriptletUpdateFor(
            installed: '1.77.4', latest: '1.77.4', installsUnasked: true),
        isA<ScriptletsUpToDate>());
    expect(
        scriptletUpdateFor(
            installed: '1.77.2', latest: '1.77.4', installsUnasked: true),
        isA<InstallScriptlets>()
            .having((u) => u.tag, 'tag', '1.77.4'));
    expect(
        scriptletUpdateFor(
            installed: '1.77.2', latest: '1.77.4', installsUnasked: false),
        isA<OfferScriptlets>().having((u) => u.tag, 'tag', '1.77.4'));
  });
}
