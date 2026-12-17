// Translates a subset of Dart Kernel (.dill) into WhyML (Why3), for
// formal/why3/check.sh. Reads package:kernel at the SDK tag of the Dart that
// compiled the .dill, whose AST it follows.
//
// Usage:
//   dart kernel2why.dart translate <file.dill> <library-uri> <Class|-> <spec.mlw>
//   dart kernel2why.dart coverage  <file.dill> <library-uri-prefix>
//
// What it takes, and as what (dart:core's part is formal/why3/dart.mlw):
//   int                 bv.BV64, wrapping as the VM does
//   bool, enum          bool, a variant type
//   String              an opaque dstring, known by equality and literals
//   T?                  option T; a promoted use is `unwrap`, which Why3
//                       proves is Some
//   Map<K, V>, Set<T>   map K (option V), map T bool, held by value: a
//                       collection in a field is the class's own, read and
//                       changed only as the receiver of its operations
//   List<T>, Iterable<T> seq.Seq's seq T: iterated, `any`, `map`,
//                       `indexWhere`, `where(...).firstOrNull`, `isEmpty`,
//                       `isNotEmpty`, `length`, `first`, `[]`, `take`,
//                       `skip`; a local one built by `add`, `addAll`, and a
//                       map's by `putIfAbsent(k, () => []).add(x)`
//   a class whose fields are all final and set from its constructor's
//                       parameters: an immutable record
//   another class of the app: an abstract type, each member the code
//                       reads a function of the object, each field the
//                       library assigns a map from objects held in a global
//                       (`writes` names it); a constructor call a fresh
//                       object, contracted by the spec's `new <Class>`
//   a Dart record       a Why3 record named by its fields
//   Uri, DateTime       abstract types read through dart.mlw
//   the class translated: a record of mutable fields, `self` in its methods
//   throw               raise DartThrow, which a contract must list
//   a closure           as the argument of a Map or List operation that
//                       takes one, its body, pure, stated in that call's
//                       contract; as a parameter, a mapping; returned, a
//                       record of what it captures with an `apply_<method>`,
//                       contracted by the spec's `closure <method>`
//   a local function    inlined at each call; one that calls itself a
//                       `let rec` over the method's state
// Statements: blocks, if/else, return, locals (mutable ones `let ref`, an
// unset one `any`), field and local assignment, expression statements,
// labels and their breaks (an exception each, as a switch lowers to),
// `for (x in list)`, a `for` over its indices, a C-style `for` (a `while`
// with its updates after the body), and `while`, with a `return` inside a
// loop Why3's `return`. An `assert`, and a constructor's assert initializer,
// raises DartAssert, which no contract lists, so Why3 proves it holds.
// A statement sequence becomes
// an expression in continuation style:
//   if (c) { A; return x; } B; return y;   =>   if c then (A; x) else (B; y)
// A non-null value where a nullable one is expected is `Some`. Everything else
// is reported as unsupported, by reason.
//
// Locals keep their Dart names; one Kernel made (a lowered collection
// literal's, a pattern's) is `tmp_<k>`, k counting them through the method.
//
// A static const int of the class or library becomes a logic constant of the
// same name, so a contract reads the code's value instead of restating it.
//
// The spec file attaches contracts by name, and names what is translated:
//   (*@ preamble *)    WhyML after the types and constants (predicates, ...)
//   (*@ create *)      the class's no-argument constructor, with its clauses
//   (*@ method m *)    a method of the class (get_m for a getter), and its
//                      requires/ensures/raises/writes clauses
//   (*@ function f *)  a top-level function of the library, and its clauses
//   (*@ loop m n *)    the invariant of method m's n-th loop (from 1), which
//                      reads the index as `i_<n>` and the list as `s_<n>`
//   (*@ assert m n *)  ghost code run before method m's n-th assert (from
//                      1): the lemma calls its proof takes
//   (*@ local m f *)   the clauses of method m's local function f, one that
//                      calls itself, translated as a `let rec`
//   (*@ lemmas g *)    lemmas, ghost functions and their proofs, in a module
//                      Lemmas_g of their own
//   (*@ epilogue *)    WhyML appended at the end of the module
// A section's key may end in `uses g1 g2 ...`: a method or lemma group sees
// only the lemma groups it names. Each method is a module Method_m of its
// own, over the types, constants and preamble (module <Class>Defs), the
// groups it uses and the contracts of the methods it calls, so a lemma one
// method needs does not slow the proof of another.
// Only what the spec names is translated, with what it calls.

import 'dart:io';

import 'package:kernel/class_hierarchy.dart';
import 'package:kernel/core_types.dart';
import 'package:kernel/kernel.dart';
import 'package:kernel/type_environment.dart';
import 'package:kernel/visitor.dart';

class Unsupported implements Exception {
  final String reason;
  Unsupported(this.reason);
  @override
  String toString() => reason;
}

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

bool _isList(Class c) => _isCore(c, 'List') || _isCore(c, 'Iterable');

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
  final Set<VariableDeclaration> vars = {};

  @override
  void visitVariableSet(VariableSet node) {
    vars.add(node.variable);
    node.visitChildren(this);
  }

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    final r = node.receiver;
    if (r is VariableGet && _mutators.contains(node.name.text)) {
      vars.add(r.variable);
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
  'removeWhere',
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

/// The variables a closure body reads from outside it, and whether it reads
/// `this`.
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
}

class Translator {
  final Library library;
  final Class? target;
  final Map<Class, String> dataClasses = {};
  final Map<Field, String> fieldNames = {};
  final Set<Procedure> usedProcs = {};
  final Map<Class, String> enums = {};
  final Map<String, String> strings = {};
  final List<String> closureVals = [];

  /// An app class the translated code reads and does not translate: an
  /// abstract type of objects, each member read a function of the object
  /// (name to type), and each field the library assigns a map from object
  /// to value, the heap ([heap], name to type).
  final Map<Class, Map<String, String>> views = {};
  final Map<Class, Map<String, String>> heap = {};

  /// The members the library assigns.
  late final Set<Member> written = () {
    final w = _Writes();
    library.accept(w);
    return w.members;
  }();

  /// A view class's constructors the code calls, each a val.
  final Set<Constructor> constructed = {};

  /// Dart record types by their field names: the Why3 record's name and
  /// its fields' types.
  final Map<String, Map<String, String>> records = {};

  /// Local functions, inlined at each call.
  final Map<VariableDeclaration, FunctionNode> localFunctions = {};

  /// Local functions that call themselves: a `let rec` each, contracted by
  /// the spec's `(*@ local <method> <name> *)`.
  final Set<VariableDeclaration> recursive = {};
  final Set<VariableDeclaration> inlining = {};

  /// A function literal the method returns: its captured variables and the
  /// apply function the spec's `(*@ closure m *)` contracts.
  final List<String> closureTypes = [];
  final List<String> applies = [];
  String? closureType;
  final Map<LabeledStatement, int> labels = {};
  final Map<String, String> spec;
  static TypeEnvironment? _env;
  StaticTypeContext? ctx;
  DartType? returnType;
  String method = '';
  int loops = 0;
  int asserts = 0;
  int temps = 0;
  int loopDepth = 0;

  /// Each local's name, fixed at its declaration.
  final Map<VariableDeclaration, String> names = {};
  Set<VariableDeclaration> mutable = {};

  /// Inside a closure body: a logic term, not a program expression.
  bool term = false;

  Translator(this.library, this.target, [this.spec = const {}]);

  TypeEnvironment get env {
    final c = library.enclosingComponent!;
    final core = CoreTypes(c);
    return _env ??= TypeEnvironment(core, ClassHierarchy(c, core));
  }

  void enter(Member m) => ctx = StaticTypeContext(m, env);

  String recordName(Class c) => ident(c.name);

  String initials(Class c) =>
      c.name.replaceAll(RegExp(r'[^A-Z]'), '').toLowerCase();

  /// A local Kernel made (no name, or a `#` or `:` one) is `tmp_<k>`, k
  /// counting them in the order the method meets them.
  String varName(VariableDeclaration v) => names.putIfAbsent(v, () {
        final dart = v.name;
        if (dart == null || dart.startsWith('#') || dart.startsWith(':')) {
          return 'tmp_${temps++}';
        }
        var n = ident(dart);
        if (fieldNames.values.contains(n)) n = '${n}_';
        return n;
      });

  /// A class whose fields are all final and set straight from parameters of
  /// its one generative constructor becomes an immutable record.
  bool isDataClass(Class c) {
    if (c == target) return false;
    final fields = c.fields.where((f) => !f.isStatic).toList();
    if (fields.isEmpty || fields.any((f) => !f.isFinal)) return false;
    final ctors = c.constructors.toList();
    if (ctors.length != 1) return false;
    final inits = ctors.single.initializers.whereType<FieldInitializer>();
    if (inits.length != fields.length) return false;
    return inits.every((i) => i.value is VariableGet);
  }

  String fieldName(Field f) => fieldNames.putIfAbsent(f, () {
        final cls = f.enclosingClass!;
        return cls == target
            ? ident(f.name.text)
            : '${initials(cls)}_${ident(f.name.text)}';
      });

  String enumCtor(Class cls, String element) => '${cls.name}_$element';

  /// A string literal's constant: `str_` and its text where that is a
  /// name, with a few punctuation marks spelled out, else `str_<k>`.
  String stringLit(String value) => strings.putIfAbsent(value, () {
        const marks = {'/': 'slash', '.': 'dot', '-': 'dash', ':': 'colon'};
        final spelled = value
            .split('')
            .map((c) => marks.containsKey(c) ? '_${marks[c]}_' : c)
            .join()
            .replaceAll(RegExp('_+'), '_')
            .replaceAll(RegExp(r'^_|_$'), '');
        final named = value.isNotEmpty &&
            RegExp(r'^[A-Za-z0-9_]+$').hasMatch(spelled) &&
            !strings.values.contains('str_$spelled');
        return named ? 'str_$spelled' : 'str_${strings.length}';
      });

