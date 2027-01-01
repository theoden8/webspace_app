// The AST queries kernel2why.dart's Translator asks of a method, and the
// reader of a spec's hooks; part of that library, so its private names are
// shared.
part of 'kernel2why.dart';

class Unsupported implements Exception {
  final String reason;
  Unsupported(this.reason);
  @override
  String toString() => reason;
}

/// Type names the prelude and the theories it opens take.
const _preludeTypes = {'option', 'seq', 'map', 'set', 'bool', 'int', 'unit', 'list', 'ref', 'array', 'real', 'char', 'string', 'dobject', 'dstring', 'ddouble', 'datetime'};

const _keywords = {
  'abstract', 'absurd', 'alias', 'any', 'as', 'assert', 'assume', 'at',
  'axiom', 'begin', 'break', 'by', 'check', 'clone', 'coinductive',
  'constant', 'continue', 'diverges', 'do', 'done', 'downto', 'else', 'end',
  'ensures', 'epsilon', 'exception', 'exists', 'export', 'false', 'float',
  'for', 'forall', 'fun', 'function', 'ghost', 'goal', 'if', 'import', 'in',
  'inductive', 'invariant', 'label', 'lemma', 'let', 'match', 'meta',
  'module', 'mutable', 'not', 'old', 'partial', 'predicate', 'private',
  'pure', 'raise', 'range', 'reads', 'rec', 'ref', 'requires', 'result',
  'return', 'returns', 'scope', 'so', 'then', 'theory', 'to', 'true', 'try',
  'type', 'use', 'val', 'variant', 'while', 'with', 'writes',
  // Names the prelude and the theories it opens take.
  'map', 'set', 'get', 'self', 'unwrap', 'is_none', 'eqb',
};

String ident(String dartName) {
  var n = dartName
      .replaceAll(RegExp(r'^[_#]+'), '')
      .replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
  if (n.isEmpty) n = 'x';
  if (!RegExp(r'^[A-Za-z]').hasMatch(n)) n = 'v_$n';
  n = n[0].toLowerCase() + n.substring(1);
  if (_keywords.contains(n)) n = '${n}_';
  return n;
}

String bv(int value) =>
    '(0x${BigInt.from(value).toUnsigned(64).toRadixString(16)}:B.t)';

bool _isCore(Class c, String name) =>
    c.name == name && c.enclosingLibrary.importUri.toString() == 'dart:core';

/// A non-nullable `int`.
bool _isInt(DartType t) =>
    t is InterfaceType &&
    t.nullability == Nullability.nonNullable &&
    _isCore(t.classNode, 'int');

bool _isList(Class c) =>
    _isCore(c, 'List') || _isCore(c, 'Iterable') || _isBytes(c);

/// A `Uint8List`: a fixed-length list of ints, each kept to its low byte.
bool _isBytes(Class c) =>
    c.name == 'Uint8List' &&
    c.enclosingLibrary.importUri.toString() == 'dart:typed_data';

/// A `ByteData` view or a `BytesBuilder`: bytes, as a `Uint8List` is.
bool _isByteBuffer(Class c) =>
    (c.name == 'ByteData' && c.enclosingLibrary.importUri.toString() == 'dart:typed_data' ||
        c.name == 'BytesBuilder' && c.enclosingLibrary.importUri.toString() == 'dart:_internal' ||
        c.name == 'Digest' && '${c.enclosingLibrary.importUri}'.startsWith('package:crypto/'));

/// package:crypto's `Hmac`, a value of its hash and key.
bool _isHmac(Class c) => c.name == 'Hmac' && '${c.enclosingLibrary.importUri}'.startsWith('package:crypto/');

const _hashBits = {'sha1': 160, 'sha224': 224, 'sha256': 256, 'sha384': 384, 'sha512': 512, 'md5': 128};

/// `[]` as Kernel writes it for the VM: a growable list of length 0, a
/// constant one, or an empty literal.
bool _isEmptyList(Expression? e) => switch (e) {
      StaticInvocation(:final target, :final arguments) =>
        target.enclosingClass?.name == '_GrowableList' &&
            arguments.positional.length == 1 &&
            arguments.positional.single is IntLiteral &&
            (arguments.positional.single as IntLiteral).value == 0,
      ListLiteral(:final expressions) => expressions.isEmpty,
      ConstantExpression(:final constant) =>
        constant is ListConstant && constant.entries.isEmpty,
      _ => false,
    };

/// [name] or a platform library's implementation of it (`_Set` in
/// dart:_compact_hash for a set literal).
bool _isCollection(Class c, String name) =>
    _isCore(c, name) ||
    (c.enclosingLibrary.importUri.isScheme('dart') && c.name.contains(name));

/// The locals a body changes: assigned, or the receiver of an operation that
/// changes a collection. Each is a `let ref`.
class _Mutated extends RecursiveVisitor {
  _Mutated({this.inPlaceOnly = false, this.names});

  /// Only the locals changed in place, not those assigned.
  final bool inPlaceOnly;

  /// Where a local is another name of a local ([_sameAs]), the library a
  /// change in place through it also reaches that local.
  final Library? names;
  final Set<VariableDeclaration> vars = {};

