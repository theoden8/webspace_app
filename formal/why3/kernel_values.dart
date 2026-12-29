// The translator's constants, equality, record values and the operator
// tables expr reads; part of that library, so its private names are shared.
part of 'kernel2why.dart';

const _intOps = {
  '+': 'B.add', '-': 'B.sub', '*': 'B.mul', '<': 'B.slt', '<=': 'B.sle',
  '>': 'B.sgt', '>=': 'B.sge', '&': 'B.bw_and', '|': 'B.bw_or',
  '^': 'B.bw_xor',
};

/// A Duration's microseconds in each unit a getter reads it in.
const _durationUnits = {
  'inMicroseconds': 1,
  'inMilliseconds': 1000,
  'inSeconds': 1000000,
  'inMinutes': 60000000,
  'inHours': 3600000000,
  'inDays': 86400000000,
};

/// A comparison in the code, a call to dart.mlw's: see int_lt there.
const _intCalls = {
  '<': 'int_lt', '<=': 'int_le', '>': 'int_gt', '>=': 'int_ge',
};

/// Where an await's writes go in a body still being translated.
const havocMark = '(havoc_await_ ())';

/// The SDK's classes outside what the translation models that a class may
/// hold: streams, timers, isolates, files, native handles, types.
bool _opaque(Class c) {
  final lib = c.enclosingLibrary.importUri;
  // Another package's object: its code is not seen, and package:crypto's
  // hashes are values of their own.
  if (lib.isScheme('package')) {
    return !const {'webspace', 'crypto', 'meta'}.contains(lib.pathSegments.first);
  }
  if (!lib.isScheme('dart')) return false;
  if (const {'async', 'ffi', 'io', 'isolate', '_http', 'ui'}.contains(lib.path)) return true;
  if (lib.path == 'math' && c.name == 'Random') return true;
  if (lib.path == 'convert' && c.name == 'Converter') return true;
  // Objects the code holds and hands on but reads nothing modeled of: what
  // is thrown, a function of no known type, a queue, a list of floats.
  if (lib.path == 'collection' && const {'Queue', 'ListQueue'}.contains(c.name)) return true;
  if (lib.path == 'typed_data' && c.name == 'Float64List') return true;
  return lib.path == 'core' &&
      const {
        'Type', 'StackTrace', 'Expando', 'WeakReference', 'Stopwatch', 'Symbol', 'Enum', //
        'Function', 'Record', 'Exception', 'Error', 'RangeError', 'StateError', 'UnsupportedError',
        'ArgumentError', 'FormatException', 'UriData',
      }.contains(c.name);
}

final _frozen = Expando<bool>();

/// A collection made where it is given, which no other name holds: what
/// code not seen does to it, nothing of the program reads.
bool _unnamed(Expression a) => switch (a) {
      ListLiteral() || SetLiteral() || MapLiteral() || ConstantExpression() => true,
      // A literal as the VM's lowering writes it.
      StaticInvocation(:final target) => target.enclosingClass?.name == '_GrowableList' &&
          (target.name.text.startsWith('_literal') || target.name.text.isEmpty),
      // A literal with collection elements, which the front end builds in a
      // block from a fresh one.
      BlockExpression(value: VariableGet(:final variable), :final body) =>
        body.statements.firstOrNull == variable && _unnamed(variable.initializer ?? NullLiteral()),
      // A fresh one the front end names once to keep the order arguments
      // are evaluated in (the call of a function a field holds).
      VariableGet(variable: VariableDeclaration(parent: final Let let) && final variable) =>
        variable.isFinal && _unnamed(variable.initializer ?? NullLiteral()) && _getsOf(let.body, variable) == 1,
      _ => false,
    };

int _getsOf(TreeNode node, VariableDeclaration v) {
  var n = 0;
  node.accept(_Visit((x) {
    if (x is VariableGet && x.variable == v) n++;
  }));
  return n;
}
final _onlyRead = Expando<bool>();
final _neverSet = Expando<bool>();
final _subclasses = Expando<Map<Class, List<Class>>>();

/// The classes that extend, implement or mix in [c] directly.
List<Class> _below(Class c) {
  final component = c.enclosingLibrary.enclosingComponent;
  if (component == null) return const [];
  final all = _subclasses[component] ??= () {
    final m = <Class, List<Class>>{};
    for (final l in component.libraries) {
      for (final k in l.classes) {
        for (final s in [k.supertype, k.mixedInType, ...k.implementedTypes]) {
          if (s != null) (m[s.classNode] ??= []).add(k);
        }
      }
    }
    return m;
  }();
  return all[c] ?? const [];
}
final _globalReads = Expando<bool>();

bool _fieldMoves(Field f) =>
    !f.isFinal || f.isLate || _changeable(f.type);

class _GlobalReads extends RecursiveVisitor {
  _GlobalReads(this.tr);
  final Translator tr;
  bool found = false;

  void _member(Member t) {
    if (!found && tr.readsGlobals(t)) found = true;
  }

  @override
  void visitStaticGet(StaticGet node) {
    final t = node.target;
    if (t is Field) {
      if (!t.isConst && (_fieldMoves(t) || !tr.frozenType(t.type, field: true))) found = true;
    } else {
      _member(t);
    }
  }

  @override
  void visitStaticInvocation(StaticInvocation node) {
    _member(node.target);
    super.visitStaticInvocation(node);
  }

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    if (!_sdk(node.interfaceTarget)) _member(node.interfaceTarget);
    super.visitInstanceInvocation(node);
  }

  @override
  void visitInstanceGet(InstanceGet node) {
    if (!_sdk(node.interfaceTarget) && node.interfaceTarget is Procedure) _member(node.interfaceTarget);
    super.visitInstanceGet(node);
  }

  @override
  void visitConstructorInvocation(ConstructorInvocation node) {
    if (!_sdk(node.target)) _member(node.target);
    super.visitConstructorInvocation(node);
  }
}

/// Whether an expression reads a variable of the program's other than its
/// member's object and parameters.
class _ReadsGlobal extends RecursiveVisitor {
  bool found = false;

  @override
  void visitStaticGet(StaticGet node) {
    final t = node.target;
    if (t is! Field || !(t.isConst || t.isFinal)) found = true;
    super.visitStaticGet(node);
  }

  @override
  void visitSuperPropertyGet(SuperPropertyGet node) => found = true;
}

bool _isUnawaited(Member t) =>
    t.name.text == 'unawaited' && t.enclosingLibrary.importUri == Uri.parse('dart:async');

/// Members of [_opaque] classes that may run the program's code before
/// they answer: a listener a sync controller calls.
const _opaqueRuns = {
  'StreamController': {'add', 'addError', 'close'},
  'StreamSink': {'add', 'addError', 'close'},
  'EventSink': {'add', 'addError', 'close'},
};

/// A future's members that wrap it in another, running what they are given
/// only once it completes, after the method's own code.
const _futureWraps = {'timeout', 'then', 'catchError', 'whenComplete'};

/// Whether [m], or a member that overrides it, asks of its caller by a
/// leading assert, which a call of code not seen would not prove.
bool _asksOfCaller(Member m) => [m, if (m.enclosingClass case final c?) ..._overrides(c, m.name)].any((x) {
      final body = x.function?.body;
      final leading = (body is Block ? body.statements : [?body])
          .takeWhile((s) => s is AssertStatement)
          .cast<AssertStatement>();
      return leading.any((a) => !_ownedElsewhere(a.condition));
    });

/// An assert whose fact another check owns: `LockOrder`'s, that no wait
/// closes a cycle, held as the code runs and by the walks, never a value
/// the caller's code decides.
bool _ownedElsewhere(Expression e) =>
    e is StaticInvocation &&
    e.target.enclosingClass?.name == 'LockOrder' &&
    e.target.enclosingLibrary.importUri.toString() == 'package:webspace/utils/concurrency.dart';