  bool isCollection(DartType t) =>
      t is InterfaceType &&
      (_isCore(t.classNode, 'Map') ||
          _isCore(t.classNode, 'Set') ||
          _isList(t.classNode));

  /// A class of the app, neither translated nor a value record nor an enum,
  /// that the code reads: its members' values, as a record.
  bool isView(Class c) =>
      c != target &&
      !c.isEnum &&
      !isDataClass(c) &&
      !c.enclosingLibrary.importUri.isScheme('dart');

  /// A view member as the code reads it: the function of the object, or
  /// for a field the library assigns, its heap map; a getter that returns a
  /// field is that field.
  ({String name, bool onHeap}) viewMember(Class c, Member m) {
    if (m is Procedure && m.isGetter) {
      final body = m.function.body;
      if (body is ReturnStatement) {
        final v = body.expression;
        if (v is InstanceGet && v.receiver is ThisExpression &&
            v.interfaceTarget is Field) {
          m = v.interfaceTarget;
        }
      }
    }
    final name = '${initials(c)}_${ident(m.name.text)}';
    final t = type(m is Field ? m.type : (m as Procedure).function.returnType);
    final onHeap = written.contains(m);
    (onHeap ? heap : views).putIfAbsent(c, () => {})[name] = t;
    views.putIfAbsent(c, () => {});
    return (name: name, onHeap: onHeap);
  }

  /// [r] read as the member [m] of view class [c].
  String readMember(Class c, Member m, String r) {
    final (:name, :onHeap) = viewMember(c, m);
    if (!onHeap) return '($name $r)';
    return term ? '$name[$r]' : '(map_at $name $r)';
  }

  String recordType(RecordType t) {
    if (t.positional.isNotEmpty) throw Unsupported('positional record');
    final names = t.named.map((f) => f.name).toList();
    final name = 'r_${names.map(ident).join('_')}';
    final fields = records.putIfAbsent(name, () => {});
    for (final f in t.named) {
      final key = '${name}_${ident(f.name)}';
      final ft = f.type;
      if (ft is InterfaceType && _isCore(ft.classNode, 'Object')) continue;
      fields[key] = type(ft);
    }
    return name;
  }

  String type(DartType t) {
    if (t is VoidType) return 'unit';
    if (t is ExtensionType) {
      final rep = t.extensionTypeDeclaration.declaredRepresentationType;
      final inner = type(rep);
      return t.nullability == Nullability.nullable ? '(option $inner)' : inner;
    }
    if (t is RecordType) {
      final r = recordType(t);
      return t.nullability == Nullability.nullable ? '(option $r)' : r;
    }
    if (t is FunctionType) {
      final String f;
      if (closureType != null && t.returnType is VoidType) {
        f = closureType!;
      } else {
        if (t.namedParameters.isNotEmpty || t.positionalParameters.isEmpty) {
          throw Unsupported('function type');
        }
        f = '(${[...t.positionalParameters, t.returnType].map(type).join(' -> ')})';
      }
      return t.nullability == Nullability.nullable ? '(option $f)' : f;
    }
    if (t is InterfaceType) {
      if (t.nullability == Nullability.nullable) {
        return '(option ${type(t.withDeclaredNullability(Nullability.nonNullable))})';
      }
      final c = t.classNode;
      if (_isCore(c, 'int')) return 'B.t';
      if (_isCore(c, 'bool')) return 'bool';
      if (_isCore(c, 'String')) return 'dstring';
      if (_isCore(c, 'Uri')) return 'uri';
      if (_isCore(c, 'DateTime')) return 'datetime';
      if (_isCore(c, 'Map')) {
        return '(map ${type(t.typeArguments[0])} '
            '(option ${type(t.typeArguments[1])}))';
      }
      if (_isCore(c, 'Set')) return '(map ${type(t.typeArguments[0])} bool)';
      if (_isCore(c, 'MapEntry')) {
        return '(${type(t.typeArguments[0])}, ${type(t.typeArguments[1])})';
      }
      if (_isList(c)) return '(S.seq ${type(t.typeArguments[0])})';
      if (c.isEnum) return enums[c] = ident(c.name);
      if (isDataClass(c)) {
        dataClasses[c] = recordName(c);
        for (final f in c.fields.where((f) => !f.isStatic)) {
          type(f.type);
        }
        return recordName(c);
      }
      if (c == target) return recordName(target!);
      if (isView(c)) {
        views.putIfAbsent(c, () => {});
        return recordName(c);
      }
      throw Unsupported('type ${c.name}');
    }
    throw Unsupported('type ${t.runtimeType}');
  }

  DartType coreType(String name) => InterfaceType(
      library.enclosingComponent!.libraries
          .firstWhere((l) => l.importUri.toString() == 'dart:core')
          .classes
          .firstWhere((c) => c.name == name),
      Nullability.nonNullable);

  /// The static type Kernel gives [e] where it stands.
  DartType typeOf(Expression e) {
    final c = ctx;
    if (c == null) throw Unsupported('an expression outside a member');
    return e.getStaticType(c);
  }

  /// [e] where a value of type [to] is expected: a non-null value in a
  /// nullable place is `Some`.
  String exprAs(Expression e, DartType to) {
    if (e is NullLiteral) return 'None';
    final s = expr(e);
    if (to is! DynamicType &&
        to.nullability == Nullability.nullable &&
        typeOf(e).nullability == Nullability.nonNullable) {
      return '(Some $s)';
    }
    return s;
  }

  // ---------------------------------------------------------------- exprs