  @override
  void visitVariableSet(VariableSet node) {
    if (!inPlaceOnly) vars.add(node.variable);
    node.visitChildren(this);
  }

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    var r = node.receiver;
    // An element of a list or map changed in place changes what holds it.
    while (_mutators.contains(node.name.text)) {
      if (r is InstanceInvocation && r.name.text == '[]') {
        r = r.receiver;
      } else if (_viewedBy(r) case final list?) {
        r = list;
      } else if (r is NullCheck) {
        r = r.operand;
      } else {
        break;
      }
    }
    if (r is VariableGet && _mutators.contains(node.name.text)) {
      vars.add(r.variable);
      for (var v = r.variable;;) {
        final lib = names;
        if (lib == null) break;
        if (_sameAs(v, lib, null) case VariableGet(:final variable)) {
          vars.add(v = variable);
        } else {
          break;
        }
      }
    }
    if (r is InstanceInvocation &&
        r.name.text == 'putIfAbsent' &&
        r.receiver is VariableGet) {
      vars.add((r.receiver as VariableGet).variable);
    }
    node.visitChildren(this);
  }
}

const _mutators = {
  '[]=', 'add', 'addAll', 'remove', 'removeLast', 'insert', 'updateAll',
  'removeWhere', 'retainWhere', 'clear', 'update', 'putIfAbsent',
  // A BytesBuilder's.
  'addByte', 'takeBytes',
  // A StringBuffer's.
  'write', 'writeln', 'writeCharCode',
  // A ByteData view's, of the list it views.
  ..._byteDataSets,
};

/// What writes an integer through a `ByteData` view.
const _byteDataSets = {
  'setUint8', 'setInt8', 'setUint16', 'setInt16', 'setUint32', 'setInt32',
  'setUint64', 'setInt64',
};

/// The list [e] is a `ByteData` view of, as `list.buffer.asByteData()`
/// names it, or null.
Expression? _viewedBy(Expression e) => switch (e) {
      InstanceInvocation(name: Name(text: 'asByteData'), :final receiver, :final arguments)
          when arguments.positional.isEmpty && arguments.named.isEmpty =>
        switch (receiver) {
          InstanceGet(name: Name(text: 'buffer'), receiver: final list) => list,
          _ => null,
        },
      _ => null,
    };

/// The members the library assigns, on any receiver: a view class's field
/// among them is heap state, a map from object to value.
class _Writes extends RecursiveVisitor {
  final Set<Member> members = {};

  @override
  void visitInstanceSet(InstanceSet node) {
    members.add(node.interfaceTarget);
    node.visitChildren(this);
  }
}

/// The function literals a body holds as values, not as the argument of a
/// call.
class _Closures extends RecursiveVisitor {
  final List<FunctionExpression> found = [];

  @override
  void visitFunctionExpression(FunctionExpression node) {
    if (node.parent is! Arguments) found.add(node);
  }
}

/// Whether a local function's body calls it.
class _CallsItself extends RecursiveVisitor {
  final VariableDeclaration fn;
  bool found = false;
  _CallsItself(this.fn);

  @override
  void visitLocalFunctionInvocation(LocalFunctionInvocation node) {
    if (node.variable == fn) found = true;
    node.visitChildren(this);
  }
}

/// Whether a statement holds a `return`, which ends its procedure only
/// where it is the last thing translated (outside a loop it is a value).
class _Returns extends RecursiveVisitor {
  bool found = false;

  @override
  void visitReturnStatement(ReturnStatement node) => found = true;

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {}

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

bool _returns(Statement? s) {
  if (s == null) return false;
  final v = _Returns();
  s.accept(v);
  return v.found;
}

/// Whether [body] breaks to a label outside it.
bool _breaksOut(Statement body) {
  bool within(TreeNode? n) {
    for (; n != null; n = n.parent) {
      if (n == body) return true;
    }
    return false;
  }
  var out = false;
  body.accept(_Visit((n) {
    if (n is BreakStatement && !within(n.target)) out = true;
  }));
  return out;
}

/// Calls [f] on every node of a tree.
class _Visit extends RecursiveVisitor {
  final void Function(TreeNode) f;
  _Visit(this.f);

  @override
  void defaultTreeNode(TreeNode node) {
    f(node);
    node.visitChildren(this);
  }
}

/// Whether a statement breaks out of [label].
class _BreaksTo extends RecursiveVisitor {
  final LabeledStatement label;
  bool found = false;
  _BreaksTo(this.label);

  @override
  void visitBreakStatement(BreakStatement node) {
    if (node.target == label) found = true;
  }
}

bool _breaksTo(LabeledStatement s) {
  final v = _BreaksTo(s);
  s.body.accept(v);
  return v.found;
}

/// Whether a tree reads [variable].
class _Reads extends RecursiveVisitor {
  final VariableDeclaration variable;
  bool found = false;
  _Reads(this.variable);

