/// Reads uBlock Origin's scriptlets out of its source modules into what the
/// content blocker's engine runs (CB-024): each function a module hands to
/// `registerScriptlet`, as the text `fn.toString()` gives in a browser, with
/// the details uBO registers it under. The modules are ES modules a browser
/// imports; nothing here runs them, so a module whose shape this does not
/// know fails the whole release rather than converting part of it.
library;

/// One scriptlet as the engine takes it: [source] is the declaration's text,
/// a [name] ending in `.fn` is a function other scriptlets depend on, and
/// [trusted] one only a trusted list may call (uBO's `requiresTrust`).
typedef Scriptlet = ({
  String name,
  List<String> aliases,
  String source,
  List<String> dependencies,
  bool trusted,
});

/// What reading a release's modules came to.
sealed class ScriptletConversion {
  const ScriptletConversion();
}

final class ScriptletsRead extends ScriptletConversion {
  const ScriptletsRead(this.scriptlets);
  final List<Scriptlet> scriptlets;
}

/// The release could not be read; [why] names the module and the shape.
final class ScriptletsUnreadable extends ScriptletConversion {
  const ScriptletsUnreadable(this.why);
  final String why;
}

/// The module every other is reached from, by its path under `src/js/`.
const String scriptletEntryModule = 'resources/scriptlets.js';

/// The modules [source], at [path] under `src/js/`, imports, as paths under
/// `src/js/`; null when one is not a relative `.js` path inside `src/js/`.
List<String>? scriptletImportsOf(String source, {required String path}) {
  final tokens = _lex(source);
  if (tokens == null) return null;
  final out = <String>[];
  for (var i = 0; i < tokens.length; i++) {
    if (!tokens[i].isWord('import') || !tokens[i].topLevel) continue;
    var j = i + 1;
    while (j < tokens.length && tokens[j].kind != _Kind.string) {
      if (tokens[j].isPunct(';')) return null;
      j++;
    }
    if (j == tokens.length) return null;
    final resolved = _resolve(tokens[j].value, from: path);
    if (resolved == null) return null;
    out.add(resolved);
  }
  return out;
}

/// The scriptlets [modules] register, keyed by their paths under `src/js/`.
/// Every module the entry reaches must be in [modules].
ScriptletConversion convertUboScriptlets(Map<String, String> modules) {
  final declared = <String, List<String>>{};
  final aliasOf = <String, String>{};
  final registered = <({String fn, _Details details})>[];
  for (final MapEntry(key: path, value: source) in modules.entries) {
    final tokens = _lex(source);
    if (tokens == null) return ScriptletsUnreadable('$path: does not lex');
    final module = _Module(path, source: source, tokens: tokens);
    final why = module.read(
        declared: declared, aliasOf: aliasOf, registered: registered);
    if (why != null) return ScriptletsUnreadable('$path: $why');
  }
  /// The one declaration [name] names, through `as` and `const A = B;`.
  String? declarationOf(String name) {
    final seen = <String>{};
    var at = name;
    while (!declared.containsKey(at)) {
      final next = aliasOf[at];
      if (next == null || !seen.add(at)) return null;
      at = next;
    }
    final found = declared[at]!;
    return found.length == 1 ? found.single : null;
  }
  final nameOf = <String, String>{};
  final sourceOf = <String, String>{};
  final taken = <String>{};
  final canonical = <String>{};
  for (final r in registered) {
    final name = r.details.name;
    final source = declarationOf(r.fn);
    if (source == null) {
      return ScriptletsUnreadable('$name: no single declaration of ${r.fn}');
    }
    sourceOf[r.fn] = source;
    if (!name.endsWith('.js') && !name.endsWith('.fn')) {
      return ScriptletsUnreadable('$name: neither .js nor .fn');
    }
    for (final n in [name, ...r.details.aliases]) {
      if (!taken.add(n)) return ScriptletsUnreadable('$n: registered twice');
    }
    if (nameOf.containsKey(r.fn)) {
      return ScriptletsUnreadable('${r.fn}: registered twice');
    }
    nameOf[r.fn] = name;
    canonical.add(name);
  }
  final out = <Scriptlet>[];
  for (final r in registered) {
    final deps = <String>[];
    for (final dep in r.details.dependencies) {
      final name = switch (dep) {
        (:final text, byName: true) when canonical.contains(text) => text,
        (:final text, byName: false) => nameOf[text],
        _ => null,
      };
      if (name == null) {
        return ScriptletsUnreadable('${r.details.name}: depends on '
            '${dep.text}, which no module registers');
      }
      deps.add(name);
    }
    out.add((
      name: r.details.name,
      aliases: r.details.aliases,
      source: sourceOf[r.fn]!,
      dependencies: deps,
      trusted: r.details.trusted,
    ));
  }
  if (out.isEmpty) return const ScriptletsUnreadable('no scriptlet registered');
  return ScriptletsRead(out);
}