/// A method whose function parameters' calls, read as functions of their
/// arguments, meet code not seen: it is translated again with each call of
/// one as code not seen itself.
class _ParamsUnseen extends Unsupported {
  _ParamsUnseen() : super('a function parameter called where code not seen runs');
}

bool _paramsUnseen = false;

extension TranslateProcedure on Translator {
  /// [p]'s procedure: its function parameters called as functions of their
  /// arguments, or, where code not seen runs in it, as code not seen.
  String procedure(Procedure p, String clauses) {
    final mark = lifted.length;
    try {
      return procedureOnce(p, clauses);
    } on _ParamsUnseen {
      if (!specFree) rethrow;
      lifted.length = mark;
      liftedCalls.length = mark;
      _paramsUnseen = true;
      try {
        return procedureOnce(p, clauses);
      } finally {
        _paramsUnseen = false;
      }
    }
  }
}

class _ParamCalls extends RecursiveVisitor {
  _ParamCalls(this.params);
  final Set<VariableDeclaration> params;
  bool found = false;
  @override
  void visitFunctionInvocation(FunctionInvocation node) {
    if (node.receiver case VariableGet(:final variable) when params.contains(variable)) found = true;
    super.visitFunctionInvocation(node);
  }
}

class _WritesOuter extends RecursiveVisitor {
  final Set<VariableDeclaration> own = {};
  bool found = false;
  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    own.add(node);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitVariableSet(VariableSet node) {
    if (!own.contains(node.variable)) found = true;
    super.visitVariableSet(node);
  }
}

/// Members of [_opaque] classes that read the handle and run no code of the
/// program: a getter or call that answers, or a call that answers nothing.
const _opaqueReads = {
  'Timer': {'isActive', 'tick'},
  'StreamController': {'isClosed', 'hasListener', 'isPaused'},
  'StreamSubscription': {'isPaused'},
  'Completer': {'isCompleted', 'future'},
  'Stopwatch': {'elapsedMilliseconds', 'elapsedMicroseconds', 'elapsedTicks', 'isRunning'},
  'Random': {'nextBool', 'nextDouble'},
};
const _opaqueActs = {
  'Timer': {'cancel'},
  'Stopwatch': {'start', 'stop', 'reset'},
};

extension Values on Translator {
  /// With no contract, what a class's constructors make of its final
  /// fields holds of every instance, one constructor's facts or another's:
  /// each method requires it of `self`, and of a parameter whose class no
  /// other class may implement (final or base), or an extension's object,
  /// which is its own type's.
  String classInvariants(Procedure p) {
    final f = p.function;
    final out = StringBuffer();
    if (!p.isStatic && target != null) out.write(classInvariant(target!, receiver: 'self'));
    f.positionalParameters.forEach((v) => out.write(heldInvariant(v)));
    return out.toString();
  }

  /// The class invariant of [v]'s object, where its class is one no other
  /// class may implement (final or base) or [v] is an extension's object.
  String heldInvariant(VariableDeclaration v) {
    final extensionObject = switch (v.parent) {
      FunctionNode(parent: Procedure(isExtensionMember: true), :final positionalParameters) =>
        positionalParameters.firstOrNull == v,
      _ => false,
    };
    if (v.type case InterfaceType(classNode: final k, nullability: Nullability.nonNullable)
        when k.isFinal || k.isBase || extensionObject) {
      return classInvariant(k, receiver: varName(v));
    }
    return '';
  }

  String classInvariant(Class cls, {required String receiver}) {
    // A constructor that redirects runs another's initializers.
    final ctors = [
      for (final c in cls.constructors)
        if (!c.initializers.any((i) => i is RedirectingInitializer)) c,
    ];
    if (ctors.isEmpty || ctors.any((c) => c.isSynthetic)) return '';
    // Only a class held as a record of its fields has them to state.
    if (cls != target && !dataClasses.containsKey(cls)) return '';
    final each = [for (final c in ctors) constructed(c, receiver: receiver)];
    if (each.length == 1) return [for (final f in each.single) '  requires { $f }\n'].join();
    if (each.any((facts) => facts.isEmpty)) return '';
    return '  requires { ${each.map((facts) => '(${facts.join(' /\\ ')})').join(' \\/ ')} }\n';
  }

  /// What constructor [c] makes true of [receiver]'s final fields: what it
  /// asserts of those it sets from its parameters, and whether each it sets
  /// that may hold null does.
  List<String> constructed(Constructor c, {required String receiver}) {
    final fieldOf = <VariableDeclaration, Field>{
      for (final i in c.initializers.whereType<FieldInitializer>())
        if (i.value case VariableGet(:final variable) when i.field.isFinal)
          variable: i.field,
    };
    final out = <String>[];
    for (final i in c.initializers.whereType<FieldInitializer>()) {
      final f = i.field;
      if (!f.isFinal || f.isLate) continue;
      final read = '($receiver.${fieldName(f)})';
      if (!nullableAt(f.type)) {
        // A constant it sets, an enum's value among them, it holds.
        if (i.value case ConstantExpression(
            constant: IntConstant() || BoolConstant() || InstanceConstant(classNode: Class(isEnum: true)))) {
          final wasTerm = term;
          term = true;
          try {
            out.add('($read = ${expr(i.value)})');
          } on Unsupported {
            // Not a value the translation states.
          } finally {
            term = wasTerm;
          }
        }
        continue;
      }
      switch (i.value) {
        case NullLiteral():
          out.add('(is_none $read)');
        case VariableGet(:final variable) when !nullableAt(variable.type):
          out.add('(not (is_none $read))');
        case ConstantExpression(:final constant) when constant is! NullConstant:
          out.add('(not (is_none $read))');
        default:
      }
    }
    for (final a in c.initializers.whereType<AssertInitializer>()) {
      final saved = {for (final v in fieldOf.keys) v: names[v]};
      fieldOf.forEach((v, f) => names[v] = '($receiver.${fieldName(f)})');
      final wasTerm = term;
      term = true;
      try {
        final reads = _AllReads();
        a.statement.condition.accept(reads);
        if (!reads.variables.every(fieldOf.containsKey)) continue;
        out.add(expr(a.statement.condition));
      } on Unsupported {
        continue;
      } finally {
        term = wasTerm;
        saved.forEach((v, n) => n == null ? names.remove(v) : names[v] = n);
      }
    }
    return out;
  }

  /// A global another may set at any time, of a value type: any value of
  /// its type, or for a late one, the throw of a read before its first set.
  String? globalValue(Member t) {
    if (!specFree || term || t is! Field || !t.isStatic || t.isConst) return null;
    final ty = t.type.withDeclaredNullability(Nullability.nonNullable);
    final value = ty is InterfaceType &&
        (ty.classNode.isEnum ||
            _opaque(ty.classNode) ||
            const {'bool', 'int', 'String', 'double'}.contains(ty.classNode.name) &&
                ty.classNode.enclosingLibrary.importUri.toString() == 'dart:core');
    if (!value) return null;
    return firstRead(t, '(any ${type(t.type)})');
  }

  /// A static's first read runs its initializer, which may throw unless it
  /// is a constant; a late one with none throws until it is set.
  String firstRead(Field t, String value) {
    final init = t.initializer;
    if (t.isConst || (init == null && !t.isLate) || (init != null && _cannotThrow(init))) {
      return value;
    }
    if (term) throw Unsupported('a static read in a closure that may run its initializer');
    return '(if any bool then raise DartThrow else $value)';
  }