  @override
  void visitVariableGet(VariableGet node) {
    if (node.variable == variable) found = true;
  }
}

/// A member with no code of the author's: abstract, a stub, or the
/// `_enumToString` the front end writes into every enum.
bool _generated(Procedure p) =>
    p.isAbstract ||
    p.isSynthetic ||
    p.isForwardingStub ||
    p.name.text == '_enumToString';

/// The variables a statement declares.
class _Declared extends RecursiveVisitor {
  final Set<VariableDeclaration> variables = {};

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    variables.add(node);
    super.visitVariableDeclaration(node);
  }
}

/// Whether a statement reads list [variable] and changes it only by setting
/// its elements, never its length.
class _LengthKept extends RecursiveVisitor {
  final VariableDeclaration variable;
  bool used = false, kept = true;

  /// The variable and the temporaries the front end binds it to, as it
  /// does for `l[i]++`.
  final Set<VariableDeclaration> watched;
  _LengthKept(this.variable) : watched = {variable};

  @override
  void visitVariableSet(VariableSet node) {
    if (watched.contains(node.variable)) kept = false;
    super.visitVariableSet(node);
  }

  @override
  void visitVariableGet(VariableGet node) {
    if (!watched.contains(node.variable)) return;
    used = true;
    final p = node.parent;
    if (p is VariableDeclaration &&
        p.initializer == node &&
        (p.name == null || p.name!.startsWith('#'))) {
      watched.add(p);
      return;
    }
    final ok = switch (p) {
      InstanceInvocation(:final receiver, :final name) =>
        receiver == node && (name.text == '[]' || name.text == '[]='),
      InstanceGet(:final receiver, :final name) => receiver == node &&
          const {'length', 'isEmpty', 'isNotEmpty', 'first', 'last'}
              .contains(name.text),
      _ => false,
    };
    if (!ok) kept = false;
  }
}

/// How many times a statement assigns [variable].
class _SetsOf extends RecursiveVisitor {
  final VariableDeclaration variable;
  int count = 0;
  _SetsOf(this.variable);

  @override
  void visitVariableSet(VariableSet node) {
    if (node.variable == variable) count++;
    super.visitVariableSet(node);
  }
}

/// Each translator's [Values.fieldBounds] of its target, worked out once.
final _boundsOf = Expando<List<String>>();

/// Whether code of class [c] lets `this` reach anything but [c]'s own
/// members, or makes a closure.
class _Confined extends RecursiveVisitor {
  final Class c;
  bool open = false;
  _Confined(this.c);

  bool _ownMember(Member? m) => m != null && m.enclosingClass == c;

  @override
  void visitThisExpression(ThisExpression node) {
    final p = node.parent;
    final ok = switch (p) {
      InstanceGet(:final receiver, :final interfaceTarget) => receiver == node && _ownMember(interfaceTarget),
      InstanceSet(:final receiver, :final interfaceTarget) => receiver == node && _ownMember(interfaceTarget),
      InstanceInvocation(:final receiver, :final interfaceTarget) => receiver == node && _ownMember(interfaceTarget),
      _ => false,
    };
    if (!ok) open = true;
  }

  @override
  void visitFunctionExpression(FunctionExpression node) => open = true;
  @override
  void visitFunctionDeclaration(FunctionDeclaration node) => open = true;
  @override
  void visitSuperMethodInvocation(SuperMethodInvocation node) => open = true;
  @override
  void visitSuperPropertyGet(SuperPropertyGet node) => open = true;
}

/// Whether field [field] is set anywhere but in a method of its own class
/// (a constructor's initializer aside).
class _FieldSets extends RecursiveVisitor {
  final Field field;
  bool outside = false;
  _FieldSets(this.field);

  @override
  void visitInstanceSet(InstanceSet node) {
    if (node.interfaceTarget == field) {
      TreeNode? at = node.parent;
      while (at != null && at is! Member) {
        at = at.parent;
      }
      if (at is! Procedure || at.enclosingClass != field.enclosingClass || at.isStatic) outside = true;
    }
    super.visitInstanceSet(node);
  }
}

/// Whether int field [f] is compared with the length of string field [g],
/// both read off `this`.
/// Whether one of [members] changes the length of the list in [g].
bool _lengthChanged(Field g, List<Member> members) {
  final v = _LengthChanges(g);
  for (final m in members) {
    m.accept(v);
  }
  return v.found;
}

class _LengthChanges extends RecursiveVisitor {
  final Field g;
  bool found = false;
  _LengthChanges(this.g);

  static const _resizers = {
    'add', 'addAll', 'remove', 'removeAt', 'removeLast', 'removeRange',
    'removeWhere', 'retainWhere', 'clear', 'insert', 'insertAll', 'replaceRange',
  };

  bool _isG(Expression e) => e is InstanceGet && e.receiver is ThisExpression && e.interfaceTarget == g;

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    if (_resizers.contains(node.name.text) && _isG(node.receiver)) found = true;
    super.visitInstanceInvocation(node);
  }

  @override
  void visitInstanceSet(InstanceSet node) {
    if (node.name.text == 'length' && _isG(node.receiver)) found = true;
    super.visitInstanceSet(node);
  }
}

class _ComparedWithLength extends RecursiveVisitor {
  final Field f, g;
  bool found = false;
  _ComparedWithLength(this.f, this.g);