  String constant(Constant c) {
    if (c is NullConstant) return 'None';
    if (c is IntConstant) return bv(c.value);
    if (c is BoolConstant) return '${c.value}';
    if (c is StringConstant) return stringLit(c.value);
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
      if (!isDataClass(cls)) throw Unsupported('constant ${cls.name}');
      if (c.fieldValues.isEmpty) throw Unsupported('constant ${cls.name}');
      type(InterfaceType(cls, Nullability.nonNullable));
      final parts = <String>[];
      c.fieldValues.forEach((ref, v) {
        parts.add('${fieldName(ref.asField)} = ${constant(v)}');
      });
      return '{ ${parts.join('; ')} }';
    }
    if (!term) {
      if (c is MapConstant && c.entries.isEmpty) return '(map_empty ())';
      if (c is SetConstant && c.entries.isEmpty) return '(set_empty ())';
    }
    if (c is ListConstant && c.entries.isEmpty) return 'S.empty';
    throw Unsupported('constant ${c.runtimeType}');
  }

  static const _intOps = {
    '+': 'B.add', '-': 'B.sub', '*': 'B.mul', '<': 'B.slt', '<=': 'B.sle',
    '>': 'B.sgt', '>=': 'B.sge', '&': 'B.bw_and', '|': 'B.bw_or',
    '^': 'B.bw_xor',
  };

  /// A comparison in the code, a call to dart.mlw's: see int_lt there.
  static const _intCalls = {
    '<': 'int_lt', '<=': 'int_le', '>': 'int_gt', '>=': 'int_ge',
  };

  /// Dart `==`: values of one type, a non-null side compared with a
  /// nullable one as `Some`.
  String equality(Expression left, Expression right) {
    final lt = typeOf(left), rt = typeOf(right);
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
    } else {
      throw Unsupported('equality on $base');
    }
    if (!nullable) return '($eq $l $r)';
    return '(match $l, $r with None, None -> true '
        '| Some a_, Some b_ -> $eq a_ b_ | _ -> false end)';
  }

  /// Where a collection operation on [receiver] writes its result back: a
  /// field of the class or a local `let ref`, else null.
  String? place(Expression receiver) {
    if (receiver is InstanceGet &&
        receiver.receiver is ThisExpression &&
        receiver.interfaceTarget is Field &&
        receiver.interfaceTarget.enclosingClass == target) {
      return 'self.${fieldName(receiver.interfaceTarget as Field)}';
    }
    if (receiver is VariableGet && mutable.contains(receiver.variable)) {
      return varName(receiver.variable);
    }
    return null;
  }

  /// The collection [receiver] as the value an operation reads.
  String collection(Expression receiver) {
    if (receiver is InstanceGet &&
        receiver.interfaceTarget is Field &&
        receiver.receiver is ThisExpression) {
      return 'self.${fieldName(receiver.interfaceTarget as Field)}';
    }
    return expr(receiver);
  }

  /// `contains(x)` of a set of non-null values: a null [x] is in none.
  String nullableMember(Expression arg, String Function(String) member) {
    if (typeOf(arg).nullability != Nullability.nullable) return member(expr(arg));
    return '(match ${expr(arg)} with None -> false | Some v_ -> ${member('v_')} end)';
  }

  String collectionCall(InstanceInvocation e, Class owner) {
    final name = e.name.text;
    final args = e.arguments.positional;
    final self = collection(e.receiver);
    if (term) {
      // A read in a closure's term: the map itself.
      if (_isCore(owner, 'Set') && name == 'contains') {
        return nullableMember(args.single, (v) => '$self[$v]');
      }
      if (_isCore(owner, 'Map') && name == 'containsKey') {
        return '($self[${expr(args.single)}] <> None)';
      }
      if (_isCore(owner, 'Map') && name == '[]') {
        return '$self[${expr(args.single)}]';
      }
      throw Unsupported('collection call in a closure');
    }
    String write(String value) {
      final p = place(e.receiver);
      if (p == null) throw Unsupported('change to a collection not owned');
      return '($p <- $value)';
    }

    if (_isCore(owner, 'Map')) {
      switch (name) {
        case '[]':
          return '(map_get $self ${expr(args.single)})';
        case '[]=':
          final mapType = typeOf(e.receiver) as InterfaceType;
          return write('(map_set $self ${expr(args[0])} '
              '${exprAs(args[1], mapType.typeArguments[1])})');
        case 'containsKey':
          return '(map_contains_key $self ${expr(args.single)})';
        case 'updateAll':
        case 'removeWhere':
          return write(closureCall(name, self, e));
      }
    }
    if (_isCore(owner, 'Set')) {
      switch (name) {
        case 'contains':
          return nullableMember(args.single, (v) => '(set_contains $self $v)');
        case 'containsAll':
          final arg = args.single;
          if (arg is ConstantExpression && arg.constant is ListConstant) {
            final items = (arg.constant as ListConstant).entries;
            return '(${items.map((c) => '(set_contains $self ${constant(c)})').join(' && ')})';
          }
          throw Unsupported('containsAll of a non-constant');
        case 'addAll':
          final p = place(e.receiver);
          if (p == null) throw Unsupported('change to a collection not owned');
          return '($p <- set_add_seq $self ${expr(args.single)})';
        case 'add':
        case 'remove':
          final p = place(e.receiver);
          if (p == null) throw Unsupported('change to a collection not owned');
          return '(let (r_, s_) = set_$name $self ${expr(args.single)} in '
              'begin $p <- s_; r_ end)';
      }
    }
    throw Unsupported('call ${owner.name}.$name');
  }

  /// A Map operation taking a closure: a val whose contract states the
  /// closure's body, made for this call.
  String closureCall(String op, String self, InstanceInvocation e) {
    final fn = e.arguments.positional.single;
    if (fn is! FunctionExpression) throw Unsupported('$op of a non-literal');
    final f = fn.function;
    final body = f.body;
    if (body is! ReturnStatement || body.expression == null) {
      throw Unsupported('$op of a block-bodied closure');
    }
    final caps = _Captures();
    for (final p in f.positionalParameters) {
      caps.declared.add(p);
    }
    body.accept(caps);
    final r = e.receiver;
    final mapType = type(switch (r) {
      InstanceGet(interfaceTarget: Field(:final type)) => type,
      VariableGet(:final variable) => variable.type,
      _ => throw Unsupported('$op on ${r.runtimeType}'),
    });
    final k = varName(f.positionalParameters[0]);
    final v = varName(f.positionalParameters[1]);
    final wasTerm = term;
    term = true;
    final t = expr(body.expression!);
    term = wasTerm;
    final params = [
      '(m: $mapType)',
      if (caps.self) '(self: ${recordName(target!)})',
      for (final c in caps.captured)
        if (c != f.positionalParameters[0] && c != f.positionalParameters[1])
          '(${varName(c)}: ${type(c.type)})',
    ];
    final name = 'map_${ident(op)}_${closureVals.length}';
    final kind = op == 'updateAll' ? 'Some ($t)' : 'if $t then None else Some $v';
    closureVals.add('val $name ${params.join(' ')} : $mapType\n'
        '  ensures { forall $k. result[$k] = match m[$k] with\n'
        '    | None -> None\n'
        '    | Some $v -> $kind\n'
        '  end }\n');
    final args = [
      self,
      if (caps.self) 'self',
      for (final c in caps.captured)
        if (c != f.positionalParameters[0] && c != f.positionalParameters[1])
          varName(c),
    ];
    return '($name ${args.join(' ')})';
  }

  /// The parameters and arguments a closure val takes for what [f] reads
  /// from outside it, besides [own].
  (List<String>, List<String>) captures(
      FunctionNode f, List<VariableDeclaration> own) {
    final caps = _Captures();
    caps.declared.addAll(own);
    f.body!.accept(caps);
    final outside = caps.captured.where((c) => !own.contains(c)).toList();
    return (
      [
        if (caps.self) '(self: ${recordName(target!)})',
        for (final c in outside) '(${varName(c)}: ${type(c.type)})',
      ],
      [if (caps.self) 'self', for (final c in outside) varName(c)],
    );
  }

  /// A one-parameter arrow closure as a term over its parameter.
  (String, String) predicate(Expression fn, String op) {
    if (fn is! FunctionExpression) throw Unsupported('$op of a non-literal');
    final f = fn.function;
    final body = f.body;
    if (body is! ReturnStatement || body.expression == null) {
      throw Unsupported('$op of a block-bodied closure');
    }
    final wasTerm = term;
    term = true;
    final t = expr(body.expression!);
    term = wasTerm;
    return (varName(f.positionalParameters.single), t);
  }

  /// `set.where(p).toSet()`: the members the closure keeps.
  String setWhere(Expression set, Expression fn) {
    if (fn is! FunctionExpression) throw Unsupported('where on a tear-off');
    final f = fn.function;
    final (x, p) = predicate(fn, 'where');
    final elem = type(f.positionalParameters.single.type);
    final (params, args) = captures(f, f.positionalParameters);
    final name = 'set_where_${closureVals.length}';
    closureVals.add('val $name (m: map $elem bool) ${params.join(' ')} : map $elem bool\n'
        '  ensures { forall $x. result[$x] <-> m[$x] /\\ $p }\n');
    return '($name ${[collection(set), ...args].join(' ')})';
  }

  /// `l.sort(compare)`: the same elements, each pair in the order the
  /// comparator allows, as List.sort leaves a list for a comparator that
  /// is a total preorder (DateTime.compareTo is, by dart.mlw's axioms).
  String sorted(String list, Expression fn) {
    if (fn is! FunctionExpression) throw Unsupported('sort by a tear-off');
    final f = fn.function;
    final body = f.body;
    if (body is! ReturnStatement || body.expression == null) {
      throw Unsupported('sort by a block-bodied comparator');
    }
    final wasTerm = term;
    term = true;
    final c = expr(body.expression!);
    term = wasTerm;
    final a = varName(f.positionalParameters[0]);
    final b = varName(f.positionalParameters[1]);
    final elem = type(f.positionalParameters[0].type);
    final (params, args) = captures(f, f.positionalParameters);
    final name = 'list_sort_${closureVals.length}';
    closureVals.add('val $name (s: S.seq $elem) ${params.join(' ')} : S.seq $elem\n'
        '  ensures { S.length result = S.length s }\n'
        '  ensures { exists f: int -> int.\n'
        '    (forall k. 0 <= k < S.length s -> 0 <= f k < S.length s /\\\n'
        '       S.get result k = S.get s (f k)) /\\\n'
        '    (forall k k\'. 0 <= k < k\' < S.length s -> f k <> f k\') /\\\n'
        '    (forall j. 0 <= j < S.length s -> exists k. 0 <= k < S.length s /\\ f k = j) }\n'
        '  ensures { forall j. 0 <= j < S.length s ->\n'
        '    exists k. 0 <= k < S.length result /\\ S.get result k = S.get s j }\n'
        '  ensures { forall i j. 0 <= i < j < S.length result ->\n'
        '    let $a = S.get result i in let $b = S.get result j in B.sle $c B.zeros }\n');
    return '($name ${[list, ...args].join(' ')})';
  }

  /// `any` and `where(...).firstOrNull` over a list: a val whose contract
  /// states the closure's body, made for this call.
  String listClosureCall(String op, Expression list, Expression fn) {
    if (term) throw Unsupported('list call in a closure');
    if (fn is! FunctionExpression) throw Unsupported('list call on a tear-off');
    final f = fn.function;
    final (x, p) = predicate(fn, op);
    final elem = type(f.positionalParameters.single.type);
    final (params, args) = captures(f, f.positionalParameters);
    final name = 'list_${ident(op)}_${closureVals.length}';
    final at = (String i) => 'let $x = S.get s $i in $p';
    final String result, post;
    if (op == 'any') {
      result = 'bool';
      post = 'result <-> exists i. 0 <= i < S.length s /\\ (${at('i')})';
    } else if (op == 'map') {
      final fe = fn.function.returnType;
      result = '(S.seq ${type(fe)})';
      post = 'S.length result = S.length s /\\\n'
          '    forall i. 0 <= i < S.length s -> S.get result i = (${at('i')})';
    } else if (op == 'where') {
      // The elements the closure keeps, in their order: each the element at
      // an index f picks, f rising, every kept index picked.
      result = '(S.seq $elem)';
      post = 'exists f: int -> int.\n'
          '    (forall k. 0 <= k < S.length result -> 0 <= f k < S.length s /\\\n'
          '       S.get result k = S.get s (f k) /\\ (let $x = S.get result k in $p)) /\\\n'
          '    (forall k k\'. 0 <= k < k\' < S.length result -> f k < f k\') /\\\n'
          '    (forall j. 0 <= j < S.length s -> (${at('j')}) ->\n'
          '       exists k. 0 <= k < S.length result /\\ f k = j)';
    } else if (op == 'indexWhere') {
      result = 'B.t';
      post = '(result = (0xffffffffffffffff:B.t) /\\\n'
          '     forall i. 0 <= i < S.length s -> not (${at('i')})) \\/\n'
          '    (0 <= B.t\'int result < S.length s /\\\n'
          '     (let i = B.t\'int result in ${at('i')}) /\\\n'
          '     forall j. 0 <= j < B.t\'int result -> not (${at('j')}))';
    } else {
      result = '(option $elem)';
      post = 'match result with\n'
          '    | None -> forall i. 0 <= i < S.length s -> not (${at('i')})\n'
          '    | Some r -> exists i. 0 <= i < S.length s /\\ S.get s i = r /\\\n'
          '        (let $x = r in $p) /\\\n'
          '        forall j. 0 <= j < i -> not (${at('j')})\n'
          '  end';
    }
    closureVals.add('val $name (s: (S.seq $elem)) ${params.join(' ')} : $result\n'
        '  ensures { $post }\n');
    return '($name ${[expr(list), ...args].join(' ')})';
  }

  String expr(Expression e) {
    switch (e) {
      case NullLiteral():
        return 'None';
      case ThisExpression():
        return 'self';
      case IntLiteral():
        return bv(e.value);
      case BoolLiteral():
        return '${e.value}';
      case ConstantExpression():
        return constant(e.constant);
      case VariableGet():
        type(e.variable.type);
        final n = varName(e.variable);
        final promoted = e.promotedType;
        if (promoted != null &&
            e.variable.type.nullability == Nullability.nullable &&
            promoted.nullability == Nullability.nonNullable) {
          return '(unwrap $n)';
        }
        return n;
      case VariableSet():
        if (term) throw Unsupported('assignment in a closure');
        return '(${varName(e.variable)} <- ${exprAs(e.value, e.variable.type)})';
      case Not():
        return '(not ${expr(e.operand)})';
      case LogicalExpression():
        final and = e.operatorEnum == LogicalExpressionOperator.AND;
        final op = term ? (and ? '/\\' : '\\/') : (and ? '&&' : '||');
        return '(${expr(e.left)} $op ${expr(e.right)})';
      case ConditionalExpression():
        return '(if ${expr(e.condition)} then ${exprAs(e.then, e.staticType)} '
            'else ${exprAs(e.otherwise, e.staticType)})';
      case StringLiteral():
        return stringLit(e.value);
      case EqualsNull():
        return '(is_none ${expr(e.expression)})';
      case NullCheck():
        return '(unwrap ${expr(e.operand)})';
      case Let():
        final v = e.variable;
        final init = v.initializer;
        if (init == null) throw Unsupported('let without a value');
        final cascade = e.body;
        if (cascade is BlockExpression &&
            cascade.value is VariableGet &&
            (cascade.value as VariableGet).variable == v &&
            cascade.body.statements.length == 1) {
          // `[...l]..sort(compare)`: the sorted copy.
          final st = cascade.body.statements.single;
          if (st is ExpressionStatement &&
              st.expression is InstanceInvocation &&
              (st.expression as InstanceInvocation).name.text == 'sort' &&
              (st.expression as InstanceInvocation).receiver is VariableGet &&
              ((st.expression as InstanceInvocation).receiver as VariableGet)
                      .variable ==
                  v) {
            if (term) throw Unsupported('sort in a closure');
            return sorted(exprAs(init, v.type),
                (st.expression as InstanceInvocation).arguments.positional.single);
          }
        }
        final reads = _Reads(v);
        e.body.accept(reads);
        if (!reads.found) return '(let _ = ${expr(init)} in ${expr(e.body)})';
        type(v.type);
        final ref = mutable.contains(v) ? 'ref ' : '';
        return '(let $ref${varName(v)} = ${exprAs(init, v.type)} in ${expr(e.body)})';
      case BlockExpression():
        if (term) throw Unsupported('block in a closure');
        return seq(e.body.statements, end: () => expr(e.value));
      case Throw():
        if (term) throw Unsupported('throw in a closure');
        return '(raise DartThrow)';
      case StaticGet():
        final t = e.target;
        if (t is Field && t.isEnumElement) {
          type(InterfaceType(t.enclosingClass!, Nullability.nonNullable));
          return enumCtor(t.enclosingClass!, t.name.text);
        }
        throw Unsupported('static get ${t.name.text}');
      case EqualsCall():
        return equality(e.left, e.right);
      case InstanceGet():
        final t = e.interfaceTarget;
        final owner = t.enclosingClass;
        if (owner != null &&
            isView(owner) &&
            (t is Field || (t is Procedure && t.isGetter))) {
          return readMember(owner, t, expr(e.receiver));
        }
        final ext = extern(owner, t.name.text);
        if (ext != null) return '($ext ${expr(e.receiver)})';
        if (t.name.text == 'length' && isSet(typeOf(e.receiver))) {
          if (term) throw Unsupported('set length in a closure');
          return '(set_length ${collection(e.receiver)})';
        }
        if ((t.name.text == 'isEmpty' || t.name.text == 'isNotEmpty') &&
            isSet(typeOf(e.receiver))) {
          final empty = '(set_is_empty ${collection(e.receiver)})';
          return t.name.text == 'isEmpty' ? empty : '(not $empty)';
        }
        if (owner != null && _isCore(owner, 'MapEntry')) {
          final pair = expr(e.receiver);
          switch (t.name.text) {
            case 'key':
              return '(let (k_, _) = $pair in k_)';
            case 'value':
              return '(let (_, v_) = $pair in v_)';
          }
        }
        if (t is Field) {
          if (isCollection(t.type) && !t.isFinal) {
            throw Unsupported('a collection field read whole');
          }
          type(t.type);
          return '${expr(e.receiver)}.${fieldName(t)}';
        }
        if (owner != null && t is Procedure && t.isGetter) {
          if (_isCore(owner, 'Map') || _isCore(owner, 'Set')) {
            final kind = _isCore(owner, 'Map') ? 'map' : 'set';
            final self = collection(e.receiver);
            switch (t.name.text) {
              case 'isEmpty':
                return '(${kind}_is_empty $self)';
              case 'isNotEmpty':
                return '(not (${kind}_is_empty $self))';
              case 'length' when kind == 'map':
                if (term) throw Unsupported('map length in a closure');
                return '(map_length $self)';
              case 'entries' when kind == 'map':
                if (term) throw Unsupported('map entries in a closure');
                return '(map_entries $self)';
            }
          }
          if (_isList(owner)) {
            final self = expr(e.receiver);
            switch (t.name.text) {
              case 'isEmpty':
                return '(S.length $self = 0)';
              case 'isNotEmpty':
                return '(S.length $self <> 0)';
              case 'length':
                if (term) throw Unsupported('list length in a closure');
                return '(list_length $self)';
              case 'first':
                if (term) throw Unsupported('list first in a closure');
                return '(list_first $self)';
              case 'last':
                if (term) throw Unsupported('list last in a closure');
                return '(list_last $self)';
            }
          }
          if (owner == target && e.receiver is ThisExpression) {
            usedProcs.add(t);
            return '(get_${ident(t.name.text)} self)';
          }
        }
        throw Unsupported('get of ${owner?.name}.${t.name.text}');
      case InstanceSet():
        final t = e.interfaceTarget;
        if (term) throw Unsupported('assignment in a closure');
        if (t is Field && e.receiver is ThisExpression) {
          type(t.type);
          return '(self.${fieldName(t)} <- ${expr(e.value)})';
        }
        final owner = t.enclosingClass;
        if (t is Field && owner != null && isView(owner)) {
          final (:name, onHeap: _) = viewMember(owner, t);
          return '($name <- map_put $name ${expr(e.receiver)} '
              '${exprAs(e.value, t.type)})';
        }
        throw Unsupported('set of ${t.name.text}');
      case InstanceInvocation():
        final t = e.interfaceTarget;
        final owner = t.enclosingClass;
        if (owner != null && (_isCore(owner, 'num') || _isCore(owner, 'int'))) {
          final op = e.name.text;
          final args = e.arguments.positional;
          if (_intOps.containsKey(op) && args.length == 1) {
            final fn = term ? _intOps[op] : _intCalls[op] ?? _intOps[op];
            return '($fn ${expr(e.receiver)} ${expr(args.single)})';
          }
          if (op == '<<' && args.length == 1) {
            if (term) throw Unsupported('shift in a closure');
            return '(shl ${expr(e.receiver)} ${expr(args.single)})';
          }
          if (op == '~' && args.isEmpty) {
            return '(B.bw_not ${expr(e.receiver)})';
          }
          if (op == 'unary-' && args.isEmpty) {
            return '(B.neg ${expr(e.receiver)})';
          }
        }
        final ext = extern(owner, e.name.text);
        if (ext != null) {
          final args = [
            expr(e.receiver),
            for (final a in e.arguments.positional) expr(a),
          ];
          return '($ext ${args.join(' ')})';
        }
        if (owner != null &&
            (_isCore(owner, 'Map') || _isCore(owner, 'Set'))) {
          return collectionCall(e, owner);
        }
        if (owner != null &&
            _isList(owner) &&
            e.name.text == 'add' &&
            e.receiver is InstanceInvocation &&
            (e.receiver as InstanceInvocation).name.text == 'putIfAbsent') {
          // m.putIfAbsent(k, () => []).add(x): x appended to k's list.
          final put = e.receiver as InstanceInvocation;
          final p = place(put.receiver);
          final fill = put.arguments.positional[1];
          if (p == null || term) {
            throw Unsupported('change to a collection not owned');
          }
          if (fill is! FunctionExpression ||
              !_isEmptyList((fill.function.body as ReturnStatement?)?.expression)) {
            throw Unsupported('putIfAbsent of a non-empty list');
          }
          final k = expr(put.arguments.positional[0]);
          return '($p <- map_set $p $k (S.snoc (match map_get $p $k with '
              'None -> S.empty | Some l_ -> l_ end) '
              '${expr(e.arguments.positional.single)}))';
        }
        if (owner != null && _isList(owner) && e.name.text == 'addAll') {
          final p = place(e.receiver);
          if (p == null || term) {
            throw Unsupported('change to a collection not owned');
          }
          return '($p <- S.(++) $p ${expr(e.arguments.positional.single)})';
        }
        if (owner != null &&
            _isList(owner) &&
            (e.name.text == 'take' || e.name.text == 'skip')) {
          if (term) throw Unsupported('list ${e.name.text} in a closure');
          return '(list_${e.name.text} ${expr(e.receiver)} '
              '${expr(e.arguments.positional.single)})';
        }
        if (owner != null && _isList(owner) && e.name.text == '[]') {
          if (term) throw Unsupported('list index in a closure');
          return '(list_get ${expr(e.receiver)} '
              '${expr(e.arguments.positional.single)})';
        }
        if (owner != null &&
            _isList(owner) &&
            (e.name.text == 'indexWhere' || e.name.text == 'map')) {
          return listClosureCall(e.name.text, e.receiver,
              e.arguments.positional.first);
        }
        if (owner != null &&
            _isList(owner) &&
            const {'insert', 'removeLast', '[]='}.contains(e.name.text)) {
          final p = place(e.receiver);
          if (p == null || term) {
            throw Unsupported('change to a collection not owned');
          }
          final args = e.arguments.positional;
          return switch (e.name.text) {
            'insert' => '($p <- list_insert $p ${expr(args[0])} ${expr(args[1])})',
            '[]=' => '($p <- list_set $p ${expr(args[0])} ${expr(args[1])})',
            _ => '(let (r_, s_) = list_remove_last $p in begin $p <- s_; r_ end)',
          };
        }
        if (owner != null && _isList(owner) && e.name.text == 'add') {
          final p = place(e.receiver);
          if (p == null || term) {
            throw Unsupported('change to a collection not owned');
          }
          return '($p <- S.snoc $p ${expr(e.arguments.positional.single)})';
        }
        if (owner != null && _isList(owner) && e.name.text == 'any') {
          if (term) {
            // In a closure's term: the formula the closure val states.
            final (x, p) = predicate(e.arguments.positional.single, 'any');
            final q = 'q_${temps++}';
            final l = expr(e.receiver);
            return '(exists $q. 0 <= $q < S.length $l /\\ '
                '(let $x = S.get $l $q in $p))';
          }
          return listClosureCall(
              'any', e.receiver, e.arguments.positional.single);
        }
        if (owner != null &&
            _isList(owner) &&
            (e.name.text == 'toSet' || e.name.text == 'toList')) {
          if (term) throw Unsupported('${e.name.text} in a closure');
          final r = e.receiver;
          final toSet = e.name.text == 'toSet';
          if (r is InstanceInvocation && r.name.text == 'where') {
            final from = isSet(typeOf(r.receiver));
            if (from && toSet) {
              return setWhere(r.receiver, r.arguments.positional.single);
            }
            if (!from && !toSet) {
              return listClosureCall(
                  'where', r.receiver, r.arguments.positional.single);
            }
          } else if (isSet(typeOf(r)) && !toSet) {
            return '(set_to_list ${collection(r)})';
          } else if (!isSet(typeOf(r)) && toSet) {
            return '(set_add_seq (set_empty ()) ${expr(r)})';
          }
          throw Unsupported('${e.name.text} of ${r.runtimeType}');
        }
        if (owner == target && e.receiver is ThisExpression) {
          if (term) throw Unsupported('method call in a closure');
          usedProcs.add(t);
          return call(t, e.arguments, self: true);
        }
        throw Unsupported('call ${owner?.name}.${e.name.text}');
      case StaticInvocation():
        final t = e.target;
        if (term) throw Unsupported('call in a closure');
        final w = e.arguments.positional.firstOrNull;
        if (t.name.text.endsWith('|get#firstOrNull') &&
            w is InstanceInvocation &&
            w.name.text == 'where' &&
            _isList(w.interfaceTarget.enclosingClass!)) {
          return listClosureCall(
              'first_where', w.receiver, w.arguments.positional.single);
        }
        if (t.enclosingLibrary == library &&
            (t.enclosingClass == null || t.enclosingClass == target)) {
          usedProcs.add(t);
          return call(t, e.arguments, self: false);
        }
        final sext = extern(t.enclosingClass, t.name.text);
        if (sext != null) {
          return '($sext ${e.arguments.positional.map(expr).join(' ')})';
        }
        if (_isEmptyList(e)) return 'S.empty';
        if (t.enclosingClass?.name == '_GrowableList' &&
            t.name.text.startsWith('_literal')) {
          // A list literal of n elements, lowered by the VM's front end.
          final type = e.arguments.types.single;
          return e.arguments.positional.reversed.fold(
              'S.empty', (s, x) => '(S.cons ${exprAs(x, type)} $s)');
        }
        // List.filled, which the VM's front end writes as _List.filled for
        // a fixed-length list.
        if (t.enclosingClass != null &&
            (_isCore(t.enclosingClass!, 'List') ||
                _isCore(t.enclosingClass!, '_List')) &&
            t.name.text == 'filled') {
          return '(list_filled ${expr(e.arguments.positional[0])} '
              '${exprAs(e.arguments.positional[1], e.arguments.types.single)})';
        }
        if (t.enclosingClass != null &&
            _isCore(t.enclosingClass!, 'List') &&
            t.name.text == 'of') {
          return expr(e.arguments.positional.single);
        }
        throw Unsupported('static call ${t.name.text}');
      case ConstructorInvocation():
        final cls = e.target.enclosingClass;
        if (e.arguments.positional.isEmpty &&
            e.arguments.named.isEmpty &&
            _isCollection(cls, 'Set')) {
          return '(set_empty ())';
        }
        if (isView(cls)) {
          if (term) throw Unsupported('new in a closure');
          type(InterfaceType(cls, Nullability.nonNullable));
          constructed.add(e.target);
          return newCall(e.target, e.arguments);
        }
        if (!isDataClass(cls)) {
          throw Unsupported('new ${cls.name}');
        }
        type(InterfaceType(cls, Nullability.nonNullable));
        final params = <VariableDeclaration, Expression>{};
        final fn = e.target.function;
        for (var i = 0; i < e.arguments.positional.length; i++) {
          params[fn.positionalParameters[i]] = e.arguments.positional[i];
        }
        for (final n in e.arguments.named) {
          params[fn.namedParameters.firstWhere((p) => p.name == n.name)] =
              n.value;
        }
        // Every parameter bound once, a missing one to its default, so an
        // assert in the initializer list reads what the fields are set to.
        final binds = <String>[];
        final saved = <VariableDeclaration, String?>{};
        for (final p in [...fn.positionalParameters, ...fn.namedParameters]) {
          final v = params[p] ?? p.initializer;
          if (v == null) throw Unsupported('missing constructor argument');
          final value = exprAs(v, p.type);
          saved[p] = names[p];
          names[p] = 'new_${temps++}';
          binds.add('let ${names[p]} = $value in');
        }
        final parts = <String>[];
        for (final init
            in e.target.initializers.whereType<FieldInitializer>()) {
          final get = init.value as VariableGet;
          parts.add('${fieldName(init.field)} = ${names[get.variable]}');
        }
        final checks = [
          for (final a in e.target.initializers.whereType<AssertInitializer>())
            expr(a.statement.condition),
        ];
        saved.forEach((p, n) => n == null ? names.remove(p) : names[p] = n);
        final record = '{ ${parts.join('; ')} }';
        if (checks.isEmpty) return '(${binds.join(' ')} $record)';
        if (term) throw Unsupported('an asserting constructor in a closure');
        return '(${binds.join(' ')} if ${checks.join(' && ')} then $record '
            'else raise DartAssert)';
      case RecordLiteral():
        final r = recordType(e.recordType);
        if (e.positional.isNotEmpty) throw Unsupported('positional record');
        final parts = [
          for (final n in e.named)
            '${r}_${ident(n.name)} = ${exprAs(n.value, e.recordType.named.firstWhere((f) => f.name == n.name).type)}',
        ];
        return '{ ${parts.join('; ')} }';
      case RecordNameGet():
        final r = recordType(e.receiverType);
        return '(${expr(e.receiver)}).${r}_${ident(e.name)}';
      case IsExpression():
        final from = typeOf(e.operand);
        final to = e.type;
        if (to is RecordType &&
            from is RecordType &&
            from.nullability == Nullability.nullable &&
            to.named.map((f) => f.name).join(',') ==
                from.named.map((f) => f.name).join(',')) {
          return '(not (is_none ${expr(e.operand)}))';
        }
        throw Unsupported('is test');
      case AsExpression():
        if (!e.isUnchecked) throw Unsupported('cast');
        return expr(e.operand);
      case FunctionInvocation():
        final args = e.arguments.positional.map(expr).join(' ');
        return '(${expr(e.receiver)} $args)';
      case LocalFunctionInvocation():
        if (recursive.contains(e.variable)) {
          if (term) throw Unsupported('local function in a closure');
          final f = localFunctions[e.variable]!;
          final args = arguments(f, e.arguments);
          return '(${varName(e.variable)} ${args.isEmpty ? '()' : args.join(' ')})';
        }
        return inline(e.variable, e.arguments);
      case FunctionExpression():
        return closureValue(e);
      case MapLiteral():
        if (e.entries.isNotEmpty) throw Unsupported('non-empty map literal');
        return '(map_empty ())';
      case SetLiteral():
        if (e.expressions.isNotEmpty) throw Unsupported('non-empty set literal');
        return '(set_empty ())';
      default:
        throw Unsupported('expression ${e.runtimeType}');
    }
  }

  /// dart:core members dart.mlw declares, by class and member.
  static const _externs = {
    'Uri.tryParse': 'uri_try_parse',
    'Uri.scheme': 'uri_scheme',
    'Uri.host': 'uri_host',
    'Uri.path': 'uri_path',
    'Uri.query': 'uri_query',
    'Uri.hasPort': 'uri_has_port',
    'Uri.port': 'uri_port',
    'String.toLowerCase': 'str_lower',
    'String.length': 'str_length',
    'String.isEmpty': 'str_is_empty',
    'String.endsWith': 'str_ends_with',
    'String.substring': 'str_substring',
    'DateTime.isAfter': 'dt_is_after',
    'DateTime.compareTo': 'dt_compare',
    'num.clamp': 'int_clamp',
  };

  String? extern(Class? owner, String member) {
    if (owner == null ||
        owner.enclosingLibrary.importUri.toString() != 'dart:core') {
      return null;
    }
    return _externs['${owner.name}.$member'];
  }

  bool isSet(DartType t) =>
      t is InterfaceType && _isCollection(t.classNode, 'Set');

  /// The arguments of a call to [fn]: positional, then named in declaration
  /// order, a missing one taking its default value.
  List<String> arguments(FunctionNode fn, Arguments a) {
    final given = {for (final n in a.named) n.name: n.value};
    return [
      for (var i = 0; i < a.positional.length; i++)
        exprAs(a.positional[i], fn.positionalParameters[i].type),
      for (final p in fn.namedParameters)
        given[p.name] == null && p.initializer == null
            ? (p.type.nullability == Nullability.nullable
                ? 'None'
                : throw Unsupported('missing named argument'))
            : exprAs(given[p.name] ?? p.initializer!, p.type),
    ];
  }

  String newName(Constructor c) {
    final cls = recordName(c.enclosingClass);
    return c.name.text.isEmpty ? 'new_$cls' : 'new_${cls}_${ident(c.name.text)}';
  }

  /// A view class's constructor, a val [constructorVal] declares.
  String newCall(Constructor c, Arguments a) {
    final args = arguments(c.function, a);
    return '(${newName(c)}${args.isEmpty ? ' ()' : ' ${args.join(' ')}'})';
  }

  /// The val for a view class's constructor: a fresh object, each member
  /// its initializer sets from a parameter equal to it, every other object
  /// unchanged, and what the spec's `(*@ new Class[.name] *)` adds.
  String constructorVal(Constructor c) {
    final cls = c.enclosingClass;
    final fn = c.function;
    enter(c);
    final params = [
      for (final v in [...fn.positionalParameters, ...fn.namedParameters])
        '(${varName(v)}: ${type(v.type)})',
    ];
    final alloc = 'alloc_${recordName(cls)}';
    final fromParam = fieldsFrom(c, {
      for (final v in [...fn.positionalParameters, ...fn.namedParameters])
        v: varName(v),
    });
    final heapFields = heap[cls] ?? const {};
    final clauses = StringBuffer()
      ..writeln('  writes { ${[alloc, ...heapFields.keys].join(', ')} }')
      ..writeln('  ensures { not (old $alloc)[result] /\\ '
          '$alloc = (old $alloc)[result <- true] }');
    for (final f in heapFields.keys) {
      final p = fromParam[f];
      clauses.writeln(p != null
          ? '  ensures { $f = (old $f)[result <- $p] }'
          : '  ensures { forall o. o <> result -> $f[o] = (old $f)[o] }');
    }
    for (final f in views[cls]!.keys) {
      final p = fromParam[f];
      if (p != null) clauses.writeln('  ensures { $f result = $p }');
    }
    final key = c.name.text.isEmpty ? cls.name : '${cls.name}.${c.name.text}';
    clauses.write(spec['new $key'] ?? '');
    return 'val ${newName(c)} ${params.isEmpty ? '()' : params.join(' ')} '
        ': ${recordName(cls)}\n$clauses';
  }

  /// The term each field of [c]'s class is set to, given the term [given]
  /// holds for each parameter of [c]: a field its initializer sets from a
  /// parameter, and through a redirect, each field the target sets from a
  /// parameter the redirect passes a parameter, null or a parameter's
  /// default to. A field set otherwise is left out, as unknown.
  Map<String, String> fieldsFrom(
      Constructor c, Map<VariableDeclaration, String> given) {
    final cls = c.enclosingClass;
    final out = <String, String>{};
    for (final i in c.initializers) {
      if (i is FieldInitializer) {
        final v = i.value;
        final term = v is VariableGet ? given[v.variable] : null;
        if (term != null) out['${initials(cls)}_${ident(i.field.name.text)}'] = term;
      } else if (i is RedirectingInitializer) {
        final target = i.target;
        final tf = target.function;
        final args = i.arguments;
        final passed = <VariableDeclaration, String>{};
        bool isNull(Expression? e) =>
            e is NullLiteral ||
            (e is ConstantExpression && e.constant is NullConstant);
        String? termOf(Expression? e, VariableDeclaration p) {
          if (e == null) {
            final d = p.initializer;
            if (d == null || isNull(d)) {
              return p.type.isPotentiallyNullable ? 'None' : null;
            }
            return null;
          }
          if (isNull(e)) return 'None';
          if (e is VariableGet) {
            final t = given[e.variable];
            if (t == null) return null;
            return p.type.isPotentiallyNullable &&
                    !e.variable.type.isPotentiallyNullable
                ? '(Some $t)'
                : t;
          }
          return null;
        }
        for (var k = 0; k < tf.positionalParameters.length; k++) {
          final p = tf.positionalParameters[k];
          final t = termOf(k < args.positional.length ? args.positional[k] : null, p);
          if (t != null) passed[p] = t;
        }
        for (final p in tf.namedParameters) {
          final named = args.named.where((n) => n.name == p.name);
          final t = termOf(named.isEmpty ? null : named.first.value, p);
          if (t != null) passed[p] = t;
        }
        out.addAll(fieldsFrom(target, passed));
      }
    }
    return out;
  }

  /// A local function that calls itself, as a `let rec` over the state of
  /// the method it is declared in.
  String localRec(VariableDeclaration fn, FunctionNode f) {
    final params = [
      for (final v in [...f.positionalParameters, ...f.namedParameters])
        '(${varName(v)}: ${type(v.type)})',
    ];
    final savedReturn = returnType, savedDepth = loopDepth;
    returnType = f.returnType;
    loopDepth = 0;
    final ret = type(f.returnType);
    final body = seq([f.body!], end: () {
      if (ret == 'unit') return '()';
      throw Unsupported('falls off the end of a non-void method');
    });
    returnType = savedReturn;
    loopDepth = savedDepth;
    final name = varName(fn);
    final clauses = spec['local $method $name'] ?? '';
    final raises =
        body.contains('raise DartAssert') ? '  raises { DartAssert -> false }\n' : '';
    return 'let rec $name ${params.isEmpty ? '()' : params.join(' ')} : $ret\n'
        '$clauses$raises= $body';
  }

  /// A call of a local function: its body, with each parameter bound to
  /// its argument, where the call stands.
  String inline(VariableDeclaration fn, Arguments a) {
    if (term) throw Unsupported('local function in a closure');
    final f = localFunctions[fn];
    if (f == null) throw Unsupported('call of an unknown local function');
    if (!inlining.add(fn)) throw Unsupported('recursion');
    final args = arguments(f, a);
    final params = [...f.positionalParameters, ...f.namedParameters];
    final savedReturn = returnType, savedDepth = loopDepth;
    returnType = f.returnType;
    loopDepth = 0;
    final body = seq([f.body!], end: () {
      if (type(f.returnType) == 'unit') return '()';
      throw Unsupported('falls off the end of a non-void method');
    });
    returnType = savedReturn;
    loopDepth = savedDepth;
    inlining.remove(fn);
    final binds = [
      for (var i = 0; i < params.length; i++)
        'let ${varName(params[i])} = ${args[i]} in',
    ];
    return '(${binds.join(' ')} $body)';
  }

  /// A function literal the method returns, as the record of what it
  /// captures; [applies] gets the function that runs it.
  String closureValue(FunctionExpression fe) {
    if (term) throw Unsupported('closure in a closure');
    final t = closureType;
    if (t == null) throw Unsupported('a closure not returned');
    final f = fe.function;
    final (_, args) = captures(f, [...f.positionalParameters]);
    final caps = _Captures()..declared.addAll(f.positionalParameters);
    f.body!.accept(caps);
    if (caps.self) throw Unsupported('a closure reading this');
    final fields = [for (final c in caps.captured) '${method}_${varName(c)}'];
    final types = [for (final c in caps.captured) type(c.type)];
    final savedReturn = returnType;
    returnType = f.returnType;
    final unpack = [
      for (var i = 0; i < caps.captured.length; i++)
        'let ${args[i]} = c.${fields[i]} in',
    ];
    final body = seq([f.body!], end: () => '()');
    returnType = savedReturn;
    final params = [
      for (final p in f.positionalParameters) '(${varName(p)}: ${type(p.type)})',
    ];
    closureTypes.add('type $t = { ${[
      for (var i = 0; i < fields.length; i++) '${fields[i]} : ${types[i]}',
    ].join('; ')} }\n');
    applies.add('let apply_$method (c: $t) ${params.join(' ')} : ${type(f.returnType)}\n'
        '${spec['closure $method'] ?? ''}'
        '= ${unpack.join(' ')} $body\n');
    return '{ ${[
      for (var i = 0; i < fields.length; i++) '${fields[i]} = ${args[i]}',
    ].join('; ')} }';
  }

  String call(Procedure t, Arguments a, {required bool self}) {
    final given = {for (final n in a.named) n.name: n.value};
    final args = [
      if (self) 'self',
      for (var i = 0; i < a.positional.length; i++)
        exprAs(a.positional[i], t.function.positionalParameters[i].type),
      // Named arguments in declaration order; a missing one takes its
      // default value.
      for (final p in t.function.namedParameters)
        exprAs(
            given[p.name] ??
                p.initializer ??
                (throw Unsupported('missing named argument')),
            p.type),
    ];
    final name = t.isGetter ? 'get_${ident(t.name.text)}' : ident(t.name.text);
    return '($name${args.isEmpty ? ' ()' : ' ${args.join(' ')}'})';
  }

  // ----------------------------------------------------------- statements

  String seq(List<Statement> ss, {required String Function() end}) {
    if (ss.isEmpty) return end();
    final s = ss.first;
    final rest = ss.sublist(1);
    switch (s) {
      case Block():
        return seq([...s.statements, ...rest], end: end);
      case EmptyStatement():
        return seq(rest, end: end);
      case SwitchStatement():
        // A switch over an enum, each case its own arm with what follows
        // the switch, as an if's branches are.
        final on = typeOf(s.expression);
        if (on is! InterfaceType || !on.classNode.isEnum) {
          throw Unsupported('switch on ${on}');
        }
        final arms = <String>[];
        var covered = 0;
        for (final c in s.cases) {
          final patterns = [
            if (c.isDefault) '_',
            for (final x in c.expressions)
              x is ConstantExpression
                  ? constant(x.constant)
                  : throw Unsupported('case ${x.runtimeType}'),
          ];
          covered += c.expressions.length;
          arms.add('| ${patterns.join(' | ')} -> ${seq([c.body, ...rest], end: end)}');
        }
        final values =
            on.classNode.fields.where((f) => f.isEnumElement).length;
        if (!s.cases.any((c) => c.isDefault) && covered < values) {
          arms.add('| _ -> ${seq(rest, end: end)}');
        }
        return '(match ${expr(s.expression)} with ${arms.join(' ')} end)';
      case ReturnStatement():
        final v = s.expression;
        final value = v == null ? '()' : exprAs(v, returnType!);
        return loopDepth > 0 ? '(return $value)' : value;
      case LabeledStatement() when !_breaksTo(s):
        // A label nothing breaks to, as the front end puts on a switch.
        return seq([s.body, ...rest], end: end);
      case LabeledStatement():
        if (loopDepth == 0 && _returns(s.body)) {
          throw Unsupported('return out of a block broken out of');
        }
        final n = labels[s] = labels.length;
        return '(let _ = try ${seq([s.body], end: () => '()')} '
            'with Break_$n -> () end in ${seq(rest, end: end)})';
      case BreakStatement():
        final n = labels[s.target];
        if (n == null) throw Unsupported('break out of an untranslated label');
        return '(raise Break_$n)';
      case IfStatement() when rest.isNotEmpty &&
            !_returns(s.then) && !_returns(s.otherwise):
        // Neither branch returns, so what follows is translated once, not
        // into each branch.
        final c = expr(s.condition);
        final t = seq([s.then], end: () => '()');
        final o = s.otherwise;
        final f = o == null ? '()' : seq([o], end: () => '()');
        return '(let _ = (if $c then begin $t end else begin $f end) in '
            '${seq(rest, end: end)})';
      case IfStatement():
        final c = expr(s.condition);
        final t = seq([s.then, ...rest], end: end);
        final o = s.otherwise;
        final f = seq([if (o != null) o, ...rest], end: end);
        return '(if $c then begin $t end else begin $f end)';
      case ExpressionStatement():
        if (s.expression is Throw) return '(raise DartThrow)';
        return '(let _ = ${expr(s.expression)} in ${seq(rest, end: end)})';
      case AssertStatement():
        // An assert is proved to hold, as a raise no contract allows, after
        // the ghost code the spec gives its proof as.
        final proof = spec['assert $method ${++asserts}'];
        final ghost = proof == null ? '' : '(let ghost _ = begin $proof end in ';
        return '$ghost(let _ = if ${expr(s.condition)} then () else raise DartAssert '
            'in ${seq(rest, end: end)})${proof == null ? '' : ')'}';
      case FunctionDeclaration():
        localFunctions[s.variable] = s.function;
        final self = _CallsItself(s.variable);
        s.function.body?.accept(self);
        if (!self.found) return seq(rest, end: end);
        recursive.add(s.variable);
        return '(${localRec(s.variable, s.function)} in\n  ${seq(rest, end: end)})';
      case WhileStatement():
        final n = ++loops;
        final invariant = spec['loop $method $n'] ?? '';
        loopDepth++;
        final c = expr(s.condition);
        final body = stepped(n, seq([s.body], end: () => '()'));
        loopDepth--;
        return '(while $c do\n$invariant    $body\n  done;\n'
            '  ${seq(rest, end: end)})';
      case ForStatement():
        // `for (init; c; update) body`, the iterator form a for-in lowers
        // to taken above where its declaration is seen.
        final n = ++loops;
        final invariant = spec['loop $method $n'] ?? '';
        final c = s.condition;
        loopDepth++;
        final cond = c == null ? 'true' : expr(c);
        final body = stepped(n, seq([s.body], end: () => '()'));
        final updates = [for (final u in s.updates) 'let _ = ${expr(u)} in'];
        loopDepth--;
        final loop = '(while $cond do\n$invariant    (let _ = $body in '
            '${updates.join(' ')} ())\n  done;\n  ${seq(rest, end: end)})';
        return seq(s.variables, end: () => loop);
      case VariableDeclaration() when s.type is NullType:
        return seq(rest, end: end);
      case VariableDeclaration():
        final init = s.initializer;
        if (init is InstanceGet &&
            init.name.text == 'iterator' &&
            _isList(init.interfaceTarget.enclosingClass!) &&
            rest.isNotEmpty &&
            rest.first is ForStatement) {
          return forIn(init.receiver, rest.first as ForStatement,
              after: () => seq(rest.sublist(1), end: end));
        }
        final ty = type(s.type);
        final ref = mutable.contains(s) ? 'ref ' : '';
        if (init == null && s.type.nullability == Nullability.nullable) {
          // A nullable local declared without a value starts null.
          return '(let ${ref}${varName(s)} : $ty = None '
              'in ${seq(rest, end: end)})';
        }
        if (init == null) {
          // Dart's definite assignment sets it before any read.
          if (ref.isEmpty) throw Unsupported('uninitialized local never set');
          return '(let ref ${varName(s)} : $ty = any $ty '
              'in ${seq(rest, end: end)})';
        }
        return '(let $ref${varName(s)} : $ty = ${exprAs(init, s.type)} '
            'in ${seq(rest, end: end)})';
      default:
        throw Unsupported('statement ${s.runtimeType}');
    }
  }

  /// `for (final x in list) body`, which Kernel lowers to an iterator and
  /// a `for (; it.moveNext();)` whose body starts `final x = it.current`: a
  /// `for` over the indices, with the invariant the spec gives it as
  /// `(*@ loop <method> <n> *)`, n counting the method's loops from 1. The
  /// spec reads the index as `i_<n>` and the list as `s_<n>`.
  String forIn(Expression list, ForStatement loop,
      {required String Function() after}) {
    final body = loop.body;
    final ss = body is Block ? body.statements : [body];
    final first = ss.firstOrNull;
    if (first is! VariableDeclaration ||
        first.initializer is! InstanceGet ||
        (first.initializer as InstanceGet).name.text != 'current') {
      throw Unsupported('a for loop not over a list');
    }
    final n = ++loops;
    final invariant = spec['loop $method $n'] ?? '';
    final x = varName(first);
    final s = expr(list);
    loopDepth++;
    final code = stepped(n, seq(ss.sublist(1), end: () => '()'));
    loopDepth--;
    return '(let s_$n = $s in\n'
        '  (for i_$n = 0 to S.length s_$n - 1 do\n'
        '$invariant'
        '    let $x = S.get s_$n i_$n in $code\n'
        '  done);\n'
        '  ${after()})';
  }

  /// Loop [n]'s body, followed by the ghost code the spec gives as
  /// `(*@ step <method> <n> *)`, which reads the state the iteration began
  /// in as `x at Iter<n>`.
  String stepped(int n, String body) {
    final step = spec['step $method $n'];
    if (step == null) return body;
    return '(label Iter$n in (let _ = $body in (let ghost _ = begin $step end in ())))';
  }

  // ------------------------------------------------------------- members

  /// One WhyML function for [p], or throws [Unsupported].
  String procedure(Procedure p, String clauses) {
    final fn = p.function;
    if (fn.asyncMarker != AsyncMarker.Sync) {
      throw Unsupported('async (${fn.asyncMarker.name})');
    }
    if (fn.typeParameters.isNotEmpty) throw Unsupported('generic method');
    if (p.isSetter) throw Unsupported('setter');
    final body = fn.body;
    if (body == null) throw Unsupported('no body');
    final m = _Mutated();
    body.accept(m);
    mutable = m.vars;
    enter(p);
    returnType = fn.returnType;
    method = specKey(p).split(' ').last;
    loops = 0;
    asserts = 0;
    temps = 0;
    closureType = null;
    if (fn.returnType is FunctionType) {
      final closures = _Closures();
      body.accept(closures);
      if (closures.found.length != 1) {
        throw Unsupported('a function returned that is not one literal');
      }
      closureType = 'clo_$method';
    }
    for (final v in [...fn.positionalParameters, ...fn.namedParameters]) {
      if (mutable.contains(v)) throw Unsupported('a parameter changed');
    }
    final ret = type(fn.returnType);
    final params = [
      if (!p.isStatic) '(self: ${recordName(target!)})',
      for (final v in [...fn.positionalParameters, ...fn.namedParameters])
        '(${varName(v)}: ${type(v.type)})',
    ];
    final name = p.isGetter ? 'get_${ident(p.name.text)}' : ident(p.name.text);
    final code = seq([body], end: () {
      if (ret == 'unit') return '()';
      throw Unsupported('falls off the end of a non-void method');
    });
    final raises =
        code.contains('raise DartAssert') ? '  raises { DartAssert -> false }\n' : '';
    return 'let $name ${params.isEmpty ? '()' : params.join(' ')} : $ret\n'
        '$clauses$raises'
        '= $code\n';
  }

  String constructor(String clauses) {
    final cls = target!;
    final fields = cls.fields.where((f) => !f.isStatic).toList();
    if (fields.isEmpty) throw Unsupported('class without instance fields');
    final ctor = cls.constructors
        .where((c) =>
            c.name.text.isEmpty &&
            c.function.positionalParameters.isEmpty &&
            c.function.namedParameters.isEmpty)
        .firstOrNull;
    if (ctor == null) throw Unsupported('no constructor without parameters');
    if (ctor.initializers.any((i) => i is! SuperInitializer) ||
        (ctor.function.body != null && ctor.function.body is! EmptyStatement)) {
      throw Unsupported('constructor with initializers or a body');
    }
    enter(ctor);
    final parts = <String>[];
    for (final f in fields) {
      final init = f.initializer;
      if (init == null) throw Unsupported('field without initializer');
      parts.add('${fieldName(f)} = ${exprAs(init, f.type)}');
    }
    return 'let create () : ${recordName(cls)}\n$clauses'
        '= { ${parts.join('; ')} }\n';
  }

  String recordDecl(Class c, {required bool mutable}) {
    final fields = c.fields.where((f) => !f.isStatic).map(
        (f) => '${mutable ? 'mutable ' : ''}${fieldName(f)} : ${type(f.type)};');
    return 'type ${recordName(c)} = {\n  ${fields.join('\n  ')}\n}\n';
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

String specKey(Procedure p) {
  if (p.enclosingClass == null) return 'function ${ident(p.name.text)}';
  return p.isGetter
      ? 'method get_${ident(p.name.text)}'
      : 'method ${ident(p.name.text)}';
}

String translate(Library lib, Class? cls, Map<String, String> spec) {
  final tr = Translator(lib, cls, spec);
  final candidates = [
    ...lib.procedures,
    if (cls != null) ...cls.procedures,
  ].where((p) => !p.isAbstract && !p.isSynthetic && !p.isForwardingStub);
  final byKey = {for (final p in candidates) specKey(p): p};
  final methods = byKey.keys.map((k) => k.split(' ').last).toSet();
  for (final key in spec.keys) {
    final loop = RegExp(r'^(?:loop|step) (\w+) \d+$').firstMatch(key);
    if ((key.startsWith('method ') || key.startsWith('function ')) &&
            !byKey.containsKey(key) ||
        loop != null && !methods.contains(loop.group(1))) {
      throw Unsupported('the spec names $key, which the code does not have');
    }
  }
  if (cls != null) {
    for (final f in cls.fields.where((f) => !f.isStatic)) {
      tr.fieldName(f);
    }
  }
  // What the spec names, then what that calls, callees first.
  final bodies = <Procedure, String>{};
  final vals = <Procedure, String>{};
  final callees = <Procedure, Set<Procedure>>{};
  final order = <Procedure>[];
  void visit(Procedure p, Set<Procedure> stack) {
    if (bodies.containsKey(p)) return;
    if (!stack.add(p)) throw Unsupported('recursion');
    final before = tr.usedProcs.toSet();
    tr.usedProcs.clear();
    final applied = tr.applies.length;
    final body = [
      tr.procedure(p, spec[specKey(p)] ?? ''),
      ...tr.applies.sublist(applied),
    ].join('\n');
    final calls = tr.usedProcs.toSet();
    tr.usedProcs
      ..clear()
      ..addAll(before);
    for (final q in calls) {
      visit(q, stack);
    }
    stack.remove(p);
    bodies[p] = body;
    vals[p] = 'val ${body.split('\n= ').first.substring('let '.length)}';
    callees[p] = calls;
    order.add(p);
  }

  for (final key in spec.keys) {
    final p = byKey[key];
    if (p != null) visit(p, {});
  }
  final news = [for (final c in tr.constructed) tr.constructorVal(c)];
  final create = cls != null && spec.containsKey('create')
      ? tr.constructor(spec['create']!)
      : null;
  final name = cls?.name ?? ident(lib.importUri.pathSegments.last
      .replaceAll('.dart', ''));
  const header = [
    '  use int.Int',
    '  use option.Option',
    '  use map.Map',
    '  use bool.Bool',
    '  use bv.BV64 as B',
    '  use seq.Seq as S',
    '  use dart.Core',
  ];
  final out = StringBuffer()
    ..writeln('(* Generated by kernel2why.dart from Kernel of '
        '${lib.importUri}${cls == null ? '' : ', class ${cls.name}'}.')
    ..writeln('   ${name}Defs holds the types, the objects and the spec\'s '
        'definitions; each')
    ..writeln('   method is proved in a module of its own, which sees the '
        'lemma groups it')
    ..writeln('   names and the contracts of the methods it calls. *)')
    ..writeln('module ${name}Defs')
    ..writeln(header.join('\n'))
    ..writeln();
  final lits = tr.strings.entries.toList();
  for (final l in lits) {
    out.writeln('val constant ${l.value} : dstring  (* "${l.key}" *)');
  }
  for (var i = 0; i < lits.length; i++) {
    for (var j = i + 1; j < lits.length; j++) {
      out.writeln('axiom distinct_${lits[i].value}_${lits[j].value}: '
          '${lits[i].value} <> ${lits[j].value}');
    }
  }
  for (final e in tr.enums.entries) {
    final elems = e.key.fields
        .where((f) => f.isEnumElement)
        .map((f) => tr.enumCtor(e.key, f.name.text))
        .toList();
    out
      ..writeln('type ${e.value} = ${elems.join(' | ')}')
      ..writeln('let eq_${e.value} (a b: ${e.value}) : bool '
          'ensures { result <-> a = b }')
      ..writeln('= match a, b with')
      ..writeln(elems.map((c) => '  | $c, $c -> true').join('\n'))
      ..writeln('  | _ -> false')
      ..writeln('  end')
      ..writeln();
  }
  // Objects first, then the values that hold them, then what objects hold.
  for (final v in tr.views.keys) {
    out.writeln('type ${tr.recordName(v)}');
  }
  out.writeln();
  for (final d in tr.dataClasses.keys) {
    out.writeln(tr.recordDecl(d, mutable: false));
  }
  for (final r in tr.records.entries) {
    if (r.value.isEmpty) throw Unsupported('a record whose fields have no type');
    final fields = r.value.entries.map((f) => '${f.key} : ${f.value}');
    out.writeln('type ${r.key} = { ${fields.join('; ')} }');
  }
  for (final t in tr.closureTypes) {
    out.writeln(t);
  }
  for (final v in tr.views.entries) {
    for (final m in v.value.entries) {
      out.writeln('val function ${m.key} (o: ${tr.recordName(v.key)}) : ${m.value}');
    }
    for (final m in (tr.heap[v.key] ?? const <String, String>{}).entries) {
      out.writeln('val ref ${m.key} : map ${tr.recordName(v.key)} ${m.value}');
    }
    if (tr.constructed.any((c) => c.enclosingClass == v.key)) {
      out.writeln('val ref alloc_${tr.recordName(v.key)} : '
          'map ${tr.recordName(v.key)} bool');
    }
  }
  for (final n in news) {
    out.writeln(n);
  }
  for (final n in tr.labels.values) {
    out.writeln('exception Break_$n');
  }
  if (cls != null && cls.fields.any((f) => !f.isStatic)) {
    out.writeln(tr.recordDecl(cls, mutable: true));
  }
  final consts = [
    ...lib.fields,
    if (cls != null) ...cls.fields,
  ].where((f) => f.isStatic && f.isConst);
  for (final f in consts) {
    final value = switch (f.initializer) {
      IntLiteral(:final value) => value,
      ConstantExpression(constant: IntConstant(:final value)) => value,
      _ => null,
    };
    if (value != null) {
      out.writeln('  constant ${ident(f.name.text)} : B.t = ${bv(value)}');
    }
  }
  out.writeln();
  for (final v in tr.closureVals) {
    out.writeln(v);
  }
  if (spec['preamble'] != null) out.writeln(spec['preamble']);
  if (create != null) out.writeln(create);
  out.writeln('end');
  final groups = [
    for (final k in spec.keys)
      if (k.startsWith('lemmas ')) k.substring('lemmas '.length),
  ];
  List<String> uses(String key) {
    final named = (spec['uses $key'] ?? '').split(' ').where((g) => g.isNotEmpty);
    for (final g in named) {
      if (!groups.contains(g)) {
        throw Unsupported('$key uses lemmas $g, which the spec does not have');
      }
    }
    return [for (final g in named) '  use Lemmas_$g'];
  }

  for (final g in groups) {
    out
      ..writeln()
      ..writeln('module Lemmas_$g')
      ..writeln(header.join('\n'))
      ..writeln('  use ${name}Defs')
      ..writeln(uses('lemmas $g').join('\n'))
      ..writeln(spec['lemmas $g'])
      ..writeln('end');
  }
  for (final p in order) {
    out
      ..writeln()
      ..writeln('module Method_${bodies[p]!.split(' ')[1]}')
      ..writeln(header.join('\n'))
      ..writeln('  use ${name}Defs')
      ..writeln(uses(specKey(p)).join('\n'));
    for (final q in order.where(callees[p]!.contains)) {
      out.writeln(vals[q]);
    }
    out
      ..writeln(bodies[p])
      ..writeln('end');
  }
  if (spec['epilogue'] != null) {
    out
      ..writeln()
      ..writeln('module Epilogue')
      ..writeln(header.join('\n'))
      ..writeln('  use ${name}Defs')
      ..writeln([for (final g in groups) '  use Lemmas_$g'].join('\n'));
    for (final p in order) {
      out.writeln(vals[p]);
    }
    out
      ..writeln(spec['epilogue'])
      ..writeln('end');
  }
  return out.toString();
}

void coverage(Component c, String prefix) {
  final reasons = <String, int>{};
  final perLib = <String, List<int>>{};
  var ok = 0, total = 0;
  for (final lib in c.libraries) {
    final uri = lib.importUri.toString();
    if (!uri.startsWith(prefix)) continue;
    final counts = perLib.putIfAbsent(uri, () => [0, 0]);
    for (final cls in lib.classes) {
      for (final p in cls.procedures) {
        if (p.isAbstract || p.isSynthetic || p.isForwardingStub) continue;
        total++;
        counts[1]++;
        try {
          final tr = Translator(lib, cls);
          for (final f in cls.fields.where((f) => !f.isStatic)) {
            tr.fieldName(f);
            tr.type(f.type);
          }
          tr.procedure(p, '');
          ok++;
          counts[0]++;
        } on Unsupported catch (u) {
          final r = u.reason.replaceAll(RegExp(r'type \w+'), 'type <class>');
          reasons[r] = (reasons[r] ?? 0) + 1;
        }
      }
    }
  }
  print('methods translated: $ok / $total');
  print('\nper library (translated / methods):');
  final libs = perLib.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
  for (final e in libs) {
    if (e.value[1] == 0) continue;
    print('  ${e.value[0].toString().padLeft(3)} / '
        '${e.value[1].toString().padLeft(3)}  ${e.key.replaceFirst(prefix, '')}');
  }
  print('\nfirst blocking construct, by count:');
  final sorted = reasons.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  for (final e in sorted) {
    print('  ${e.value.toString().padLeft(4)}  ${e.key}');
  }
}

void main(List<String> args) {
  if (args.length < 3) {
    stderr.writeln('usage: see the header of kernel2why.dart');
    exit(64);
  }
  final component = loadComponentFromBinary(args[1]);
  if (args[0] == 'coverage') {
    coverage(component, args[2]);
    return;
  }
  final lib =
      component.libraries.firstWhere((l) => l.importUri.toString() == args[2]);
  final cls = args[3] == '-'
      ? null
      : lib.classes.firstWhere((c) => c.name == args[3]);
  try {
    stdout.write(translate(lib, cls, readSpec(args[4])));
  } on Unsupported catch (u) {
    stderr.writeln('unsupported: $u');
    exit(1);
  }
}
