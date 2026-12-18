// Translates a subset of Dart Kernel (.dill) into WhyML (Why3), for
// formal/why3/check.sh. Reads package:kernel at the SDK tag of the Dart that
// compiled the .dill, whose AST it follows.
//
// Usage:
//   dart kernel2why.dart translate <file.dill> <library-uri> <Class|-> <spec.mlw>
//   dart kernel2why.dart coverage  <file.dill> <library-uri-prefix>
//   dart kernel2why.dart safety    <file.dill> <library-uri-prefix> <out-dir>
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

part 'kernel_queries.dart';
part 'kernel_translate.dart';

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

  /// No contract at all: each function may diverge and throw what it
  /// throws, and proves only Dart's own obligations (no null unwrapped, no
  /// index out of range, no overflow where Dart's int wraps, every assert).
  final bool specFree;

  Translator(this.library, this.target,
      [this.spec = const {}, this.specFree = false]);

  /// With no contract, the asserts a method opens with are what it
  /// requires of its caller, which a caller translated with it proves.
  String entryAsserts(Statement body) {
    final out = StringBuffer();
    for (final st in body is Block ? body.statements : [body]) {
      if (st is! AssertStatement) break;
      final wasTerm = term;
      term = true;
      try {
        out.writeln('  requires { ${expr(st.condition)} }');
      } finally {
        term = wasTerm;
      }
    }
    return out.toString();
  }

  /// With no contract, what the target's one constructor asserts of the
  /// final fields it sets from its parameters holds of every instance: each
  /// method requires it of `self`.
  String classInvariant() {
    final cls = target;
    if (cls == null) return '';
    final ctors = cls.constructors.where((c) => !c.isSynthetic).toList();
    if (ctors.length != 1) return '';
    final c = ctors.single;
    final fieldOf = <VariableDeclaration, Field>{
      for (final i in c.initializers.whereType<FieldInitializer>())
        if (i.value case VariableGet(:final variable) when i.field.isFinal)
          variable: i.field,
    };
    final out = StringBuffer();
    for (final a in c.initializers.whereType<AssertInitializer>()) {
      final saved = {for (final v in fieldOf.keys) v: names[v]};
      fieldOf.forEach((v, f) => names[v] = '(self.${fieldName(f)})');
      final wasTerm = term;
      term = true;
      try {
        final reads = _AllReads();
        a.statement.condition.accept(reads);
        if (!reads.variables.every(fieldOf.containsKey)) continue;
        out.writeln('  requires { ${expr(a.statement.condition)} }');
      } on Unsupported {
        continue;
      } finally {
        term = wasTerm;
        saved.forEach((v, n) => n == null ? names.remove(v) : names[v] = n);
      }
    }
    return out.toString();
  }

  /// With no contract, a counting loop's counter stays at or above where it
  /// started: a loop variable set from a literal at least 0 that only the
  /// update's `+ 1` changes.
  String counterInvariant(ForStatement s) {
    final out = StringBuffer();
    for (final v in s.variables) {
      final init = v.initializer;
      if (init is! IntLiteral || init.value < 0) continue;
      final writes = _SetsOf(v);
      s.body.accept(writes);
      if (writes.count != 0 || s.updates.length != 1) continue;
      final u = s.updates.single;
      if (u is VariableSet &&
          u.variable == v &&
          u.value is InstanceInvocation &&
          (u.value as InstanceInvocation).name.text == '+' &&
          (u.value as InstanceInvocation).receiver is VariableGet &&
          ((u.value as InstanceInvocation).receiver as VariableGet).variable == v &&
          (u.value as InstanceInvocation).arguments.positional.single is IntLiteral &&
          ((u.value as InstanceInvocation).arguments.positional.single as IntLiteral)
                  .value ==
              1) {
        out.writeln('    invariant { B.sle ${bv(init.value)} ${varName(v)} }');
      }
    }
    return out.toString();
  }

  /// With no contract, each list local the loop changes only by setting
  /// its elements keeps its length through the loop.
  String lengthsKept(Statement loop, int n) {
    final declared = _Declared();
    loop.accept(declared);
    final out = StringBuffer();
    for (final v in mutable) {
      if (declared.variables.contains(v)) continue;
      final t = v.type;
      if (t is! InterfaceType || !_isList(t.classNode)) continue;
      final uses = _LengthKept(v);
      loop.accept(uses);
      if (uses.used && uses.kept) {
        out.writeln('    invariant { S.length ${varName(v)} = '
            'S.length (${varName(v)} at Loop$n) }');
      }
    }
    return out.toString();
  }

  /// The clauses a function with no contract takes: it may diverge, and
  /// an explicit throw is the code's to make.
  String freeClauses(String code) => specFree
      ? '${code.contains('while ') || code.contains('let rec ') ? '  diverges\n' : ''}'
          '${code.contains('raise DartThrow') ? '  raises { DartThrow }\n' : ''}'
      : '';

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

  /// The type parameters of classes the code names, each an abstract type.
  final Map<TypeParameter, String> typeParams = {};

  /// An enum's instance fields read, each a function of the value
  /// defined by its elements' constants.
  final Map<Field, String> enumFields = {};
  final List<String> enumFieldDefs = [];

  /// Each type a value is seen at as an `Object`, by the tag its injection
  /// into `dobject` is named by: `obj_<tag>`, `is_<tag>`, `as_<tag>`.
  final Map<String, String> objTags = {};

  /// `Object`, `Object?` or `dynamic`: a value whose type the code tests.
  bool isObject(DartType t) =>
      t is DynamicType || (t is InterfaceType && _isCore(t.classNode, 'Object'));

  bool nullableAt(DartType t) =>
      t is DynamicType || t.nullability == Nullability.nullable;

  /// The tag of [t], a type that is not `Object`, made non-nullable.
  String objTag(DartType t) {
    final w = type(t.withDeclaredNullability(Nullability.nonNullable));
    final tag = w
        .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    objTags[tag] = w;
    return tag;
  }

  String enumField(Class cls, Field f) {
    final known = enumFields[f];
    if (known != null) return known;
    final name = enumFields[f] = 'ef_${ident(cls.name)}_${ident(f.name.text)}';
    final self = type(InterfaceType(cls, Nullability.nonNullable));
    final ret = type(f.type);
    final arms = <String>[];
    for (final el in cls.fields.where((x) => x.isEnumElement)) {
      final init = el.initializer;
      if (init is! ConstantExpression || init.constant is! InstanceConstant) {
        throw Unsupported('enum element without a constant');
      }
      final v = (init.constant as InstanceConstant).fieldValues[f.fieldReference];
      if (v == null) throw Unsupported('enum element without ${f.name.text}');
      final value = constant(v);
      final wrapped = f.type.nullability == Nullability.nullable && v is! NullConstant
          ? '(Some $value)'
          : value;
      arms.add('  | ${enumCtor(cls, el.name.text)} -> $wrapped');
    }
    enumFieldDefs.add('let function $name (o: $self) : $ret =\n  match o with\n'
        '${arms.join('\n')}\n  end');
    return name;
  }

  String enumCtor(Class cls, String element) =>
      '${cls.name.replaceFirst(RegExp(r'^_+'), 'P')}_$element';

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
    if (t is DynamicType) return '(option dobject)';
    if (t is TypeParameterType && t.parameter.declaration is Class) {
      // A class's type parameter: one abstract type for every one, nothing
      // known of its values, so a member read through an instance whose
      // parameter is another class's types the same.
      final n = typeParams.putIfAbsent(t.parameter, () => 'tparam');
      return t.nullability == Nullability.nullable ? '(option $n)' : n;
    }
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
      if (_isCore(c, 'Object')) return 'dobject';
      if (_isCore(c, 'int')) return 'B.t';
      if (_isCore(c, 'bool')) return 'bool';
      if (_isCore(c, 'String')) return 'dstring';
      if (_isCore(c, 'Uri')) return 'uri';
      if (_isCore(c, 'DateTime')) return 'datetime';
      if (_isCore(c, 'Duration')) return 'B.t';
      if (_isCore(c, 'Map')) {
        return '(map ${type(t.typeArguments[0])} '
            '(option ${type(t.typeArguments[1])}))';
      }
      if (_isCore(c, 'Set')) return '(map ${type(t.typeArguments[0])} bool)';
      if (_isCore(c, 'MapEntry')) {
        return '(${type(t.typeArguments[0])}, ${type(t.typeArguments[1])})';
      }
      if (_isBytes(c)) return '(S.seq B.t)';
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
    final from = typeOf(e);
    if (to is InterfaceType &&
        _isList(to.classNode) &&
        !_isBytes(to.classNode) &&
        isSet(from) &&
        from.nullability == Nullability.nonNullable) {
      // A set where an iterable is asked for: its elements in some order.
      return '(set_to_list ${expr(e)})';
    }
    if (isObject(to) && !isObject(from) && from is! NeverType && from is! NullType) {
      final tag = objTag(from);
      final s = expr(e);
      if (nullableAt(from)) {
        if (!nullableAt(to)) throw Unsupported('a nullable value as an Object');
        return '(match $s with None -> None | Some v_up -> Some (obj_$tag v_up) end)';
      }
      return nullableAt(to) ? '(Some (obj_$tag $s))' : '(obj_$tag $s)';
    }
    final s = expr(e);
    if (to is! DynamicType &&
        to is! VoidType &&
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
      if (_isCore(cls, 'Duration')) {
        final us = c.fieldValues.values.single;
        if (us is IntConstant) return bv(us.value);
        throw Unsupported('constant Duration');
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
    if (c is ListConstant) {
      return c.entries.reversed.fold(
          'S.empty', (s, x) => '(S.cons ${constantAs(x, c.typeArgument)} $s)');
    }
    if (!term && c is SetConstant) {
      final items = c.entries.reversed.fold(
          'S.empty', (s, x) => '(S.cons ${constantAs(x, c.typeArgument)} $s)');
      return '(set_add_seq (set_empty ()) $items)';
    }
    if (c is RecordConstant) {
      if (c.positional.isNotEmpty) throw Unsupported('positional record');
      final r = recordType(c.recordType);
      final parts = [
        for (final f in c.recordType.named)
          '${r}_${ident(f.name)} = ${constantAs(c.named[f.name]!, f.type)}',
      ];
      return '{ ${parts.join('; ')} }';
    }
    throw Unsupported('constant ${c.runtimeType}');
  }

  /// [c] where a value of type [to] is expected: a non-null value in a
  /// nullable place is `Some`.
  String constantAs(Constant c, DartType to) {
    final s = constant(c);
    if (c is NullConstant || to.nullability != Nullability.nullable) return s;
    return '(Some $s)';
  }

  static const _intOps = {
    '+': 'B.add', '-': 'B.sub', '*': 'B.mul', '<': 'B.slt', '<=': 'B.sle',
    '>': 'B.sgt', '>=': 'B.sge', '&': 'B.bw_and', '|': 'B.bw_or',
    '^': 'B.bw_xor',
  };

  List<Expression> args0(InstanceInvocation e) => e.arguments.positional;

  /// A Duration's microseconds in each unit a getter reads it in.
  static const _durationUnits = {
    'inMicroseconds': 1,
    'inMilliseconds': 1000,
    'inSeconds': 1000000,
    'inMinutes': 60000000,
    'inHours': 3600000000,
    'inDays': 86400000000,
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
        case 'remove':
          final p = place(e.receiver);
          if (p == null) throw Unsupported('change to a collection not owned');
          return '(let rm_k = ${expr(args.single)} in let rm_v = map_get $self rm_k in '
              'begin $p <- map_remove $self rm_k; rm_v end)';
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
        if (promoted != null && isObject(e.variable.type) && !isObject(promoted)) {
          if (promoted.nullability == Nullability.nullable) {
            throw Unsupported('an Object promoted to a nullable type');
          }
          final inner = nullableAt(e.variable.type) ? '(unwrap $n)' : n;
          return '(as_${objTag(promoted)} $inner)';
        }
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
      case StringConcatenation():
        // Interpolation: each part a string, a value through its toString,
        // which the model leaves open.
        final parts = [
          for (final x in e.expressions)
            switch (typeOf(x)) {
              InterfaceType(classNode: final c, nullability: Nullability.nonNullable)
                  when _isCore(c, 'String') =>
                expr(x),
              _ => '(show ${expr(x)})',
            },
        ];
        if (parts.isEmpty) return stringLit('');
        return parts.reduce((a, b) => '(str_concat $a $b)');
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
        if (t.enclosingClass != null &&
            _isCore(t.enclosingClass!, 'Duration') &&
            t.name.text == 'zero') {
          return 'B.zeros';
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
        if (owner != null && _isCore(owner, 'Duration')) {
          final unit = _durationUnits[t.name.text];
          final r = expr(e.receiver);
          if (unit == 1) return r;
          if (unit != null) return '(B.sdiv $r ${bv(unit)})';
          if (t.name.text == 'isNegative') {
            return term ? '(B.slt $r B.zeros)' : '(int_lt $r B.zeros)';
          }
          throw Unsupported('get of Duration.${t.name.text}');
        }
        if (t is Field && owner != null && owner.isEnum && !t.isStatic) {
          return '(${enumField(owner, t)} ${expr(e.receiver)})';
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
          return '(self.${fieldName(t)} <- ${exprAs(e.value, t.type)})';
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
        if (owner != null &&
            (_isCore(owner, 'num') ||
                _isCore(owner, 'int') ||
                _isCore(owner, 'Duration'))) {
          final op = e.name.text;
          if ((op == '~/' || op == '%') && args0(e).length == 1) {
            if (term) throw Unsupported('division in a closure');
            return '(${op == '%' ? 'int_mod' : 'int_div'} ${expr(e.receiver)} '
                '${expr(args0(e).single)})';
          }
          final args = e.arguments.positional;
          if (_intOps.containsKey(op) && args.length == 1) {
            final fn = term ? _intOps[op] : _intCalls[op] ?? _intOps[op];
            return '($fn ${expr(e.receiver)} ${expr(args.single)})';
          }
          if (op == '<<' && args.length == 1) {
            if (term) throw Unsupported('shift in a closure');
            return '(shl ${expr(e.receiver)} ${expr(args.single)})';
          }
          if ((op == '>>' || op == '>>>') && args.length == 1) {
            if (term) throw Unsupported('shift in a closure');
            return '(${op == '>>' ? 'shr' : 'ushr'} ${expr(e.receiver)} '
                '${expr(args.single)})';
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
          final self = expr(e.receiver);
          final args = [
            self,
            for (final a in e.arguments.positional) expr(a),
            // substring(start) runs to the end.
            if (ext == 'str_substring' && e.arguments.positional.length == 1)
              '(str_length $self)',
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
            '[]=' => '($p <- list_set $p ${expr(args[0])} '
                '${exprAs(args[1], (typeOf(e.receiver) as InterfaceType).typeArguments.single)})',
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
                (t.enclosingClass == null || t.enclosingClass == target) ||
            specFree &&
                t.isStatic &&
                !t.isExternal &&
                !_generated(t) &&
                !t.enclosingLibrary.importUri.isScheme('dart')) {
          // With no contract, a static function of another library the
          // code calls is translated from its own Kernel too.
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
        final lib = t.enclosingLibrary.importUri.toString();
        final at = '$lib::${t.enclosingClass?.name ?? ''}.${t.name.text}';
        final pos = e.arguments.positional;
        switch (at) {
          case 'dart:math::.min' || 'dart:math::.max'
              when _isInt(e.arguments.types.single):
            return '(${t.name.text == 'min' ? 'int_min' : 'int_max'} '
                '${pos.map(expr).join(' ')})';
          case 'dart:core::.EnumName|get#name':
            return '(show ${expr(pos.single)})';
          case 'dart:core::Object.hash':
            return '(hash_of (${pos.map(expr).join(', ')}))';
          case 'dart:core::Set.of'
              when typeOf(pos.single) is InterfaceType &&
                  _isList((typeOf(pos.single) as InterfaceType).classNode):
            return '(set_add_seq (set_empty ()) ${expr(pos.single)})';
          case 'dart:core::Set.of':
            return expr(pos.single);
          case 'dart:typed_data::Uint8List.fromList':
            return '(bytes_of ${expr(pos.single)})';
          case 'dart:typed_data::Uint8List.sublistView':
            final whole = expr(pos[0]);
            final start = pos.length > 1 ? expr(pos[1]) : 'B.zeros';
            if (pos.length > 2 && !_isInt(typeOf(pos[2]))) {
              throw Unsupported('a view whose end may be null');
            }
            final end = pos.length > 2 ? expr(pos[2]) : '(list_length $whole)';
            return '(list_sublist $whole $start $end)';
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
        if (_isCore(cls, 'Duration')) {
          const factor = {
            'days': 86400000000,
            'hours': 3600000000,
            'minutes': 60000000,
            'seconds': 1000000,
            'milliseconds': 1000,
            'microseconds': 1,
          };
          final parts = [
            for (final n in e.arguments.named)
              factor[n.name] == 1
                  ? expr(n.value)
                  : '(B.mul ${expr(n.value)} ${bv(factor[n.name]!)})',
          ];
          return parts.isEmpty ? 'B.zeros' : parts.reduce((a, b) => '(B.add $a $b)');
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
        if (isObject(from) && to.nullability == Nullability.nonNullable) {
          final o = expr(e.operand);
          if (isObject(to)) return nullableAt(from) ? '(not (is_none $o))' : 'true';
          final tag = objTag(to);
          return nullableAt(from)
              ? '(match $o with None -> false | Some v_is -> is_$tag v_is end)'
              : '(is_$tag $o)';
        }
        if (to is RecordType &&
            from is RecordType &&
            from.nullability == Nullability.nullable &&
            to.named.map((f) => f.name).join(',') ==
                from.named.map((f) => f.name).join(',')) {
          return '(not (is_none ${expr(e.operand)}))';
        }
        throw Unsupported('is test');
      case AsExpression():
        final from = typeOf(e.operand);
        final to = e.type;
        if (!e.isUnchecked && isObject(from) && !isObject(to) && to is! DynamicType) {
          if (term) throw Unsupported('cast in a closure');
          final o = expr(e.operand);
          final tag = objTag(to);
          final toNull = to.nullability == Nullability.nullable;
          if (!nullableAt(from)) {
            return toNull ? '(Some (cast_$tag $o))' : '(cast_$tag $o)';
          }
          if (toNull) {
            return '(match $o with None -> None | Some v_as -> Some (cast_$tag v_as) end)';
          }
          return '(cast_$tag (unwrap $o))';
        }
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
    'String.toUpperCase': 'str_upper',
    'String.indexOf': 'str_index_of',
    'Uri.toString': 'uri_show',
    'String.length': 'str_length',
    'String.isEmpty': 'str_is_empty',
    'String.endsWith': 'str_ends_with',
    'String.substring': 'str_substring',
    'String.trim': 'str_trim',
    'String.contains': 'str_contains',
    'String.startsWith': 'str_starts_with',
    'String.isNotEmpty': 'str_is_not_empty',
    'String.compareTo': 'str_compare',
    'String.split': 'str_split',
    'String.replaceAll': 'str_replace_all',
    'String.+': 'str_concat',
    'Uri.fragment': 'uri_fragment',
    'Uri.hasAuthority': 'uri_has_authority',
    'Iterable.contains': 'seq_contains',
    'List.contains': 'seq_contains',
    'DateTime.isAfter': 'dt_is_after',
    'DateTime.compareTo': 'dt_compare',
    'DateTime.isBefore': 'dt_is_before',
    'DateTime.difference': 'dt_diff',
    'DateTime.add': 'dt_add',
    'DateTime.subtract': 'dt_subtract',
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
        '$clauses${freeClauses(body)}$raises= $body';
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
    return '(${procName(t)}${args.isEmpty ? ' ()' : ' ${args.join(' ')}'})';
  }

  /// A procedure's WhyML name: its own for the target's and the library's
  /// functions, else led by its class or library, as another library's.
  String procName(Procedure t) {
    final base = t.isGetter ? 'get_${ident(t.name.text)}' : ident(t.name.text);
    if (t.enclosingLibrary == library &&
        (t.enclosingClass == null || t.enclosingClass == target)) {
      return base;
    }
    final owner = t.enclosingClass?.name ??
        t.enclosingLibrary.importUri.pathSegments.last.replaceAll('.dart', '');
    return 'x_${ident(owner)}_$base';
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
        final nullable = on.nullability == Nullability.nullable;
        for (final c in s.cases) {
          final patterns = [
            if (c.isDefault) '_',
            for (final x in c.expressions)
              x is ConstantExpression
                  ? x.constant is NullConstant
                      ? 'None'
                      : nullable
                          ? '(Some ${constant(x.constant)})'
                          : constant(x.constant)
                  : throw Unsupported('case ${x.runtimeType}'),
          ];
          covered += c.expressions.length;
          arms.add('| ${patterns.join(' | ')} -> ${seq([c.body, ...rest], end: end)}');
        }
        final values = on.classNode.fields.where((f) => f.isEnumElement).length +
            (nullable ? 1 : 0);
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
        final kept = spec['loop $method $n'] == null && specFree
            ? lengthsKept(s, n)
            : '';
        final invariant = spec['loop $method $n'] ?? kept;
        loopDepth++;
        final c = expr(s.condition);
        final body = stepped(n, seq([s.body], end: () => '()'));
        loopDepth--;
        return '(${kept.isEmpty ? '' : 'label Loop$n in '}'
            'while $c do\n$invariant    $body\n  done;\n'
            '  ${seq(rest, end: end)})';
      case ForStatement():
        // `for (init; c; update) body`, the iterator form a for-in lowers
        // to taken above where its declaration is seen.
        final n = ++loops;
        final kept = spec['loop $method $n'] == null && specFree
            ? lengthsKept(s, n)
            : '';
        final invariant = spec['loop $method $n'] ??
            (specFree ? counterInvariant(s) + kept : '');
        final c = s.condition;
        loopDepth++;
        final cond = c == null ? 'true' : expr(c);
        final body = stepped(n, seq([s.body], end: () => '()'));
        final updates = [for (final u in s.updates) 'let _ = ${expr(u)} in'];
        loopDepth--;
        final loop = '(${kept.isEmpty ? '' : 'label Loop$n in '}'
            'while $cond do\n$invariant    (let _ = $body in '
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
    final kept = spec['loop $method $n'] == null && specFree
        ? lengthsKept(loop, n)
        : '';
    final invariant = spec['loop $method $n'] ?? kept;
    final x = varName(first);
    final s = isSet(typeOf(list))
        ? '(set_to_list ${collection(list)})'
        : expr(list);
    loopDepth++;
    final code = stepped(n, seq(ss.sublist(1), end: () => '()'));
    loopDepth--;
    return '(let s_$n = $s in\n'
        '  (${kept.isEmpty ? '' : 'label Loop$n in '}'
        'for i_$n = 0 to S.length s_$n - 1 do\n'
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
    final name = procName(p);
    final code = seq([body], end: () {
      if (ret == 'unit') return '()';
      throw Unsupported('falls off the end of a non-void method');
    });
    final raises =
        code.contains('raise DartAssert') ? '  raises { DartAssert -> false }\n' : '';
    final assumed = specFree
        ? '${entryAsserts(body)}${p.isStatic ? '' : classInvariant()}'
        : '';
    final args = params.isEmpty ? '()' : params.join(' ');
    // Assumptions that contradict each other prove every goal: false must
    // not follow from them.
    final vacuity = assumed.isEmpty
        ? ''
        : 'let vacuity_$name $args : unit\n$assumed  ensures { false }\n= ()\n';
    return 'let $name $args : $ret\n'
        '$clauses$assumed${freeClauses(code)}$raises'
        '= $code\n$vacuity';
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