  bool _isF(Expression e) => e is InstanceGet && e.receiver is ThisExpression && e.interfaceTarget == f;
  bool _isLength(Expression e) =>
      e is InstanceGet &&
      e.name.text == 'length' &&
      e.receiver is InstanceGet &&
      (e.receiver as InstanceGet).receiver is ThisExpression &&
      (e.receiver as InstanceGet).interfaceTarget == g;

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    if (const {'<', '<=', '>', '>='}.contains(node.name.text) && node.arguments.positional.length == 1) {
      final a = node.receiver, b = node.arguments.positional.single;
      if (_isF(a) && _isLength(b) || _isLength(a) && _isF(b)) found = true;
    }
    super.visitInstanceInvocation(node);
  }

  @override
  void visitEqualsCall(EqualsCall node) {
    if (_isF(node.left) && _isLength(node.right) || _isLength(node.left) && _isF(node.right)) found = true;
    super.visitEqualsCall(node);
  }
}

/// Every variable an expression reads./// Every variable an expression reads.
class _AllReads extends RecursiveVisitor {
  final Set<VariableDeclaration> variables = {};

  @override
  void visitVariableGet(VariableGet node) => variables.add(node.variable);
}

/// The variables a closure body reads from outside it, and whether it reads
/// `this`.
/// [v], bound to `m.putIfAbsent(key, ...)` of a map [m] the method made,
/// where the rest of [v]'s block changes the value only through [v] and
/// names neither [m] nor [v] otherwise, leaves by none of its statements
/// and the method catches nothing: the value as a local of its own, written
/// back to [m] at the key as it was read, after each statement that names
/// it. The map's entry and the value [v] names then agree at every
/// statement that reads either.
({VariableDeclaration map, List<Statement> after})? bucketOf(VariableDeclaration v) {
  if (!v.isFinal || v.isLate) return null;
  final init = v.initializer;
  if (init is! InstanceInvocation || init.name.text != 'putIfAbsent') return null;
  final owner = init.interfaceTarget.enclosingClass;
  if (owner == null || owner.name != 'Map' || !owner.enclosingLibrary.importUri.isScheme('dart')) return null;
  final m = init.receiver;
  if (m is! VariableGet || m.variable.parent is FunctionNode || m.variable.isLate) return null;
  final block = v.parent;
  if (block is! Block) return null;
  final after = block.statements.sublist(block.statements.indexOf(v) + 1);
  final scan = _BucketUses(v, m.variable);
  for (final st in after) {
    st.accept(scan);
  }
  if (!scan.fits || scan.breaks.any((b) => !scan.labels.contains(b.target))) return null;
  TreeNode? top = v;
  while (top != null && top is! Member) {
    top = top.parent;
  }
  final tries = _Tries();
  top?.accept(tries);
  if (tries.found) return null;
  return (map: m.variable, after: after);
}

class _Tries extends RecursiveVisitor {
  bool found = false;
  @override
  void visitTryCatch(TryCatch node) => found = true;
  @override
  void visitTryFinally(TryFinally node) => found = true;
}

/// Whether a bucket's [v] is read only as a receiver, outside closures, and
/// [map] not at all, by statements none of which leaves the block.
class _BucketUses extends RecursiveVisitor {
  _BucketUses(this.v, this.map);
  final VariableDeclaration v, map;
  final Set<LabeledStatement> labels = {};
  final List<BreakStatement> breaks = [];
  int closures = 0;
  bool fits = true;

  @override
  void visitVariableGet(VariableGet node) {
    if (node.variable == map) fits = false;
    if (node.variable != v) return;
    final p = node.parent;
    final asReceiver = (p is InstanceInvocation && p.receiver == node) ||
        (p is InstanceGet && p.receiver == node);
    if (!asReceiver || closures > 0) fits = false;
  }

  @override
  void visitVariableSet(VariableSet node) {
    if (node.variable == map || node.variable == v) fits = false;
    super.visitVariableSet(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    closures++;
    super.visitFunctionExpression(node);
    closures--;
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    closures++;
    super.visitFunctionDeclaration(node);
    closures--;
  }

  @override
  void visitLabeledStatement(LabeledStatement node) {
    labels.add(node);
    super.visitLabeledStatement(node);
  }

  @override
  void visitBreakStatement(BreakStatement node) {
    breaks.add(node);
  }

  @override
  void visitReturnStatement(ReturnStatement node) => fits = false;

  @override
  void visitContinueSwitchStatement(ContinueSwitchStatement node) => fits = false;

  @override
  void visitYieldStatement(YieldStatement node) => fits = false;

}

/// Whether a tree reads [v].
class _Uses extends RecursiveVisitor {
  _Uses(this.v);
  final VariableDeclaration v;
  bool found = false;
  @override
  void visitVariableGet(VariableGet node) {
    if (node.variable == v) found = true;
  }
}

class _Captures extends RecursiveVisitor {
  final Set<VariableDeclaration> declared = {};
  final List<VariableDeclaration> captured = [];
  bool self = false;

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    declared.add(node);
    node.visitChildren(this);
  }

  @override
  void visitVariableGet(VariableGet node) {
    if (!declared.contains(node.variable) &&
        !captured.contains(node.variable)) {
      captured.add(node.variable);
    }
  }