  /// A write of a static that [globalValue] reads as any value: what it
  /// writes, as the assignment's value.
  String? globalWrite(StaticSet e) {
    if (!specFree || term) return null;
    final t = e.target;
    if (t is! Field || t.isConst) return null;
    final ty = t.type.withDeclaredNullability(Nullability.nonNullable);
    final value = ty is InterfaceType &&
        (ty.classNode.isEnum ||
            _opaque(ty.classNode) ||
            const {'bool', 'int', 'String', 'double'}.contains(ty.classNode.name) &&
                ty.classNode.enclosingLibrary.importUri.toString() == 'dart:core');
    return value ? expr(e.value) : null;
  }

  /// A read of an opaque handle answers any value of its type; an act on
  /// one answers nothing. Both evaluate the receiver first.
  String? opaqueMember(Class owner, Member t, Expression receiver, {required DartType answer}) {
    if (!specFree || !_opaque(owner)) return null;
    final name = t.name.text;
    // A field of a handle's own runs no code of the program to read.
    final reads = (t is Field && !t.isStatic) || (_opaqueReads[owner.name]?.contains(name) ?? false);
    final acts = _opaqueActs[owner.name]?.contains(name) ?? false;
    // Any other getter is code not seen, as a call on a handle is.
    if (!reads && !acts) return t is Procedure && t.isGetter ? unseenCall([receiver], answer: answer) : null;
    final r = expr(receiver);
    if (acts) return '(let _ = $r in ())';
    return '(let _ = $r in any ${type(answer)})';
  }

  /// A call on an opaque handle given values of the SDK's, which reaches no
  /// code of the program: a zone's value, or a random int below its bound,
  /// which must lie in 1 to 2^32, as a RangeError is a bug.
  String? opaqueCall(Class owner, InstanceInvocation e) {
    if (!specFree || !_opaque(owner)) return null;
    final pos = e.arguments.positional;
    if (e.arguments.named.isNotEmpty || pos.length != 1 || !Core._sdkValue(typeOf(pos.single))) {
      return _handleCall(e);
    }
    final r = expr(e.receiver);
    final a = expr(pos.single);
    switch ((owner.name, e.name.text)) {
      case ('Zone', '[]'):
        return '(let _ = $r in let _ = $a in any ${type(typeOf(e))})';
      case ('Random', 'nextInt'):
        final n = temps++;
        return '(let _ = $r in let max_$n = $a in '
            'assert { B.slt B.zeros max_$n /\\ B.sle max_$n ${bv(1 << 32)} }; '
            'any B.t ensures { B.sle B.zeros result /\\ B.slt result max_$n })';
    }
    return _handleCall(e);
  }

  /// `s.indexOf(re, start)`: a start within the string, as a RangeError is
  /// a bug, then no match or an index from the start on.
  String reIndexFrom(InstanceInvocation e) {
    final n = temps++;
    final pos = e.arguments.positional;
    return '(let s_$n = ${expr(e.receiver)} in let _ = ${expr(pos[0])} in let st_$n = ${expr(pos[1])} in '
        'assert { B.sle B.zeros st_$n /\\ B.sle st_$n (str_length s_$n) }; '
        'let r_$n = any B.t in if B.sle st_$n r_$n && B.sle r_$n (str_length s_$n) then r_$n else B.ones)';
  }

  /// A new object of another package's: code not seen.
  String? handleNew(ConstructorInvocation e, Class cls) {
    if (!specFree || term || !_opaque(cls) || !cls.enclosingLibrary.importUri.isScheme('package')) return null;
    final given = [...e.arguments.positional, for (final n in e.arguments.named) n.value];
    if (given.any((a) => _changeable(typeOf(a)) && !_unnamed(a))) throw Unsupported('a collection given to code not seen');
    // A closure it is given runs whenever its code does: proved apart.
    final evals = given.map((x) => 'let _ = ${x is FunctionExpression ? lambda(x) : expr(x)} in ').join();
    return '($evals let _ = $havocMark in if any bool then raise DartThrow else any ${type(typeOf(e))})';
  }

  /// Any other call on a handle: code not seen, given no function, which
  /// may run code the app registered with it (a listener of a sync
  /// controller), so what an await may change has changed.
  String? _handleCall(InstanceInvocation e) {
    final given = [
      e.receiver,
      ...e.arguments.positional,
      for (final n in e.arguments.named) n.value,
    ];
    // A closure it is given runs whenever that code runs it, so its body is
    // proved apart, in any state ([lambda] lifts it).
    final closures = given.whereType<FunctionExpression>().map((fe) => 'let _ = ${lambda(fe)} in ').join();
    final call = unseenCall(given, answer: typeOf(e));
    return closures.isEmpty ? call : '($closures$call)';
  }

  /// Whether what [m] of view class [c] answers can change while the code
  /// holds the object, by code it does not see: across an await or a call
  /// out. Such a member is a heap map, which an await gives any value. A
  /// computed getter's map would not follow the code's own writes of the
  /// fields it reads, so that read is refused.
  bool movesUnseen(Class c, Member m) {
    if (!specFree) return false;
    if (m is Field) return _fieldMoves(m);
    final fields = [
      for (Class? k = c; k != null && !k.enclosingLibrary.importUri.isScheme('dart'); k = k.superclass)
        ...k.fields.where((f) => !f.isStatic),
    ];
    if (!fields.any((f) => _fieldMoves(f) || !frozenType(f.type, field: true)) &&
        !readsGlobals(m)) {
      return false;
    }
    final reads = _SelfReads();
    if (m is Procedure) m.function.body?.accept(reads);
    if (fields.any((f) => written.contains(f) && (reads.other || reads.fields.contains(f)))) {
      throw Unsupported('a computed getter of an object the code changes');
    }
    return true;
  }

  /// Whether a value of [t] stays the same while it is held: a value of the
  /// SDK's, an enum, or an object of the app's whose fields are all final
  /// and frozen and which no class extends. As a field a collection is not
  /// frozen, since its owner can change it in place; as an argument it is
  /// its value at the call.
  bool frozenType(DartType t, {required bool field}) => switch (t) {
        NeverType() || NullType() || VoidType() => true,
        ExtensionType() => frozenType(t.extensionTypeErasure, field: field),
        RecordType(:final positional, :final named) => [...positional, ...named.map((n) => n.type)]
            .every((x) => frozenType(x, field: field)),
        InterfaceType(classNode: final c, :final typeArguments)
            when c.enclosingLibrary.importUri.isScheme('dart') =>
          !_opaque(c) &&
              (!field || !_changeableClass(c)) &&
              typeArguments.every((x) => frozenType(x, field: false)),
        InterfaceType(classNode: final c) => frozenClass(c),
        _ => false,
      };

  bool frozenClass(Class c) {
    if (c.isEnum) return true;
    if (_frozen[c] case final known?) return known;
    _frozen[c] = true;
    // The program is whole, so the classes below are all known.
    var ok = _below(c).every(frozenClass);
    for (Class? k = c; ok && k != null && !k.enclosingLibrary.importUri.isScheme('dart'); k = k.superclass) {
      ok = k.fields.every((f) => f.isStatic || !_fieldMoves(f) && frozenType(f.type, field: true));
    }
    return _frozen[c] = ok;
  }

  /// Whether [m]'s code reads state that can change while its receiver and
  /// arguments stay the same: a static that is not a frozen constant, the
  /// clock, the SDK's handles, or a member of the app that does. A member
  /// with no body is unknown code, so it does; a cycle does not.
  bool readsGlobals(Member m) {
    if (_globalReads[m] case final known?) return known;
    if (m.enclosingLibrary.importUri.isScheme('dart')) {
      final c = m.enclosingClass;
      return _globalReads[m] = c != null && _opaque(c) || m.name.text == 'now' && c?.name == 'DateTime';
    }
    _globalReads[m] = false;
    final body = m is Procedure ? m.function.body : m is Constructor ? m.function.body : null;
    if (m is Procedure && body == null) return _globalReads[m] = true;
    final v = _GlobalReads(this);
    if (m is Constructor) m.initializers.forEach((i) => i.accept(v));
    body?.accept(v);
    if (m is Field) m.initializer?.accept(v);
    return _globalReads[m] = v.found;
  }