/// A scriptlet's JSON as `ws_engine_use_scriptlets` reads it.
Map<String, Object> scriptletJson(Scriptlet s) => {
      'name': s.name,
      'aliases': s.aliases,
      'source': s.source,
      'dependencies': s.dependencies,
      'trusted': s.trusted,
    };

/// [spec] imported from [from], as a path under `src/js/`.
String? _resolve(String spec, {required String from}) {
  if (!spec.endsWith('.js')) return null;
  if (!spec.startsWith('./') && !spec.startsWith('../')) return null;
  final parts = from.split('/')..removeLast();
  for (final part in spec.split('/')) {
    switch (part) {
      case '.':
        break;
      case '..':
        if (parts.isEmpty) return null;
        parts.removeLast();
      case '':
        return null;
      default:
        parts.add(part);
    }
  }
  return parts.join('/');
}

/// A dependency as a registration names it: the function itself, or the
/// name it is registered under ([byName]).
typedef _Dep = ({String text, bool byName});

typedef _Details = ({
  String name,
  String? fn,
  List<String> aliases,
  List<_Dep> dependencies,
  bool trusted,
});

final class _Module {
  _Module(this.path, {required this.source, required this.tokens});

  final String path;
  final String source;
  final List<_Token> tokens;

  /// Reads the module's top-level declarations into [declared] and its
  /// registrations into [registered]; the reason it cannot, or null.
  String? read({
    required Map<String, List<String>> declared,
    required Map<String, String> aliasOf,
    required List<({String fn, _Details details})> registered,
  }) {
    for (var i = 0; i < tokens.length; i++) {
      if (!tokens[i].topLevel) continue;
      final t = tokens[i];
      if (t.isWord('function') || t.isWord('class')) {
        final start = i > 0 && tokens[i - 1].isWord('async') ? i - 1 : i;
        final name = i + 1 < tokens.length &&
                tokens[i + 1].isPunct('*') ? tokens.elementAtOrNull(i + 2)
            : tokens.elementAtOrNull(i + 1);
        if (name == null || name.kind != _Kind.word) continue;
        final open = _nextBrace(i);
        if (open == null) return 'no body for ${name.value}';
        final close = tokens[open].match;
        if (close == null) return 'unbalanced body of ${name.value}';
        (declared[name.value] ??= [])
            .add(source.substring(tokens[start].start, tokens[close].end));
        i = close;
      } else if (t.isWord('registerScriptlet')) {
        if (i > 0 && (tokens[i - 1].isWord('const') ||
            tokens[i - 1].isWord('export') ||
            tokens[i - 1].isPunct('{') || tokens[i - 1].isPunct(','))) {
          continue;
        }
        final call = _registration(i);
        if (call == null) return 'a registerScriptlet call of unknown shape';
        final (fn, details, end) = call;
        if (details == null || details.fn != null) {
          return 'registerScriptlet($fn, ...): unknown detail';
        }
        registered.add((fn: fn, details: details));
        i = end;
      } else if (t.isWord('builtinScriptlets') &&
          i + 4 < tokens.length &&
          tokens[i + 1].isPunct('.') &&
          tokens[i + 2].isWord('push')) {
        // `builtinScriptlets.push({ name, fn, ... })`, the older form.
        final open = tokens[i + 3];
        final object = tokens[i + 4];
        final close = open.match;
        final objectEnd = object.match;
        if (!open.isPunct('(') || !object.isPunct('{') ||
            close == null || objectEnd == null) {
          return 'a builtinScriptlets.push of unknown shape';
        }
        final details = _details(from: i + 5, end: objectEnd);
        final fn = details?.fn;
        if (details == null || fn == null) {
          return 'builtinScriptlets.push(...): unknown detail';
        }
        registered.add((fn: fn, details: details));
        i = close;
      } else if (t.isWord('import')) {
        // `import { A as B }`: B names A.
        for (var j = i + 1;
            j + 2 < tokens.length && !tokens[j].isPunct(';');
            j++) {
          if (tokens[j + 1].isWord('as') &&
              tokens[j].kind == _Kind.word &&
              tokens[j + 2].kind == _Kind.word) {
            aliasOf[tokens[j + 2].value] = tokens[j].value;
          }
        }
      } else if ((t.isWord('const') || t.isWord('let') || t.isWord('var')) &&
          i + 4 < tokens.length &&
          tokens[i + 1].kind == _Kind.word &&
          tokens[i + 2].isPunct('=') &&
          tokens[i + 3].kind == _Kind.word &&
          tokens[i + 4].isPunct(';')) {
        // `const A = B;`: A names B.
        aliasOf[tokens[i + 1].value] = tokens[i + 3].value;
      }
    }
    return null;
  }