  @override
  void visitThisExpression(ThisExpression node) => self = true;

  /// A local function declared outside, inlined where it is called: what
  /// it captures, the closure does.
  final Set<FunctionDeclaration> _entered = {};

  @override
  void visitLocalFunctionInvocation(LocalFunctionInvocation node) {
    if (node.variable.parent case final FunctionDeclaration d
        when !declared.contains(node.variable) && _entered.add(d)) {
      declared
        ..addAll(d.function.positionalParameters)
        ..addAll(d.function.namedParameters);
      d.function.body?.accept(this);
    }
    node.visitChildren(this);
  }
}

/// The captured variables a closure reads only as narrowed to non-null:
/// with no read of its own unnarrowed, no test in the closure narrowed
/// them, so they were narrowed where the closure was made.
class _NarrowedReads extends RecursiveVisitor {
  _NarrowedReads(this.captured);
  final List<VariableDeclaration> captured;
  final Map<VariableDeclaration, bool> _all = {};

  Iterable<VariableDeclaration> get nonNull => [
        for (final v in captured)
          if (_all[v] ?? false) v,
      ];

  @override
  void visitVariableGet(VariableGet node) {
    final v = node.variable;
    if (v.type.nullability != Nullability.nullable || !captured.contains(v)) return;
    final narrowed = node.promotedType?.nullability == Nullability.nonNullable;
    _all[v] = (_all[v] ?? true) && narrowed;
  }
}

Map<String, String> readSpec(String path) {
  final out = <String, String>{};
  String? key;
  final buf = StringBuffer();
  for (final line in File(path).readAsLinesSync()) {
    final m = RegExp(r'^\(\*@\s*(.*?)\s*\*\)\s*$').firstMatch(line);
    if (m != null) {
      if (key != null) out[key] = buf.toString();
      key = m.group(1)!;
      final uses = RegExp(r'^(.*?) uses (.*)$').firstMatch(key);
      if (uses != null) {
        key = uses.group(1)!;
        out['uses $key'] = uses.group(2)!;
      }
      buf.clear();
    } else if (key != null) {
      buf.writeln(line);
    }
  }
  if (key != null) out[key] = buf.toString();
  return out;
}

/// What proposals in `invariants/` add to a translation.
extension Proposals on Translator {
  /// Loop [n]'s facts with no contract: what the translator keeps on its
  /// own ([kept]), and what a proposal adds (`proposed loop <method> <n>`),
  /// which the prover holds to the loop as it does any invariant. Where a
  /// spec gives the loop's invariant, a proposal does not apply.
  String loopFacts(int n, String kept) {
    if (spec['loop $method $n'] != null) return '';
    final key = 'proposed loop $method $n';
    final proposed = spec[key];
    if (proposed == null) return kept;
    usedProposals.add(key);
    return kept + proposed;
  }

  /// What a proposal says [p] returns (`proposed ensures <stem> <name>`):
  /// its own file proves it from its body, and every caller takes it.
  String proposedEnsures(Procedure p) {
    final key = 'proposed ensures ${stemOf(p)} ${specKey(p).split(' ').last}';
    final proposed = spec[key];
    if (proposed == null) return '';
    usedProposals.add(key);
    return proposed;
  }
}

/// The file a class's or a library's top-level members are proved in:
/// `<library>__<class>`, `_` for the top level.
String stemOf(Member m) => '${m.enclosingLibrary.importUri.pathSegments.last.replaceAll('.dart', '')}'
    '__${m.enclosingClass?.name ?? '_'}';

String specKey(Procedure p) {
  if (p.enclosingClass == null) return 'function ${memberIdent(p)}';
  return p.isGetter
      ? 'method get_${memberIdent(p)}'
      : 'method ${memberIdent(p)}';
}

/// [m]'s name in WhyML: its own, but a private one beside a public one of
/// the same name in its class or library is marked, so the two stay two.
String memberIdent(Member m) {
  final n = ident(m.name.text);
  // A method named as one of dart.mlw's functions would hide it.
  if (_preludeNames.contains(n)) return '${n}_m';
  if (!m.name.isPrivate) return n;
  // A class's private member is told apart from the library's functions too, which share its scope.
  final Iterable<Member> beside = [...?m.enclosingClass?.members, ...m.enclosingLibrary.members];
  return beside.any((o) => !o.name.isPrivate && ident(o.name.text) == n) ? '${n}_p' : n;
}

/// The fields code reads of its own object, and whether it uses that
/// object any other way (calls a method of it, passes it on).
class _SelfReads extends RecursiveVisitor {
  final fields = <Field>{};
  bool other = false;

  @override
  void visitInstanceGet(InstanceGet node) {
    final t = node.interfaceTarget;
    if (node.receiver is ThisExpression && t is Field) {
      fields.add(t);
      return;
    }
    super.visitInstanceGet(node);
  }

  @override
  void visitThisExpression(ThisExpression node) => other = true;
}

/// Whether code sets a field or a static, or calls a method that changes a
/// collection in place.
class _Changes extends RecursiveVisitor {
  bool changes = false;