  /// A call no translated code stands for, with no contract: a member of
  /// another of the app's objects that is not read-only, one of a handle that
  /// may run a listener, or a future's wrapper. The first two are code the
  /// method cannot see, as [callbackCall] is; a wrapper answers a future
  /// and runs what it is given later. A closure given to any of them that
  /// sets a variable outside it is refused, since nothing would show it.
  String? callOut(InstanceInvocation e, Class owner, Member t) {
    final given = [...e.arguments.positional, for (final n in e.arguments.named) n.value];
    for (final a in given.whereType<FunctionExpression>()) {
      final w = _WritesOuter();
      a.accept(w);
      if (w.found) throw Unsupported('a closure that sets a variable given to code not seen');
    }
    final values = given.where((a) => a is! FunctionExpression && typeOf(a) is! FunctionType);
    final name = t.name.text;
    if (_sdk(t)) {
      if (owner.name == 'Future' && _futureWraps.contains(name)) {
        final evals = [e.receiver, ...values].map((x) => 'let _ = ${expr(x)} in ').join();
        return '($evals any ${type(typeOf(e))})';
      }
      if (_opaque(owner) && (_opaqueRuns[owner.name]?.contains(name) ?? false)) {
        return unseenCall([e.receiver, ...given], answer: typeOf(e));
      }
      return null;
    }
    if (t is! Procedure || t.isSetter) return null;
    // A collection given to the app's member is one the alias check holds
    // as kept: never read again by its own name once code not seen ran,
    // and a field's is given any value with this object's other fields.
    if (_asksOfCaller(t)) return askedCallOut(e, t);
    return unseenCall([e.receiver, ...given], answer: typeOf(e), kept: true);
  }

  /// [callOut] of a member whose leading asserts, or those of a member
  /// that overrides it, ask of its caller: each argument evaluated once in
  /// order, then every such assert over the values it was given and the
  /// object it was called on, as the caller's to prove, then code not seen.
  /// An assert that reads more than those is refused.
  String askedCallOut(InstanceInvocation e, Member t) {
    const refused = 'a call out to a member that asks of its caller';
    if (term) throw Unsupported(refused);
    final pos = e.arguments.positional;
    final named = {for (final n in e.arguments.named) n.name: n.value};
    final bound = <Expression, String>{};
    final self = 'cr_${temps++}';
    final lets = StringBuffer('let $self = ${expr(_beforeRun(e.receiver))} in ');
    final f0 = t.function!;
    final at = {
      for (final (i, a) in pos.indexed) a: f0.positionalParameters[i].type,
      for (final MapEntry(:key, :value) in named.entries) value: f0.namedParameters.firstWhere((p) => p.name == key).type,
    };
    for (final a in [...pos, ...named.values]) {
      if (a is FunctionExpression) continue;
      final n = 'ca_${temps++}';
      bound[a] = n;
      // Each at the type the member takes it as, which its asserts read.
      lets.write('let $n = ${exprAs(_beforeRun(a), at[a]!)} in ');
    }
    final asks = <String>[];
    for (final m in [t, if (t.enclosingClass case final c?) ..._overrides(c, t.name)]) {
      final f = m.function;
      if (f == null) continue;
      final body = f.body;
      final leading = (body is Block ? body.statements : [?body])
          .takeWhile((st) => st is AssertStatement)
          .cast<AssertStatement>()
          .where((a) => !_ownedElsewhere(a.condition));
      final given = <VariableDeclaration, Expression?>{
        for (final (i, v) in f.positionalParameters.indexed) v: i < pos.length ? pos[i] : null,
        for (final v in f.namedParameters) v: named[v.name],
      };
      for (final a in leading) {
        final reads = _AllReads();
        a.condition.accept(reads);
        final own = _ReadsGlobal();
        a.condition.accept(own);
        if (own.found ||
            !reads.variables.every((v) =>
                given[v] != null && bound.containsKey(given[v]) && typeOf(given[v]!) is! FunctionType)) {
          throw Unsupported(refused);
        }
        final saved = {for (final v in reads.variables) v: names[v]};
        final savedCtx = ctx;
        for (final v in reads.variables) {
          names[v] = bound[given[v]]!;
        }
        final wasTerm = term;
        term = true;
        thisName = self;
        try {
          ctx = StaticTypeContext(m, env);
          asks.add('assert { ${expr(a.condition)} }; ');
        } finally {
          term = wasTerm;
          thisName = null;
          ctx = savedCtx;
          saved.forEach((v, n) => n == null ? names.remove(v) : names[v] = n);
        }
      }
    }
    final ty = type(typeOf(e));
    return '($lets${asks.join()}let _ = $havocMark in if any bool then raise DartThrow else '
        '${ty == 'unit' ? '()' : 'any $ty'})';
  }

  /// A timer or a future made of [given]: a new handle, any of its type.
  /// What it is given to run runs after the method's own code or at an
  /// await, where what it can change already holds any value; a closure
  /// that sets a variable outside it is refused, since an await keeps the
  /// method's variables.
  String later(List<Expression> given, {required DartType answer}) {
    for (final a in given.whereType<FunctionExpression>()) {
      final w = _WritesOuter();
      a.accept(w);
      if (w.found) throw Unsupported('a closure that sets a variable given to code not seen');
    }
    final evals = given
        .where((a) => a is! FunctionExpression)
        .map((x) => 'let _ = ${expr(_beforeRun(x))} in ')
        .join();
    return '($evals any ${type(answer)})';
  }

  /// What of [x] runs as it is given: a method torn off runs only when
  /// called, where its object's fields already hold any value, so only
  /// its receiver is evaluated.
  Expression _beforeRun(Expression x) => switch (x) {
        InstanceTearOff(:final receiver) => receiver,
        StaticTearOff() ||
        ConstantExpression(constant: StaticTearOffConstant()) =>
          NullLiteral(),
        _ => x,
      };

  /// Code not seen run with [given] evaluated first: what an await may
  /// change has changed, and it answers any value or throws. A collection
  /// given to it could be changed in place, which a value cannot show.
  /// A getter of another class of the app's, whose answer may move: code
  /// not seen, its own body proved apart. One that answers a collection is
  /// refused, as the object would hold what the caller changes.
  String otherGet(InstanceGet e, Class? owner, Member t) {
    if (specFree && !term && owner != null && t is Procedure && t.isGetter &&
        !owner.enclosingLibrary.importUri.isScheme('dart') &&
        !_changeable(typeOf(e))) {
      return unseenCall([e.receiver], answer: typeOf(e));
    }
    throw Unsupported('get of ${owner?.name}.${t.name.text}');
  }

  /// A static function of Flutter's framework: code not seen. Its asserts
  /// check the framework's own state (a ScaffoldMessenger above the
  /// context), which the app cannot name, and it reaches the engine.
  String? frameworkCall(StaticInvocation e) {
    final lib = e.target.enclosingLibrary.importUri;
    if (!specFree || !lib.isScheme('package')) return null;
    final package = lib.pathSegments.first;
    if (package != 'flutter' && !package.startsWith('flutter_')) return null;
    final given = [NullLiteral(), ...e.arguments.positional, for (final n in e.arguments.named) n.value];
    final closures = given.whereType<FunctionExpression>().map((fe) => 'let _ = ${lambda(fe)} in ').join();
    return '($closures${unseenCall(given, answer: typeOf(e))})';
  }