  /// The index of the `{` that opens the body of the declaration at [i].
  int? _nextBrace(int i) {
    for (var j = i + 1; j < tokens.length; j++) {
      final t = tokens[j];
      if (t.isPunct('{')) return j;
      if (t.isPunct('(') || t.isPunct('[')) {
        final close = t.match;
        if (close == null) return null;
        j = close;
      }
    }
    return null;
  }

  /// `registerScriptlet(fn, {...});` at [i]: the function's name, its
  /// details (null when one is unknown) and the index of the closing `)`.
  (String, _Details?, int)? _registration(int i) {
    if (i + 4 >= tokens.length) return null;
    final open = tokens[i + 1];
    final fn = tokens[i + 2];
    if (!open.isPunct('(') || fn.kind != _Kind.word) return null;
    if (!tokens[i + 3].isPunct(',') || !tokens[i + 4].isPunct('{')) return null;
    final close = open.match;
    final objectEnd = tokens[i + 4].match;
    if (close == null || objectEnd == null) return null;
    return (fn.value, _details(from: i + 5, end: objectEnd), close);
  }

  _Details? _details({required int from, required int end}) {
    String? name;
    String? fn;
    var aliases = const <String>[];
    var deps = const <_Dep>[];
    var trusted = false;
    var i = from;
    while (i < end) {
      final key = tokens[i];
      if (key.kind != _Kind.word || i + 2 >= end + 1) return null;
      if (!tokens[i + 1].isPunct(':')) return null;
      final value = tokens[i + 2];
      var next = i + 3;
      switch (key.value) {
        case 'name' when value.kind == _Kind.string:
          name = value.value;
        case 'fn' when value.kind == _Kind.word:
          fn = value.value;
        case 'aliases' when value.isPunct('['):
          final items = _list(i + 2, kinds: const {_Kind.string});
          if (items == null) return null;
          aliases = [for (final t in items) t.value];
          next = value.match! + 1;
        case 'dependencies' when value.isPunct('['):
          final items =
              _list(i + 2, kinds: const {_Kind.string, _Kind.word});
          if (items == null) return null;
          deps = [
            for (final t in items)
              (text: t.value, byName: t.kind == _Kind.string),
          ];
          next = value.match! + 1;
        case 'requiresTrust' when value.isWord('true') || value.isWord('false'):
          trusted = value.isWord('true');
        // Where uBO runs the scriptlet and in which order: one page world
        // here, in the order the rules name them.
        case 'world' when value.kind == _Kind.string:
        case 'priority' when value.kind == _Kind.number:
          break;
        default:
          return null;
      }
      i = next;
      if (i < end) {
        if (!tokens[i].isPunct(',')) return null;
        i++;
      }
    }
    if (name == null) return null;
    return (
      name: name,
      fn: fn,
      aliases: aliases,
      dependencies: deps,
      trusted: trusted,
    );
  }

  /// The items of the array literal opening at [open], each a token of one
  /// of [kinds], or null. A trailing comma is allowed.
  List<_Token>? _list(int open, {required Set<_Kind> kinds}) {
    final close = tokens[open].match;
    if (close == null) return null;
    final out = <_Token>[];
    var expectItem = true;
    for (var j = open + 1; j < close; j++) {
      final t = tokens[j];
      if (expectItem) {
        if (!kinds.contains(t.kind)) return null;
        out.add(t);
      } else if (!t.isPunct(',')) {
        return null;
      }
      expectItem = !expectItem;
    }
    return out;
  }
}