  static const _mutators = {
    'add', 'addAll', 'remove', 'removeAt', 'removeLast', 'removeRange',
    'removeWhere', 'retainWhere', 'insert', 'insertAll', 'clear', '[]=',
    'putIfAbsent', 'update', 'updateAll', 'sort', 'shuffle', 'fillRange',
    'setAll', 'setRange', 'replaceRange', 'addEntries', 'addByte', 'takeBytes',
    ..._byteDataSets,
  };

  @override
  void visitInstanceSet(InstanceSet node) => changes = true;

  @override
  void visitStaticSet(StaticSet node) => changes = true;

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    if (_mutators.contains(node.name.text)) changes = true;
    super.visitInstanceInvocation(node);
  }

  @override
  void visitDynamicInvocation(DynamicInvocation node) => changes = true;
}

/// Whether a function's body returns from inside one of its loops.
class _ReturnInLoop extends RecursiveVisitor {
  bool found = false;
  int _depth = 0;

  void _loop(TreeNode node) {
    _depth++;
    node.visitChildren(this);
    _depth--;
  }

  @override
  void visitForStatement(ForStatement node) => _loop(node);

  @override
  void visitForInStatement(ForInStatement node) => _loop(node);

  @override
  void visitWhileStatement(WhileStatement node) => _loop(node);

  @override
  void visitDoStatement(DoStatement node) => _loop(node);

  @override
  void visitFunctionNode(FunctionNode node) {
    // A closure's returns are its own.
    final saved = _depth;
    _depth = 0;
    node.visitChildren(this);
    _depth = saved;
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    if (_depth > 0) found = true;
    node.visitChildren(this);
  }
}

/// Whether a static collection is only read: every use of it is the
/// receiver of a getter or of a call that changes nothing, or a loop's
/// source, so no code can change it in place or hand it on.
class _OnlyRead extends RecursiveVisitor {
  _OnlyRead(this.field, {this.setsOnly = false});
  final Field field;

  /// Only an assignment changes it: an object's, not a collection's.
  final bool setsOnly;
  bool changed = false;
  final Set<StaticGet> _reads = {};

  static Expression _root(Expression e) => switch (e) {
        NullCheck(:final operand) || AsExpression(:final operand) => _root(operand),
        _ => e,
      };

  void _read(Expression e) {
    final r = _root(e);
    if (r is StaticGet && r.target == field) _reads.add(r);
  }

  @override
  void visitInstanceGet(InstanceGet node) {
    _read(node.receiver);
    super.visitInstanceGet(node);
  }

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    // A cast is a view that writes through.
    if (!_Changes._mutators.contains(node.name.text) && node.name.text != 'cast') {
      _read(node.receiver);
    }
    super.visitInstanceInvocation(node);
  }

  @override
  void visitForInStatement(ForInStatement node) {
    _read(node.iterable);
    super.visitForInStatement(node);
  }

  @override
  void visitStaticSet(StaticSet node) {
    if (node.target == field) changed = true;
    super.visitStaticSet(node);
  }

  @override
  void visitStaticGet(StaticGet node) {
    if (!setsOnly && node.target == field && !_reads.contains(node)) changed = true;
  }
}

/// Whether [e], a collection field's value, is used up where it is read:
/// copied, or asked of without being kept, so no name of it outlives the
/// read.
bool _readOnce(Expression e) {
  final a = e.parent;
  final p = a is Arguments ? a.parent : a;
  if (p is StaticInvocation && p.arguments.positional.length == 1 && p.arguments.positional.single == e) {
    final c = p.target.enclosingClass;
    return c != null &&
        const {'List', 'Set', 'Map', 'LinkedHashMap', 'LinkedHashSet'}.contains(c.name) &&
        c.enclosingLibrary.importUri.isScheme('dart') &&
        const {'of', 'from', 'unmodifiable'}.contains(p.target.name.text);
  }
  if (p is InstanceInvocation && p.receiver == e) {
    return p.interfaceTarget.enclosingLibrary.importUri.isScheme('dart') &&
        const {'toList', 'toSet', 'contains', 'containsKey', 'join', 'indexOf'}.contains(p.name.text);
  }
  if (p is InstanceGet && p.receiver == e) {
    return p.interfaceTarget.enclosingLibrary.importUri.isScheme('dart') &&
        const {'length', 'isEmpty', 'isNotEmpty'}.contains(p.name.text);
  }
  return false;
}

/// Whether evaluating [e] runs no code that may throw: a constant, a
/// literal, or a collection or record literal of such.
bool _cannotThrow(Expression e) => switch (e) {
      ConstantExpression() || BasicLiteral() => true,
      ListLiteral(:final expressions) || SetLiteral(:final expressions) => expressions.every(_cannotThrow),
      MapLiteral(:final entries) => entries.every((x) => _cannotThrow(x.key) && _cannotThrow(x.value)),
      RecordLiteral(:final positional, :final named) =>
        positional.every(_cannotThrow) && named.every((n) => _cannotThrow(n.value)),
      StaticInvocation(:final target, :final arguments) => _compiledPattern(target, arguments),
      _ => false,
    };