  /// A call of a superclass's member another package wrote (a State's
  /// `initState`): code not seen, given this.
  String otherExpr(Expression e) {
    if (e is SuperMethodInvocation && specFree && !term) {
      if (e.interfaceTarget.enclosingClass case final c? when _opaque(c)) {
        final given = [ThisExpression(), ...e.arguments.positional, for (final n in e.arguments.named) n.value];
        final closures = given.whereType<FunctionExpression>().map((fe) => 'let _ = ${lambda(fe)} in ').join();
        return '($closures${unseenCall(given, answer: typeOf(e))})';
      }
    }
    throw Unsupported('expression ${e.runtimeType}');
  }

  /// A static of another package's object, or of its library, is code not
  /// seen: it may throw, and answers any value of its type.
  String staticElse(Member t) {
    final c = t.enclosingClass;
    final lib = t.enclosingLibrary.importUri;
    final foreign = c != null
        ? _opaque(c)
        : lib.isScheme('package') && !const {'webspace', 'crypto', 'meta'}.contains(lib.pathSegments.first);
    if (!specFree || term || !foreign) throw Unsupported('static get ${t.name.text}');
    return unseenCall(const [], answer: t.getterType);
  }

  String unseenCall(List<Expression> given, {required DartType answer, bool kept = false}) {
    if (!kept && given.skip(1).any((a) => _changeable(typeOf(a)) && !_unnamed(a))) {
      throw Unsupported('a collection given to code not seen');
    }
    final t = type(answer);
    final evals = given
        .where((a) => a is! FunctionExpression)
        .map((x) => 'let _ = ${expr(_beforeRun(x))} in ')
        .join();
    return '($evals let _ = $havocMark in if any bool then raise DartThrow else '
        '${t == 'unit' ? '()' : 'any $t'})';
  }

  /// [p]'s body with the writes [havocMark] stands for. A function parameter
  /// is called as a function of its arguments; where code not seen runs, or
  /// [p] changes what a closure given for it may read ([mayChange]), that
  /// is refused.
  String withHavoc(Procedure p, String body) {
    final params = {...p.function.positionalParameters, ...p.function.namedParameters};
    final calls = _ParamCalls(params);
    p.function.body?.accept(calls);
    if (calls.found && !_paramsUnseen && (body.contains(havocMark) || (specFree && mayChange(p)))) {
      throw _ParamsUnseen();
    }
    if (!body.contains(havocMark)) return body;
    return body.replaceAll(havocMark, awaitHavoc(self: !p.isStatic));
  }

  /// Whether a collection of type [t] holds what a copy taking [args] does.
  bool sameArgs(DartType t, List<DartType> args) {
    if (t is! InterfaceType || t.typeArguments.length != args.length) return false;
    for (var i = 0; i < args.length; i++) {
      if (type(t.typeArguments[i]) != type(args[i])) return false;
    }
    return true;
  }

  /// What a return gives back: in an async body, a future returned is
  /// awaited first.
  String returnedValue(Expression v) {
    final t = typeOf(v);
    final r = returnType!;
    if (specFree &&
        ((t is InterfaceType &&
                const {'Future', 'FutureOr'}.contains(t.classNode.name) &&
                t.classNode.enclosingLibrary.importUri == Uri.parse('dart:async') &&
                !(r is InterfaceType && r.classNode == t.classNode)) ||
            (t is FutureOrType && r is! FutureOrType))) {
      final w = type(r);
      return '(let _ = ${expr(v)} in let _ = $havocMark in ${w == 'unit' ? '()' : 'any $w'})';
    }
    // A void function's arrow body: its value is dropped.
    if (r is VoidType &&
        t is! VoidType &&
        (v is StaticInvocation || v is StaticSet || v is Let || (v is InstanceInvocation && v.name.text != '[]='))) {
      return '(let _ = ${expr(v)} in ())';
    }
    return exprAs(v, r);
  }

  /// A constant at the type it is read as: an object of a class below a
  /// family's root, read as the root, is the root's value.
  String typedConstant(Constant c, DartType at) {
    if (c is InstanceConstant) {
      final own = InterfaceType(c.classNode, Nullability.nonNullable);
      if (isObject(at) && !isObject(own)) return upcast(constant(c), from: own, to: at);
    }
    return constant(c);
  }

  /// A call of a function value. With a contract, a function of its
  /// arguments. With none, it is code the method cannot see running now:
  /// what an await may change has changed, and it answers any value or
  /// throws. A collection given to it could be changed in place, which a
  /// value cannot show, so that is refused.
  String callbackCall(FunctionInvocation e) {
    final named = [...e.arguments.named]..sort((a, b) => a.name.compareTo(b.name));
    final given = [...e.arguments.positional, for (final n in named) n.value];
    if (!specFree) {
      if (e.functionType?.returnType is VoidType) throw Unsupported('a call of a callback');
      final args = given.map(expr);
      return '(${expr(e.receiver)} ${args.isEmpty ? '()' : args.join(' ')})';
    }
    if (term) throw Unsupported('a call of a callback in a closure');
    final r = e.receiver;
    if (r is VariableGet && r.variable.parent is FunctionNode && !_paramsUnseen) {
      // The function given may be a closure that throws; within a closure,
      // the call of that closure is where it does.
      final args = given.map(expr);
      final call = '(${expr(r)} ${args.isEmpty ? '()' : args.join(' ')})';
      return inClosure ? call : '(if any bool then raise DartThrow else $call)';
    }
    // A function a static holds (a test's seam): code not seen, its first
    // read run first.
    if (r case StaticGet(target: final Field f) when f.type is FunctionType) {
      return '(let _ = ${firstRead(f, '()')} in ${unseenCall([NullLiteral(), ...given], answer: typeOf(e))})';
    }
    return unseenCall([e.receiver, ...given], answer: typeOf(e));
  }

  /// An assignment whose value is read, as the front end's pattern lowering
  /// reads one: the value assigned, at its own type, which the variable's
  /// may hold another way (an object).
  /// A record's named field. A field a view of the record leaves an object
  /// (a pattern's match) is typed by the record it was made as, the WhyML
  /// type both share ([recordType]): its value held as that object.
  String recordField(RecordNameGet e) {
    final r = recordType(e.receiverType);
    final read = '(${expr(e.receiver)}).${r}_${ident(e.name)}';
    final viewed = e.receiverType.named.firstWhere((f) => f.name == e.name).type;
    final own = records[r]?['${r}_${ident(e.name)}'];
    if (!specFree || !isObject(viewed) || own == null || own == type(viewed)) return read;
    // Cast back at once to the record's own field type: that value.
    final p = e.parent;
    if (p is AsExpression && type(p.type) == own) return read;
    if (!nullableAt(viewed)) return '(obj_poly $read)';
    return own.startsWith('(option ') || own.startsWith('option ')
        ? '(match $read with None -> None | Some v_up -> Some (obj_poly v_up) end)'
        : '(Some (obj_poly $read))';
  }

  String setRead(VariableSet e) {
    final x = varName(e.variable);
    final vt = typeOf(e.value);
    if (!specFree || type(vt) == type(e.variable.type)) return '(begin $x <- ${exprAs(e.value, e.variable.type)}; $x end)';
    final v = VariableDeclaration(null, type: vt);
    final n = names[v] = 'vs_${temps++}';
    final get = VariableGet(v)..parent = e;
    return '(let $n = ${expr(e.value)} in begin $x <- ${exprAs(get, e.variable.type)}; $n end)';
  }