enum _Kind { word, punct, string, template, regex, number }

final class _Token {
  _Token(this.kind,
      {required this.value, required this.start, required this.end, required this.depth});

  final _Kind kind;
  final String value;
  final int start;
  final int end;

  /// How many brackets enclose the token.
  final int depth;

  /// For an opening bracket, the index of the one that closes it.
  int? match;

  bool get topLevel => depth == 0;

  bool isWord(String w) => kind == _Kind.word && value == w;
  bool isPunct(String p) => kind == _Kind.punct && value == p;
}

/// Words after which a `/` starts a regular expression, not a division.
const _beforeRegex = {
  'return', 'typeof', 'instanceof', 'in', 'of', 'new', 'delete', 'void',
  'throw', 'case', 'do', 'else', 'yield', 'await',
};

/// The tokens of [source], or null when a string, template, comment, regex
/// or bracket is left open. Template substitutions are lexed for their
/// brackets but yield one template token.
List<_Token>? _lex(String source) {
  final tokens = <_Token>[];
  final open = <int>[];
  final templateDepths = <int>[];
  var i = 0;
  final n = source.length;

  bool regexAllowed() {
    if (tokens.isEmpty) return true;
    final last = tokens.last;
    return switch (last.kind) {
      _Kind.word => _beforeRegex.contains(last.value),
      _Kind.punct => !const {')', ']', '}'}.contains(last.value),
      _ => false,
    };
  }

  /// Scans a template from [from] (after its backtick or a substitution's
  /// `}`) to its end or its next `${`; the index after, and whether a
  /// substitution opened.
  (int, bool)? templateRun(int from) {
    var j = from;
    while (j < n) {
      final c = source[j];
      if (c == '\\') {
        j += 2;
      } else if (c == '`') {
        return (j + 1, false);
      } else if (c == r'$' && j + 1 < n && source[j + 1] == '{') {
        return (j + 2, true);
      } else {
        j++;
      }
    }
    return null;
  }

  while (i < n) {
    final c = source[i];
    final code = c.codeUnitAt(0);
    if (c == ' ' || c == '\t' || c == '\n' || c == '\r' || code == 0xFEFF) {
      i++;
      continue;
    }
    if (c == '/' && i + 1 < n && source[i + 1] == '/') {
      final eol = source.indexOf('\n', i);
      i = eol < 0 ? n : eol;
      continue;
    }
    if (c == '/' && i + 1 < n && source[i + 1] == '*') {
      final close = source.indexOf('*/', i + 2);
      if (close < 0) return null;
      i = close + 2;
      continue;
    }
    final start = i;
    if (c == '"' || c == "'") {
      final out = StringBuffer();
      var j = i + 1;
      while (j < n && source[j] != c) {
        if (source[j] == '\n') return null;
        if (source[j] == '\\') {
          if (j + 1 >= n) return null;
          out.write(source[j + 1]);
          j += 2;
        } else {
          out.write(source[j]);
          j++;
        }
      }
      if (j >= n) return null;
      i = j + 1;
      tokens.add(_Token(_Kind.string, value: out.toString(),
          start: start, end: i, depth: open.length));
      continue;
    }
    if (c == '`') {
      final run = templateRun(i + 1);
      if (run == null) return null;
      final (after, opened) = run;
      tokens.add(_Token(_Kind.template, value: '',
          start: start, end: after, depth: open.length));
      i = after;
      if (opened) templateDepths.add(open.length);
      continue;
    }
    if (c == '}' && templateDepths.isNotEmpty &&
        templateDepths.last == open.length) {
      templateDepths.removeLast();
      final run = templateRun(i + 1);
      if (run == null) return null;
      final (after, opened) = run;
      i = after;
      if (opened) templateDepths.add(open.length);
      continue;
    }
    if (c == '/' && regexAllowed()) {
      var j = i + 1;
      var inClass = false;
      while (j < n) {
        final d = source[j];
        if (d == '\n') return null;
        if (d == '\\') {
          j += 2;
          continue;
        }
        if (d == '[') inClass = true;
        if (d == ']') inClass = false;
        if (d == '/' && !inClass) break;
        j++;
      }
      if (j >= n) return null;
      j++;
      while (j < n && _isWordChar(source.codeUnitAt(j))) {
        j++;
      }
      i = j;
      tokens.add(_Token(_Kind.regex, value: source.substring(start, i),
          start: start, end: i, depth: open.length));
      continue;
    }
    if (_isWordChar(code)) {
      var j = i;
      while (j < n && (_isWordChar(source.codeUnitAt(j)) ||
          (source[j] == '.' && _isDigit(code)))) {
        j++;
      }
      i = j;
      final word = source.substring(start, i);
      tokens.add(_Token(_isDigit(code) ? _Kind.number : _Kind.word, value: word,
          start: start, end: i, depth: open.length));
      continue;
    }
    i++;
    if (c == '(' || c == '[' || c == '{') {
      tokens.add(_Token(_Kind.punct, value: c,
          start: start, end: i, depth: open.length));
      open.add(tokens.length - 1);
    } else if (c == ')' || c == ']' || c == '}') {
      if (open.isEmpty) return null;
      final opener = tokens[open.removeLast()];
      if (opener.value != const {')': '(', ']': '[', '}': '{'}[c]) return null;
      tokens.add(_Token(_Kind.punct, value: c,
          start: start, end: i, depth: open.length));
      opener.match = tokens.length - 1;
    } else {
      tokens.add(_Token(_Kind.punct, value: c,
          start: start, end: i, depth: open.length));
    }
  }
  if (open.isNotEmpty || templateDepths.isNotEmpty) return null;
  return tokens;
}

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