/// A RegExp made of a constant pattern and constant flags that this VM,
/// whose engine the app runs on too, compiles: making it cannot throw.
bool _compiledPattern(Procedure target, Arguments arguments) {
  final c = target.enclosingClass;
  if (c == null || !_isCore(c, 'RegExp') || target.name.text.isNotEmpty ||
      arguments.positional.length != 1) {
    return false;
  }
  final p = _stringConstant(arguments.positional.single);
  final flags = <String, bool>{};
  for (final n in arguments.named) {
    switch (n.value) {
      case BoolLiteral(:final value) || ConstantExpression(constant: BoolConstant(:final value)):
        flags[n.name] = value;
      default:
        return false;
    }
  }
  if (p == null) return false;
  try {
    RegExp(p,
        multiLine: flags['multiLine'] ?? false,
        caseSensitive: flags['caseSensitive'] ?? true,
        unicode: flags['unicode'] ?? false,
        dotAll: flags['dotAll'] ?? false);
    return true;
  } on FormatException {
    return false;
  }
}

final _mayChange = Expando<bool>();

/// Whether running [node] may set a field or a static, change a collection
/// in place, or call code of the program that does: what a closure given to
/// it reads may then move between two of its calls. Code of the program
/// with no body here (an abstract method, an external one) may do anything.
bool mayChange(TreeNode node) {
  final found = _mayChangeFrom(node);
  if (node is Member) _mayChange[node] = found;
  return found;
}

bool _mayChangeFrom(TreeNode node) {
  final seen = <Member>{};
  final todo = <TreeNode>[node];
  while (todo.isNotEmpty) {
    final at = todo.removeLast();
    if (at is Member) {
      final known = _mayChange[at];
      if (known == true) return true;
      if (known == false || !seen.add(at)) continue;
      if (at is Procedure && at.function.body == null) return true;
    }
    final v = _ChangesOrCalls();
    at.accept(v);
    if (v.changes) return true;
    todo.addAll(v.calls);
  }
  return false;
}

class _ChangesOrCalls extends _Changes {
  final List<Member> calls = [];

  void _call(Member m) {
    if (!_sdk(m)) calls.add(m);
  }

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    _call(node.interfaceTarget);
    // A change of a collection only this code holds is one no callback sees.
    if (node.receiver case VariableGet(:final variable) when _keptHere(variable)) {
      node.visitChildren(this);
      return;
    }
    super.visitInstanceInvocation(node);
  }

  @override
  void visitInstanceGet(InstanceGet node) {
    if (node.interfaceTarget is Procedure) _call(node.interfaceTarget);
    super.visitInstanceGet(node);
  }

  @override
  void visitStaticInvocation(StaticInvocation node) {
    _call(node.target);
    super.visitStaticInvocation(node);
  }

  @override
  void visitStaticGet(StaticGet node) {
    if (node.target is Procedure) _call(node.target);
    super.visitStaticGet(node);
  }

  @override
  void visitSuperMethodInvocation(SuperMethodInvocation node) {
    if (node.interfaceTarget case final t?) _call(t);
    super.visitSuperMethodInvocation(node);
  }

  @override
  void visitConstructorInvocation(ConstructorInvocation node) {
    _call(node.target);
    super.visitConstructorInvocation(node);
  }
}

/// Whether [body] uses [v] only by calling it: a function parameter called
/// as code not seen is then never needed as a value, and is ghost.
bool onlyCalled(VariableDeclaration v, TreeNode? body) {
  var only = true;
  body?.accept(_Visit((n) {
    if (n is VariableGet && n.variable == v) {
      final p = n.parent;
      if (p is! FunctionInvocation || p.receiver != n) only = false;
    }
  }));
  return only;
}

final Expando<bool> _kept = Expando();

/// Whether local [v] holds a collection this function made and only reads
/// and changes in place: never passed on (but copied), captured, assigned
/// or viewed, so no other code reaches it while the function runs.
bool _keptHere(VariableDeclaration v) => _kept[v] ??= () {
      final fresh = switch (v.initializer) {
        ListLiteral() || SetLiteral() || MapLiteral() => true,
        // The front end's own list literal, or a copy the SDK makes.
        StaticInvocation(target: final Member target) || ConstructorInvocation(target: final Member target) =>
          const {'dart:core', 'dart:collection'}.contains(target.enclosingLibrary.importUri.toString()) &&
              const {'_GrowableList', 'List', 'Map', 'Set', 'LinkedHashMap', 'LinkedHashSet'}.contains(target.enclosingClass?.name) &&
              (target.name.text.startsWith('_literal') || const {'', 'of', 'from', 'filled', 'generate'}.contains(target.name.text)),
        _ => false,
      };
      if (!fresh) return false;
      TreeNode? scope = v.parent;
      while (scope != null && scope is! FunctionNode) {
        scope = scope.parent;
      }
      if (scope == null || v.parent == scope) return false;
      const reads = {'[]', 'contains', 'containsKey', 'indexOf', 'elementAt'};
      const gets = {'length', 'isEmpty', 'isNotEmpty', 'first', 'last'};
      bool fine(VariableGet n) => switch (n.parent) {
            InstanceInvocation(:final receiver, :final name) => receiver == n
                ? _Changes._mutators.contains(name.text) || reads.contains(name.text)
                : name.text == 'addAll',
            InstanceGet(:final receiver, :final name) => receiver == n && gets.contains(name.text),
            ForInStatement(:final iterable) => iterable == n,
            ReturnStatement() => true,
            _ => false,
          };
      var ok = true;
      void walk(TreeNode n, bool inClosure) {
        if (n is VariableSet && n.variable == v) ok = false;
        if (n is VariableGet && n.variable == v && (inClosure || !fine(n))) ok = false;
        final deeper = inClosure || n is FunctionExpression || n is FunctionDeclaration;
        n.visitChildren(_Children((c) => walk(c, deeper)));
      }
      walk((scope as FunctionNode).body ?? EmptyStatement(), false);
      return ok;
    }();