  /// What a catch clause reads of what was thrown: with no contract, any
  /// value of the type it catches, and any stack trace; with one, refused.
  String caught(Catch c, Iterable<VariableDeclaration> read) {
    final binds = StringBuffer();
    for (final (v, t) in [(c.exception, c.guard), (c.stackTrace, null)]) {
      if (v == null || !read.contains(v)) continue;
      if (!specFree) throw Unsupported('a catch that reads what was thrown');
      binds.write('let ${varName(v)} = any ${type(t ?? v.type)} in ');
    }
    return binds.toString();
  }

  /// `unawaited(f)`: f runs to its first await now, and the rest at any
  /// later time, so after it anything an await may change has changed.
  String unawaitedCall(Expression future) =>
      '(let _ = ${expr(future)} in let _ = $havocMark in ())';

  /// [c]'s record; with [mutable] null, a field is mutable where the code
  /// may change it (not final, late, or a collection changed in place).
  String recordDecl(Class c, {required bool? mutable}) {
    bool changes(Field f) => mutable ?? (!f.isFinal || f.isLate || isCollection(f.type));
    final own = c.fields.where((f) => !f.isStatic).toList();
    if (own.any(changes) &&
        own.any((f) => RegExp('\\b${recordName(c)}\\b').hasMatch(type(f.type)))) {
      // WhyML takes no recursive type with a field that changes.
      throw Unsupported('a class that holds one of its own and changes');
    }
    final fields = own.map((f) =>
        '${changes(f) ? 'mutable ' : ''}'
        '${fieldName(f)} : ${type(f.type)};');
    final bounds = mutable == null && c == target ? fieldBounds(c) : const <String>[];
    final witness = _witnessOf[c] != null && bounds.isNotEmpty ? [_witnessOf[c]!] : [
      for (final f in own)
        '${fieldName(f)} = ${bounds.any((b) => b.startsWith('B.sle B.zeros ${fieldName(f)} ') || b.startsWith('B.t\'int ${fieldName(f)} <= ')) ? 'B.zeros' : 'any ${type(f.type)}'}',
    ];
    // A bound by a list's length is unsigned, and a test of the field
    // against it is a word's: they meet where two numbers' values are equal,
    // which this library alone states, the pairwise form being too costly
    // for every goal.
    final byList = bounds.any((b) => b.contains('<= S.length'));
    return 'type ${recordName(c)} = {\n  ${fields.join('\n  ')}\n}\n'
        '${bounds.map((b) => '  invariant { $b }\n').join()}'
        '${bounds.isEmpty ? '' : '  by { ${witness.join('; ')} }\n'}'
        '${byList ? '  lemma uint_equal: forall a b: B.t [B.t\'int a, B.t\'int b]. B.t\'int a = B.t\'int b -> a = b\n' : ''}';
  }

  /// With no contract, the bounds of [c]'s own record that hold of every
  /// object of it: a private int field that starts at 0, set only by [c]'s
  /// methods, between 0 and the length of a final string or bytes field it
  /// is compared with. Why3 holds each method of [c] to it as a type
  /// invariant; it needs no subclass, no async member and no closure in
  /// [c], and `this` only reaching [c]'s own members, so no other code can
  /// run on an object while one of its methods has it out of bounds.
  List<String> fieldBounds(Class c) => [for (final b in _fieldBounds(c)) b.replaceAll('%', '')];

  /// [fieldBounds] of the target as the loops of its own methods keep
  /// them: a loop that calls on its object leaves them to the type
  /// invariant, which Why3 does not carry around a loop.
  String selfBounds() {
    final m = _member;
    final c = target;
    if (c == null || m is! Procedure || m.isStatic || m.enclosingClass != c) return '';
    return _fieldBounds(c).map((b) => '    invariant { ${b.replaceAll('%', 'self.')} }\n').join();
  }

  List<String> _fieldBounds(Class c) => _boundsOf[this] ??= _boundsFor(c);

  List<String> _boundsFor(Class c) {
    // A class translated again without its bounds drops a proposed
    // invariant with them, as it was meant to.
    if (spec.containsKey('no bounds') && spec.containsKey('proposed invariant')) {
      usedProposals.add('proposed invariant');
    }
    if (!specFree || spec.containsKey('no bounds') || c.isAbstract || c.isEnum || _subtyped(c)) {
      return const [];
    }
    final members = <Member>[
      ...c.procedures.where((p) => !p.isStatic),
      ...c.constructors,
      ...c.fields.where((f) => !f.isStatic),
    ];
    if (c.procedures.any((p) => !p.isStatic && p.function.asyncMarker != AsyncMarker.Sync)) {
      return const [];
    }
    final shut = _Confined(c);
    for (final m in members) {
      m.accept(shut);
    }
    if (shut.open) return const [];
    bool isCoreType(DartType t, String name) =>
        t is InterfaceType && t.nullability == Nullability.nonNullable && _isCore(t.classNode, name);
    final own = c.fields.where((f) => !f.isStatic).toList();
    final out = <String>[];
    for (final f in own) {
      if (f.isFinal || f.isLate || !f.name.isPrivate || !isCoreType(f.type, 'int')) continue;
      final starts = c.constructors.where((k) => !k.initializers.any((i) => i is RedirectingInitializer)).every((k) {
        final set = [for (final i in k.initializers) if (i is FieldInitializer && i.field == f) i.value];
        final v = set.isEmpty ? f.initializer : set.single;
        return v is IntLiteral && v.value == 0 ||
            v is ConstantExpression && v.constant is IntConstant && (v.constant as IntConstant).value == 0;
      });
      if (!starts) continue;
      final sets = _FieldSets(f);
      c.enclosingLibrary.accept(sets);
      if (sets.outside) continue;
      for (final g in own) {
        final t = g.type;
        // A string, or bytes, whose length nothing can change; or a private
        // list of [c]'s whose length none of its members changes.
        final length = !g.isFinal || g.isLate || t is! InterfaceType || t.nullability != Nullability.nonNullable
            ? null
            : _isCore(t.classNode, 'String')
                ? 'B.sle %${fieldName(f)} (str_length %${fieldName(g)})'
                : t.classNode.name == 'Uint8List' && t.classNode.enclosingLibrary.importUri.toString() == 'dart:typed_data'
                    ? 'B.t\'int %${fieldName(f)} <= S.length %${fieldName(g)}'
                    : null;
        // A list's in its length alone, which no signed comparison hides from
        // Z3: below a length, it is a signed int too (`list_small`).
        if (length == null && t is InterfaceType && _isList(t.classNode) && g.isFinal && !g.isLate &&
            t.nullability == Nullability.nonNullable && g.name.isPrivate && !_lengthChanged(g, members)) {
          final compared = _ComparedWithLength(f, g);
          for (final m in members) {
            m.accept(compared);
          }
          if (compared.found) out.add('B.t\'int %${fieldName(f)} <= S.length %${fieldName(g)}');
          continue;
        }
        if (length == null) continue;
        final compared = _ComparedWithLength(f, g);
        for (final m in members) {
          m.accept(compared);
        }
        if (!compared.found) continue;
        out.add('B.sle B.zeros %${fieldName(f)} /\\ $length');
      }
    }
    // What a proposal says holds of every object of [c] (`proposed
    // invariant`), held to its methods with the bounds above, and dropped
    // with them where one leaves it unproved.
    if (spec['proposed invariant'] case final proposed?) {
      usedProposals.add('proposed invariant');
      final names = [for (final f in own) fieldName(f)];
      String held(String clause) => clause.replaceAllMapped(
          RegExp('(?<![.\\w\'])(${names.join('|')})\\b'), (m) => '%${m[1]}');
      for (final m in RegExp(r'^\s*invariant \{(.*)\}\s*$', multiLine: true).allMatches(proposed)) {
        out.add(held(m[1]!.trim()));
      }
      if (RegExp(r'^\s*by \{(.*)\}\s*$', multiLine: true).firstMatch(proposed) case final by?) {
        _witnessOf[c] = by[1]!.trim();
      }
    }
    return out;
  }

  /// `await e`: e runs, then any other code may run before it answers, so
  /// what that code can reach (this object's fields, the program's static
  /// collections, other objects' fields) holds any value after, as does
  /// the answer. [havocMark] stands for those writes until the method's
  /// body is whole and they are known.
  String awaited(Expression e, Expression operand) {
    final t = type(typeOf(e));
    return '(let _ = ${expr(operand)} in let _ = $havocMark in '
        '${t == 'unit' ? '()' : 'any $t'})';
  }

  /// The writes [havocMark] stands for in a body, with [self] or without.
  String awaitHavoc({required bool self}) {
    final writes = [
      // An enum's fields are its constants, never written.
      if (self && !target!.isEnum)
        for (final f in target!.fields)
          if (!f.isStatic && (!f.isFinal || f.isLate || isCollection(f.type)))
            '(self.${fieldName(f)} <- any ${type(f.type)})',
      for (final m in foreignMethods.entries)
        if (RegExp(r'mutable (\w+)_v : (.*) }').firstMatch(m.value) case final c?)
          '(${m.key}.${c[1]}_v <- any ${c[2]})',
      for (final h in heap.entries)
        for (final f in h.value.entries)
          '(${f.key} <- any (map ${isFamily(h.key) ? 'dobject' : recordName(h.key)} ${f.value}))',
    ];
    return writes.isEmpty ? '()' : '(${writes.join('; ')})';
  }

  /// An SDK class a value is held as and never looked into: an abstract
  /// type, so only the code that reads into one fails to translate.
  String opaqueType(Class c) {
    final n = 'opaque_${ident(c.name)}';
    opaques.add(n);
    return n;
  }

  String constant(Constant c) {
    if (c is NullConstant) return 'None';
    if (c is IntConstant) return bv(c.value);
    if (c is DoubleConstant) return '(dbl_lit ${stringLit(c.value.toString())})';
    if (c is BoolConstant) return '${c.value}';
    if (c is StringConstant) return stringLit(c.value);
    if ((c is SymbolConstant || c is TypeLiteralConstant) && specFree && !term) {
      // Some symbol or type: no name of one is kept.
      return '(any ${type(c.getType(ctx!))})';
    }
    if (c is InstanceConstant) {
      final cls = c.classNode;
      if (cls.isEnum) {
        type(InterfaceType(cls, Nullability.nonNullable));
        for (final entry in c.fieldValues.entries) {
          final v = entry.value;
          if (entry.key.asField.name.text == '_name' && v is StringConstant) {
            return enumCtor(cls, v.value);
          }
        }
        throw Unsupported('enum constant without a name');
      }
      // A handle the SDK makes once (`gzip`): one of its kind, of which
      // every read answers any value.
      if (specFree && !term && _opaque(cls)) return '(any ${opaqueType(cls)})';
      if (_isCore(cls, 'Duration')) {
        final us = c.fieldValues.values.single;
        if (us is IntConstant) return bv(us.value);
        throw Unsupported('constant Duration');
      }
      if (!isDataClass(cls) &&
          c.fieldValues.isEmpty &&
          !isFamily(cls) &&
          cls != target) {
        // A constant of a class with no fields: one value of its view type,
        // the same wherever it is named.
        final t = type(InterfaceType(cls, Nullability.nonNullable));
        if (!views.containsKey(cls)) throw Unsupported('constant ${cls.name}');
        fieldless.add(t);
        return 'k_$t';
      }
      if (specFree && !term && isView(cls) && !isFamily(cls) && cls.typeParameters.isEmpty) {
        // A constant object of a class the code knows by its members: one
        // of its type whose fields read as the constant's. A value the
        // translation cannot state as a term is left unsaid.
        final t = type(InterfaceType(cls, Nullability.nonNullable));
        final facts = <String>[];
        for (final MapEntry(key: ref, value: v) in c.fieldValues.entries) {
          final m = viewMember(cls, ref.asField);
          if (m.onHeap) throw Unsupported('constant ${cls.name}');
          term = true;
          try {
            facts.add('${m.name} result = ${constantAs(v, ref.asField.type)}');
          } on Unsupported {
            // Not a value the translation states.
          } finally {
            term = false;
          }
        }
        if (facts.isEmpty) return '(any $t)';
        // Declared, not made: the program made the object, so no proof
        // that one exists is owed.
        final name = 'konst_${ident(cls.name).toLowerCase()}_${foreignMethods.length}';
        foreignMethods[name] = 'val $name () : $t ensures { ${facts.join(' /\\ ')} }';
        return '($name ())';
      }
      if (!isDataClass(cls)) throw Unsupported('constant ${cls.name}');
      if (c.fieldValues.isEmpty) throw Unsupported('constant ${cls.name}');
      type(InterfaceType(cls, Nullability.nonNullable));
      final parts = <String>[];
      c.fieldValues.forEach((ref, v) {
        parts.add('${fieldName(ref.asField)} = ${constantAs(v, ref.asField.type)}');
      });
      return '{ ${parts.join('; ')} }';
    }
    if (!term) {
      if (c is MapConstant) {
        return c.entries.fold('(map_empty ())', (m, x) =>
            '(map_set $m ${constantAs(x.key, c.keyType)} ${constantAs(x.value, c.valueType)})');
      }
      if (c is SetConstant && c.entries.isEmpty) return '(set_empty ())';
    }
    if (c is ListConstant) {
      return c.entries.reversed.fold(
          'S.empty', (s, x) => '(S.cons ${constantAs(x, c.typeArgument)} $s)');
    }
    if (!term && c is SetConstant) {
      final items = c.entries.reversed.fold(
          'S.empty', (s, x) => '(S.cons ${constantAs(x, c.typeArgument)} $s)');
      return '(set_add_seq (set_empty ()) $items)';
    }
    if (c is RecordConstant) return recordConstant(c, c.recordType);
    throw Unsupported('constant ${c.runtimeType}');
  }

  /// The record constant [c] as a value of the record type [as].
  String recordConstant(RecordConstant c, RecordType as) {
    final r = recordType(as);
    if (c.positional.isNotEmpty) {
      return '(${[
        for (var i = 0; i < c.positional.length; i++)
          constantAs(c.positional[i], as.positional[i]),
      ].join(', ')})';
    }
    final parts = [
      for (final f in as.named)
        '${r}_${ident(f.name)} = ${constantAs(c.named[f.name]!, f.type)}',
    ];
    return '{ ${parts.join('; ')} }';
  }

  /// [c] where a value of type [to] is expected: a non-null value in a
  /// nullable place is `Some`.
  String constantAs(Constant c, DartType to) {
    // A record constant where a record of a class's type parameters is
    // asked for: made at that type, each field held as an object.
    if (specFree && c is RecordConstant && to is RecordType && to.nullability == Nullability.nonNullable &&
        recordType(to) != recordType(c.recordType)) {
      return recordConstant(c, to);
    }
    var s = constant(c);
    if (c is NullConstant) return s;
    if (specFree && to is TypeParameterType && to.parameter.declaration is Class && ctx != null) {
      return boxed(s, from: c.getType(ctx!), to: to);
    }
    if (c is InstanceConstant &&
        (!c.classNode.isEnum || specFree) &&
        isObject(to) &&
        !isFamily(c.classNode)) {
      // A constant of one of the app's classes where its family or Object
      // is asked for.
      s = '(obj_${objTag(InterfaceType(c.classNode, Nullability.nonNullable))} $s)';
    } else if (isObject(to) &&
        (c is StringConstant || c is IntConstant || c is BoolConstant || c is DoubleConstant) &&
        ctx != null) {
      // A string, number or bool where an object is asked for: held as one.
      s = '(obj_${objTag(c.getType(ctx!))} $s)';
    }
    if (to.nullability != Nullability.nullable) return s;
    return '(Some $s)';
  }

  List<Expression> args0(InstanceInvocation e) => e.arguments.positional;

  /// Dart `==`: values of one type, a non-null side compared with a
  /// nullable one as `Some`.
  String equality(Expression left, Expression right) {
    final lt = typeOf(left), rt = typeOf(right);
    // An int against a double compares their numeric values, which the
    // model's two types do not share: some answer.
    final kinds = {for (final t in [lt, rt]) type(t.withDeclaredNullability(Nullability.nonNullable))};
    if (kinds.length == 2 && kinds.containsAll(const {'B.t', 'ddouble'})) {
      if (term) throw Unsupported('an int compared with a double');
      return '(let _ = ${expr(left)} in let _ = ${expr(right)} in any bool)';
    }
    final nullable = lt.nullability == Nullability.nullable ||
        rt.nullability == Nullability.nullable;
    final to = nullable
        ? (lt.nullability == Nullability.nullable ? lt : rt)
        : lt;
    final l = exprAs(left, to), r = exprAs(right, to);
    if (term) return '($l = $r)';
    final base = type(to.withDeclaredNullability(Nullability.nonNullable));
    final String eq;
    if (base == 'B.t') {
      eq = 'B.eq';
    } else if (base == 'bool') {
      eq = 'eqb';
    } else if (base == 'dstring') {
      eq = 'eq_str';
    } else if (enums.containsValue(base)) {
      eq = 'eq_$base';
    } else if (specFree) {
      // Another class's `==`, which may be its own: some answer, or a
      // throw, after both sides are worked out.
      return '(let _ = $l in let _ = $r in '
          'if any bool then raise DartThrow else any bool)';
    } else {
      throw Unsupported('equality on $base');
    }
    if (!nullable) return '($eq $l $r)';
    return '(match $l, $r with None, None -> true '
        '| Some a_, Some b_ -> $eq a_ b_ | _ -> false end)';
  }

  /// [v], of type [from], as a value of [to]: wrapped where only [to] is
  /// nullable.
  String _widened(String v, DartType from, DartType to) {
    if (from is NullType && to.nullability == Nullability.nullable) return 'None';
    if (declared(from) == declared(to)) return v;
    if (from.nullability == Nullability.nonNullable &&
        to.nullability == Nullability.nullable &&
        declared(from.withDeclaredNullability(Nullability.nullable)) ==
            declared(to)) {
      return '(Some $v)';
    }
    throw Unsupported('a record field of another type');
  }

  /// The record [e] made as a value of the record type [as].
  String recordLiteral(RecordLiteral e, RecordType as) {
    final r = recordType(as);
    if (e.positional.isNotEmpty) {
      return '(${[
        for (var i = 0; i < e.positional.length; i++)
          exprAs(e.positional[i], as.positional[i]),
      ].join(', ')})';
    }
    final parts = [
      for (final n in e.named)
        '${r}_${ident(n.name)} = '
            '${exprAs(n.value, as.named.firstWhere((f) => f.name == n.name).type)}',
    ];
    return '{ ${parts.join('; ')} }';
  }

  String recordType(RecordType t) {
    if (t.positional.isNotEmpty) {
      // A record of positional fields alone is a tuple, of one its field.
      if (t.named.isNotEmpty) throw Unsupported('positional record');
      if (t.positional.length == 1) return declared(t.positional.single);
      return '(${t.positional.map(declared).join(', ')})';
    }
    final names = t.named.map((f) => f.name).toList();
    final base = 'r_${names.map(ident).join('_')}';
    final shape = <String, String>{
      for (final f in t.named)
        if (!(f.type is InterfaceType &&
            _isCore((f.type as InterfaceType).classNode, 'Object')))
          ident(f.name): declared(f.type),
    };
    // Records of one set of names whose fields differ in type (a field
    // nullable in one) are WhyML types of their own: the first met keeps
    // the plain name.
    for (var k = 0;; k++) {
      final name = k == 0 ? base : '${base}_$k';
      final known = records[name];
      final mine = {
        for (final f in shape.entries) '${name}_${f.key}': f.value,
      };
      if (known == null) {
        records[name] = mine;
        return name;
      }
      if (mine.entries.every((f) => (known[f.key] ?? f.value) == f.value)) {
        // A field one of them leaves untyped (an Object) takes the other's.
        known.addAll(mine);
        return name;
      }
    }
  }

  /// Whether [from] is a class of the app's, or a list of one, where
  /// another class of the app's is asked.
  bool _subclassAt(DartType from, DartType to) {
    if (from is! InterfaceType || to is! InterfaceType) return false;
    final f = from.classNode, t = to.classNode;
    if (_isList(f) && _isList(t) && from.typeArguments.length == 1 &&
        to.typeArguments.length == 1) {
      return _subclassAt(from.typeArguments.single, to.typeArguments.single);
    }
    bool app(Class c) => !c.enclosingLibrary.importUri.isScheme('dart');
    if (!app(f) || !app(t) || f == t) return false;
    // A handle where another is asked for is some handle ([_handleBelow]).
    if (specFree && _opaque(f) && _opaque(t)) return false;
    const non = Nullability.nonNullable;
    return type(from.withDeclaredNullability(non)) != type(to.withDeclaredNullability(non));
  }
}