bool _isWordChar(int c) =>
    _isDigit(c) ||
    (c >= 0x41 && c <= 0x5A) ||
    (c >= 0x61 && c <= 0x7A) ||
    c == 0x5F ||
    c == 0x24 ||
    c > 0x7F;

/// The request that names uBO's latest release, downloading nothing.
final Uri uboReleaseQuery =
    Uri.https('api.github.com', '/repos/gorhill/uBlock/releases/latest');

/// The release [reply] names, read by pattern: a tag that is not a plain
/// `major.minor.patch` (a beta, a stray path) reads as none, since it goes
/// into the URL of every module fetched.
String? uboReleaseTag(Object? reply) => switch (reply) {
      {'tag_name': final String tag}
          when RegExp(r'^\d{1,4}\.\d{1,4}\.\d{1,4}$').hasMatch(tag) =>
        tag,
      _ => null,
    };

/// Where the module at [path] under `src/js/` of release [tag] is read
/// from; [path] is one [scriptletImportsOf] resolved.
Uri uboModuleUrl(String tag, {required String path}) =>
    Uri.https('raw.githubusercontent.com', '/gorhill/uBlock/$tag/src/js/$path');

/// Whether the list at [listUrl] may call the scriptlets uBO marks
/// `requiresTrust` (CB-025): only uBO's own lists, as uBO itself trusts
/// them, never a list the user added from elsewhere or wrote.
bool listTrustedForScriptlets(String listUrl) {
  final uri = Uri.tryParse(listUrl);
  if (uri == null || uri.scheme != 'https' || uri.hasPort) return false;
  final segments = uri.pathSegments;
  if (segments.contains('..') || segments.contains('.')) return false;
  return switch ((uri.host, segments)) {
    ('ublockorigin.github.io', ['uAssets', _, ...]) => true,
    ('raw.githubusercontent.com', ['uBlockOrigin', 'uAssets', _, ...]) => true,
    _ => false,
  };
}

/// What a daily check does when uBO's latest release is [latest] and
/// [installed] is in use (CB-027).
sealed class ScriptletUpdate {
  const ScriptletUpdate();
}

/// [latest] is the release in use.
final class ScriptletsUpToDate extends ScriptletUpdate {
  const ScriptletsUpToDate();
}

/// Download and use [tag] now.
final class InstallScriptlets extends ScriptletUpdate {
  const InstallScriptlets(this.tag);
  final String tag;
}

/// Say [tag] is out and wait for the user to install it.
final class OfferScriptlets extends ScriptletUpdate {
  const OfferScriptlets(this.tag);
  final String tag;
}

/// The update a check that found [latest] makes. A build App Review sees
/// ([installsUnasked] false) installs downloaded code only when the user
/// taps (guideline 2.5.2); every other installs it as it lands.
ScriptletUpdate scriptletUpdateFor({
  required String installed,
  required String latest,
  required bool installsUnasked,
}) {
  if (latest == installed) return const ScriptletsUpToDate();
  return installsUnasked ? InstallScriptlets(latest) : OfferScriptlets(latest);
}