/// Calls [f] on each node it is given, not on their children.
class _Children extends RecursiveVisitor {
  final void Function(TreeNode) f;
  _Children(this.f);

  @override
  void defaultTreeNode(TreeNode node) => f(node);
}

/// The value a pattern caches, where [e] is its cache
/// (`#x#isSet ? #x : (#x#isSet = true, #x = value)`) and the value has no
/// effect and is the same each time it is read: a final variable, a record's
/// field, a core map's or list's read with constant arguments, a null test, or
/// another such cache. Read as the value itself, so the flags' branches, one per
/// read inside the pattern's `&&` chain, do not multiply the goals.
Expression? _cachedRead(ConditionalExpression e) {
  if (e case ConditionalExpression(
        condition: VariableGet(variable: final flag),
        then: VariableGet(variable: final cache),
        otherwise: Let(
          variable: VariableDeclaration(
            initializer: VariableSet(variable: final setFlag, value: BoolLiteral(value: true)),
          ),
          body: VariableSet(variable: final setCache, :final value),
        ),
      ) when flag == setFlag && cache == setCache && _sameEachRead(value)) {
    return value;
  }
  return null;
}

bool _sameEachRead(Expression e) {
  bool held(Expression x) => x is VariableGet && x.variable.isFinal && !x.variable.isLate;
  bool core(Member m) =>
      m.enclosingLibrary.importUri.toString() == 'dart:core' &&
      const {'Map', 'List'}.contains(m.enclosingClass?.name);
  return switch (e) {
    VariableGet() => held(e),
    RecordIndexGet(:final receiver) || RecordNameGet(:final receiver) => _sameEachRead(receiver),
    EqualsNull(:final expression) => _sameEachRead(expression),
    EqualsCall(:final left, :final right, :final interfaceTarget) =>
      interfaceTarget.enclosingLibrary.importUri.toString() == 'dart:core' &&
          const {'String', 'int', 'num', 'bool'}.contains(interfaceTarget.enclosingClass?.name) &&
          (left is BasicLiteral || left is ConstantExpression || _sameEachRead(left)) &&
          (right is BasicLiteral || right is ConstantExpression || _sameEachRead(right)),
    ConditionalExpression() => _cachedRead(e) != null,
    InstanceInvocation(:final receiver, :final arguments, :final interfaceTarget) =>
      _sameEachRead(receiver) &&
          core(interfaceTarget) &&
          arguments.named.isEmpty &&
          arguments.positional.every((a) => a is BasicLiteral || a is ConstantExpression || held(a)),
    InstanceGet(:final receiver, :final interfaceTarget) => _sameEachRead(receiver) && core(interfaceTarget),
    _ => false,
  };
}

/// The non-null int locals an expression reads.
class _IntsRead extends RecursiveVisitor {
  final Set<VariableDeclaration> variables = {};

  @override
  void visitVariableGet(VariableGet node) {
    final t = node.variable.type;
    if (t is InterfaceType && _isCore(t.classNode, 'int') && t.nullability == Nullability.nonNullable) {
      variables.add(node.variable);
    }
    super.visitVariableGet(node);
  }
}

/// The lists and strings, each a local or `this`'s field, a statement
/// indexes (`[]`, `[]=`, `codeUnitAt`) or reads the length of.
class _Indexed extends RecursiveVisitor {
  final List<Expression> receivers = [];

  bool _held(Expression r) =>
      r is VariableGet || r is InstanceGet && r.receiver is ThisExpression;

  bool _sized(Class? c) => c != null && (_isList(c) || _isCore(c, 'String'));

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    if (const {'[]', '[]=', 'codeUnitAt'}.contains(node.name.text) &&
        _sized(node.interfaceTarget.enclosingClass) &&
        _held(node.receiver)) {
      receivers.add(node.receiver);
    }
    super.visitInstanceInvocation(node);
  }

  @override
  void visitInstanceGet(InstanceGet node) {
    if (node.name.text == 'length' && _sized(node.interfaceTarget.enclosingClass) && _held(node.receiver)) {
      receivers.add(node.receiver);
    }
    super.visitInstanceGet(node);
  }
}

/// The locals a statement sets.
class _SetsIn extends RecursiveVisitor {
  final Set<VariableDeclaration> variables = {};

  @override
  void visitVariableSet(VariableSet node) {
    variables.add(node.variable);
    super.visitVariableSet(node);
  }
}