extension Finally on Translator {
  /// `try { body } finally { fin }`: [fin] runs as the body ends, whether it
  /// runs off its end, returns or throws. A return in the body raises its
  /// value to the try, which runs [fin] and then leaves the method with it.
  String tryFinally(TryFinally s, {required List<Statement> rest, required String Function() end}) {
    if (yielded != null || returnBreaks != null || _breaksOut(s.body) ||
        _returns(s.finalizer) || _breaksOut(s.finalizer)) {
      throw Unsupported('statement TryFinally');
    }
    final ex = 'Fin_${returnExceptions.length}';
    final held = type(returnType!);
    // An exception's type is one type: a generic method's answer is none.
    if (held.contains("'")) throw Unsupported('a return through finally of a generic type');
    returnExceptions.add('exception $ex $held');
    final outer = returnRaise;
    returnRaise = ex;
    final body = seq([s.body], end: () => '()');
    returnRaise = outer;
    String fin() => seq([s.finalizer], end: () => '()');
    final leave = outer != null ? '(raise ($outer v_))' : '(return v_)';
    return '(let _ = try $body with $ex v_ -> begin let _ = ${fin()} in $leave end '
        '| DartThrow -> begin let _ = ${fin()} in raise DartThrow end end in '
        'let _ = ${fin()} in ${seq(rest, end: end)})';
  }

  /// `this.f = v`: the write, and where its value is read, the value
  /// written, as its own type.
  String ownFieldWrite(InstanceSet e, Field t) {
    type(t.type);
    final parent = e.parent;
    TreeNode? fn = parent;
    while (fn != null && fn is! FunctionNode) {
      fn = fn.parent;
    }
    if (parent is ExpressionStatement ||
        parent is ForStatement ||
        (parent is ReturnStatement && fn is FunctionNode && fn.returnType is VoidType)) {
      return '(self.${fieldName(t)} <- ${exprAs(e.value, t.type)})';
    }
    final vt = type(typeOf(e.value)), ft = type(t.type);
    final put = ft == vt ? 'set_v' : ft == '(option $vt)' ? '(Some set_v)' : null;
    if (put == null) throw Unsupported('a field write read as another type');
    return '(let set_v = ${expr(e.value)} in begin self.${fieldName(t)} <- $put; set_v end)';
  }
}
