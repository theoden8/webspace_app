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
part 'kernel_calls.dart';
part 'kernel_collections.dart';
part 'kernel_values.dart';
part 'kernel_core.dart';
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

  /// The view types a constant of a class with no fields was named at.
  final Set<String> fieldless = {};

  /// Methods of the app's other classes the code calls, as the function
  /// each is declared as.
  final Map<String, String> foreignMethods = {};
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

  /// How many break labels the translation has numbered, a statement
  /// translated twice taking a second.
  int labelsMade = 0;
  final Map<String, String> spec;
  static TypeEnvironment? _env;
  StaticTypeContext? ctx;
  DartType? returnType;
  String method = '';
  int loops = 0;
  int asserts = 0;
  int temps = 0;

  /// Whether a StringBuffer read now is the receiver of its own member.
  bool bufferWritten = false;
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

  /// The proposed invariants a translation read.
  final usedProposals = <String>{};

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

  void enter(Member m) {
    ctx = StaticTypeContext(m, env);
    _member = m;
  }

  Member? _member;

  String recordName(Class c) => ident(c.name);

  String initials(Class c) => _capitals(c);

  String _capitals(Class c) =>
      c.name.replaceAll(RegExp(r'[^A-Z]'), '').toLowerCase();

  /// [member] of [c] as a WhyML name, led by [c]'s capitals. Where other
  /// classes of the program with the same capitals have a member of that
  /// name, the shortest class name (then the first in order) keeps the
  /// short form and every other is led by its whole name, so a name does
  /// not hang on which class a translation meets first.
  String memberName(Class c, String member) {
    final short = '${_capitals(c)}_${ident(member)}';
    final owner = _memberOwners.putIfAbsent(short, () {
      final rivals = [
        for (final l in c.enclosingLibrary.enclosingComponent!.libraries)
          for (final k in l.classes)
            if (_capitals(k) == _capitals(c) &&
                k.members.any((m) => m.name.text == member))
              k.name,
      ]..sort((x, y) =>
          x.length != y.length ? x.length - y.length : x.compareTo(y));
      return rivals.isEmpty ? c.name : rivals.first;
    });
    return owner == c.name
        ? short
        : '${ident(c.name).toLowerCase()}_${ident(member)}';
  }

  final Map<String, String> _memberOwners = {};

  /// A local Kernel made (no name, or a `#` or `:` one) is `tmp_<k>`, k
  /// counting them in the order the method meets them.
  String varName(VariableDeclaration v) => names.putIfAbsent(v, () {
        final dart = v.name;
        if (dart == null || dart.startsWith('#') || dart.startsWith(':')) {
          return 'tmp_${temps++}';
        }
        var n = ident(dart);
        if (fieldNames.values.contains(n) || _procNames.contains(n)) n = '${n}_';
        return n;
      });

  /// The procedures the member being translated calls, by the names they
  /// take here, which its locals must not shadow.
  Set<String> get _procNames => _member == null
      ? const {}
      : _calledBy.putIfAbsent(_member!, () {
        final called = _Calls();
        _member!.accept(called);
        return {for (final p in called.procedures) procName(p)};
      });

  final Map<Member, Set<String>> _calledBy = {};

  /// A class whose fields are all final and set straight from parameters of
  /// its one generative constructor becomes an immutable record.
  bool isDataClass(Class c) => c != target && _dataShaped(c);

  /// Whether [c]'s one constructor sets each of its final fields from a
  /// parameter, so a value of it is its record of them.
  bool _dataShaped(Class c) {
    // Its record holds its own fields, so none may come from a superclass.
    for (var s = c.superclass; s != null; s = s.superclass) {
      if (s.fields.any((f) => !f.isStatic)) return false;
    }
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
            : memberName(cls, f.name.text);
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

  /// `Object`, `Object?` or `dynamic`, or an abstract class of the app's
  /// some other class of it extends or implements: a value whose type the
  /// code tests, a `dobject`.
  bool isObject(DartType t) =>
      t is DynamicType ||
      (t is InterfaceType &&
          (_isCore(t.classNode, 'Object') || isFamily(t.classNode)));

  /// An abstract class of the app's (not the translated one) that another
  /// class of the app's extends or implements: its values are `dobject`s,
  /// each of the class it was made as, which `is_fam_<name>` holds of.
  bool isFamily(Class c) =>
      c != target &&
      c.isAbstract &&
      !c.isEnum &&
      !c.enclosingLibrary.importUri.isScheme('dart') &&
      (_subtyped(c) ||
          // An abstract class below a family stands for whatever implements
          // it, so its values are the family's.
          [c.supertype, c.mixedInType, ...c.implementedTypes].any(
              (s) => s != null && isFamily(s.classNode)));

  bool _subtyped(Class c) {
    final component = c.enclosingLibrary.enclosingComponent;
    if (component == null) return false;
    final known = _subtypedIn[component] ??= {
      for (final l in component.libraries)
        if (!l.importUri.isScheme('dart'))
          for (final k in l.classes)
            for (final s in [k.supertype, k.mixedInType, ...k.implementedTypes])
              if (s != null) s.classNode,
    };
    return known.contains(c);
  }

  static final Map<Component, Set<Class>> _subtypedIn = {};

  /// The family classes a value is tested or cast as.
  final Map<String, Class> families = {};

  /// The class each `Object` tag was made for, where it is one of the app's.
  final Map<String, Class> objClasses = {};

  /// The tag [t]'s test and cast go by: a family's `fam_<name>`, else its
  /// `Object` tag.
  String testTag(DartType t) {
    final n = t.withDeclaredNullability(Nullability.nonNullable);
    if (n is InterfaceType && isFamily(n.classNode)) {
      final tag = 'fam_${ident(n.classNode.name)}';
      families[tag] = n.classNode;
      return tag;
    }
    return objTag(t);
  }

  /// The tag of [t], a type that is not `Object`, made non-nullable.
  String objTag(DartType t) {
    final w = type(t.withDeclaredNullability(Nullability.nonNullable));
    final tag = w
        .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    objTags[tag] = w;
    final n = t.withDeclaredNullability(Nullability.nonNullable);
    if (n is InterfaceType) objClasses[tag] = n.classNode;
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

  /// An enum value's index, its place among the elements.
  String enumIndex(Class cls) {
    final name = 'ei_${ident(cls.name)}';
    if (enumIndexes.add(name)) {
      final self = type(InterfaceType(cls, Nullability.nonNullable));
      final els = cls.fields.where((x) => x.isEnumElement).toList();
      enumFieldDefs.add('let function $name (o: $self) : B.t =\n  match o with\n'
          '${[for (var i = 0; i < els.length; i++) '  | ${enumCtor(cls, els[i].name.text)} -> ${bv(i)}'].join('\n')}\n  end');
    }
    return name;
  }

  final Set<String> enumIndexes = {};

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
      (!isDataClass(c) || isFamily(c)) &&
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
    final name = memberName(c, m.name.text);
    final t = type(m is Field ? m.type : (m as Procedure).function.returnType);
    final onHeap = written.contains(m);
    if (onHeap && isFamily(c)) throw Unsupported('a family member on the heap');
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

  /// [t] in a type declaration, where a method's type variable has no
  /// binder.
  String declared(DartType t) {
    final w = type(t);
    if (w.contains("'t_")) throw Unsupported('a generic type in a declaration');
    return w;
  }

  String recordType(RecordType t) {
    if (t.positional.isNotEmpty) {
      // A record of positional fields alone is a tuple.
      if (t.named.isNotEmpty || t.positional.length < 2) {
        throw Unsupported('positional record');
      }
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

  String type(DartType t) {
    if (t is VoidType) return 'unit';
    // Null's one value is None.
    if (t is NullType) return '(option unit)';
    if (t is DynamicType) return '(option dobject)';
    if (t is TypeParameterType) {
      // A class's type parameter: one abstract type for every one, nothing
      // known of its values, so a member read through an instance whose
      // parameter is another class's types the same. A method's is a WhyML
      // type variable, so each call instantiates it.
      final String n;
      if (t.parameter.declaration is Class) {
        n = typeParams.putIfAbsent(t.parameter, () => 'tparam');
      } else {
        // One with a bound is read as its bound, as Dart reads it.
        final bound = t.parameter.bound;
        if (bound is InterfaceType && !_isCore(bound.classNode, 'Object')) {
          final b = type(bound.withDeclaredNullability(Nullability.nonNullable));
          return t.nullability == Nullability.nullable ||
                  bound.nullability == Nullability.nullable
              ? '(option $b)'
              : b;
        }
        n = "'t_${ident(t.parameter.name ?? 'x').toLowerCase()}";
      }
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
        // Named parameters follow the positional ones in name order, as
        // Kernel sorts them; a function of none takes unit.
        final ins = [
          ...t.positionalParameters.map(type),
          for (final n in t.namedParameters) type(n.type),
        ];
        f = '(${[if (ins.isEmpty) 'unit' else ...ins, type(t.returnType)].join(' -> ')})';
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
      if (_isCore(c, 'RegExp')) return 'regexp';
      if (_isCore(c, 'DateTime')) return 'datetime';
      // A buffer is the string it has built, read only where it is written.
      if (_isCore(c, 'StringBuffer') && specFree) return 'dstring';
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
      if (isFamily(c)) return 'dobject';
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
    const non = Nullability.nonNullable;
    return type(from.withDeclaredNullability(non)) != type(to.withDeclaredNullability(non));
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
      return upcast(expr(e), from: from, to: to);
    }
    if (specFree &&
        isObject(from) &&
        !isObject(to) &&
        to is! DynamicType &&
        to is! VoidType &&
        _heldAsObject(e)) {
      // A pattern's variable, held as an object, given where its own kind
      // is wanted: the front end has tested it is one.
      return downcast(expr(e), from: from, to: to);
    }
    if (to.nullability == Nullability.nullable &&
        from.nullability == Nullability.undetermined) {
      // A type variable is one WhyML type whatever it stands for, so `T?`
      // over a nullable `T` would hold a null that is not None.
      throw Unsupported('a type variable made nullable');
    }
    if (e is! RecordLiteral &&
        from is RecordType &&
        to is RecordType &&
        from.nullability == Nullability.nonNullable &&
        to.nullability == Nullability.nonNullable &&
        from.positional.isEmpty &&
        to.positional.isEmpty &&
        recordType(from) != recordType(to)) {
      // A record of a narrower shape where a wider one is asked for: made
      // again, field by field.
      final a = recordType(from), b = recordType(to);
      final v = 'rc_${temps++}';
      final parts = [
        for (final f in to.named)
          '${b}_${ident(f.name)} = ${_widened('$v.${a}_${ident(f.name)}', from.named.firstWhere((g) => g.name == f.name).type, f.type)}',
      ];
      return '(let $v = ${expr(e)} in { ${parts.join('; ')} })';
    }
    if (e is RecordLiteral &&
        to is RecordType &&
        to.nullability == Nullability.nonNullable &&
        to.positional.length == e.positional.length &&
        to.named.map((f) => f.name).join(',') ==
            e.recordType.named.map((f) => f.name).join(',')) {
      // A record made where a wider one is asked for is made as that one:
      // the two share a WhyML type, named by their fields.
      return recordLiteral(e, to);
    }
    if (_subclassAt(from, to)) {
      // A subclass, or a list of one, is another WhyML type.
      throw Unsupported('a value of a subtype');
    }
    final s = expr(e);
    if (to is! DynamicType &&
        to is! VoidType &&
        to.nullability == Nullability.nullable &&
        from.nullability == Nullability.nonNullable) {
      return '(Some $s)';
    }
    return s;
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

  // ---------------------------------------------------------------- exprs

  /// Where a collection operation on [receiver] writes its result back: a
  /// field of the class or a local `let ref`, else null.
  /// What [r] reads, set to [f] of its value: a place, or an element of a
  /// list or a map held in one, each index worked out once.
  String? assignTo(Expression r, String Function(String cur) f) {
    final p = place(r);
    if (p != null) return '$p <- ${f(p)}';
    if (r is InstanceInvocation &&
        r.name.text == '[]' &&
        r.arguments.positional.length == 1) {
      final owner = r.interfaceTarget.enclosingClass;
      if (owner != null && _isList(owner) && !isSet(typeOf(r.receiver))) {
        final k = 'k_${temps++}';
        final inner = assignTo(r.receiver,
            (b) => '(list_set $b $k ${f('(list_get $b $k)')})');
        return inner == null
            ? null
            : 'let $k = ${expr(r.arguments.positional.single)} in $inner';
      }
    }
    if (r is NullCheck) {
      final m = r.operand;
      if (m is InstanceInvocation &&
          m.name.text == '[]' &&
          m.arguments.positional.length == 1) {
        final owner = m.interfaceTarget.enclosingClass;
        final mt = typeOf(m.receiver);
        if (owner != null &&
            _isCore(owner, 'Map') &&
            mt is InterfaceType &&
            mt.typeArguments[1].nullability == Nullability.nonNullable) {
          final k = 'k_${temps++}';
          final inner = assignTo(m.receiver,
              (b) => '(map_set $b $k ${f('(unwrap (map_get $b $k))')})');
          return inner == null
              ? null
              : 'let $k = ${exprAs(m.arguments.positional.single, mt.typeArguments[0])} in $inner';
        }
      }
    }
    return null;
  }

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
        final c = e.constant;
        if (c is RecordConstant &&
            e.type is RecordType &&
            e.type.nullability == Nullability.nonNullable) {
          // Its fields at the type it is declared as: a null field's own
          // type is Null, which no value has.
          return recordConstant(c, e.type as RecordType);
        }
        return constant(c);
      case VariableGet():
        type(e.variable.type);
        if (_isBuffer(e.variable.type) && !bufferWritten) {
          throw Unsupported('a StringBuffer passed on');
        }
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
        final set = '${varName(e.variable)} <- ${exprAs(e.value, e.variable.type)}';
        final parent = e.parent;
        if (parent is ExpressionStatement || parent is ForStatement) return '($set)';
        // An assignment whose value is read, as the front end's pattern
        // lowering reads one: the value assigned.
        return '(begin $set; ${varName(e.variable)} end)';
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
        if (specFree &&
            t is Field &&
            (t.isConst ||
                (t.isFinal &&
                    !t.isLate &&
                    !isCollection(t.type) &&
                    t.type is InterfaceType &&
                    switch ((t.type as InterfaceType).classNode) {
                      final k => k.enclosingLibrary.importUri.isScheme('dart') ||
                          k.isEnum ||
                          isDataClass(k),
                    }))) {
          // A static that never moves: a constant of its type, its value
          // unknown.
          final name = ident(
              'sf_${t.enclosingClass?.name ?? ''}_${t.name.text}'.toLowerCase());
          foreignMethods[name] = 'val constant $name : ${type(t.type)}';
          return name;
        }
        throw Unsupported('static get ${t.name.text}');
      case EqualsCall():
        return equality(e.left, e.right);
      case InstanceGet():
        final t = e.interfaceTarget;
        final owner = t.enclosingClass;
        final rt = typeOf(e.receiver);
        if (owner != null &&
            owner.name == '_Enum' &&
            t.name.text == 'index' &&
            rt is InterfaceType &&
            rt.classNode.isEnum) {
          return '(${enumIndex(rt.classNode)} ${expr(e.receiver)})';
        }
        if (owner != null && _isCore(owner, 'StringBuffer') && specFree) {
          final b = bufferRead(e.receiver);
          return switch (t.name.text) {
            'length' => '(str_length $b)',
            'isEmpty' => '(str_is_empty $b)',
            'isNotEmpty' => '(not (str_is_empty $b))',
            final n => throw Unsupported('get of StringBuffer.$n'),
          };
        }
        if (owner != null &&
            isView(owner) &&
            (t is Field || (t is Procedure && t.isGetter))) {
          // A member inherited from a supertype is read as one of the
          // receiver's own class, whose WhyML type is another.
          final rt = typeOf(e.receiver);
          final rc = rt is InterfaceType ? rt.classNode : owner;
          if (rc != owner && !isView(rc)) throw Unsupported('an inherited member');
          return readMember(rc, t, expr(e.receiver));
        }
        final ext = extern(owner, t.name.text);
        if (ext != null) return '($ext ${expr(e.receiver)})';
        if (t.name.text == 'length' && isSet(typeOf(e.receiver))) {
          if (term) throw Unsupported('set length in a closure');
          return '(set_length ${collection(e.receiver)})';
        }
        if ((t.name.text == 'isEmpty' || t.name.text == 'isNotEmpty') &&
            isSet(typeOf(e.receiver))) {
          final self = collection(e.receiver);
          // In a term, the formula set_is_empty states.
          final empty = term
              ? '(forall x_. not $self[x_])'
              : '(set_is_empty $self)';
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
            // In a term, the formula the is_empty functions state.
            final empty = term
                ? (kind == 'map'
                    ? '(forall k_. $self[k_] = None)'
                    : '(forall x_. not $self[x_])')
                : '(${kind}_is_empty $self)';
            switch (t.name.text) {
              case 'isEmpty':
                return empty;
              case 'isNotEmpty':
                return '(not $empty)';
              case 'length' when kind == 'map':
                if (term) throw Unsupported('map length in a closure');
                return '(map_length $self)';
              case 'entries' when kind == 'map':
                if (term) throw Unsupported('map entries in a closure');
                return '(map_entries $self)';
              case 'keys' when kind == 'map':
                if (term) throw Unsupported('map keys in a closure');
                return '(map_keys $self)';
              case 'values' when kind == 'map':
                if (term) throw Unsupported('map values in a closure');
                return '(map_values $self)';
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
              case 'reversed' when specFree && !term:
                final n = temps++;
                return '(let ls_$n = $self in let ref lr_$n = S.empty in '
                    'for li_$n = 0 to S.length ls_$n - 1 do '
                    'lr_$n <- S.cons (S.get ls_$n li_$n) lr_$n done; lr_$n)';
            }
          }
          if (owner == target && e.receiver is ThisExpression) {
            usedProcs.add(t);
            return '(get_${ident(t.name.text)} self)';
          }
        }
        if (specFree && owner != null && t is Procedure && t.isGetter &&
            readOnly(owner, t)) {
          if (term) throw Unsupported('get in a closure');
          return foreignGet(owner, t, e.receiver);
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
        if (owner != null && _isCore(owner, 'StringBuffer') && specFree) {
          return bufferCall(e);
        }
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
          // A String method given a RegExp where a String may stand.
          final pattern = e.arguments.positional.any((a) {
            final at = typeOf(a);
            return at is InterfaceType &&
                (_isCore(at.classNode, 'RegExp') || _isCore(at.classNode, 'Pattern'));
          });
          if (pattern) {
            final pos = e.arguments.positional;
            final first = typeOf(pos.first);
            if (first is! InterfaceType || !_isCore(first.classNode, 'RegExp')) {
              throw Unsupported('a String method given a pattern');
            }
            if (ext == 'str_contains') {
              return '(regexp_has_match ${expr(pos.single)} ${expr(e.receiver)})';
            }
            // A RegExp that throws is made where it is built, not here.
            const re = {'str_split', 'str_replace_all', 'str_replace_first', 'str_starts_with'};
            final t = e.interfaceTarget;
            if (!re.contains(ext) ||
                (t is Procedure && pos.length > t.function.requiredParameterCount)) {
              throw Unsupported('a String method given a pattern');
            }
            return '(${ext}_re ${expr(e.receiver)} ${pos.map(expr).join(' ')})';
          }
          final given = e.arguments.positional.length;
          if (ext == 'str_index_of' && given == 2) {
            return '(str_index_of_from ${expr(e.receiver)} '
                '${e.arguments.positional.map(expr).join(' ')})';
          }
          // These take an optional start the extern does not.
          const fromStart = {'str_last_index_of', 'str_starts_with', 'str_replace_first'};
          final t = e.interfaceTarget;
          if (fromStart.contains(ext) &&
              t is Procedure &&
              given > t.function.requiredParameterCount) {
            throw Unsupported('an optional argument of ${e.name.text} passed');
          }
          final self = expr(e.receiver);
          final args = [
            self,
            for (final a in e.arguments.positional) expr(a),
            // substring(start) and sublist(start) run to the end.
            if (ext == 'str_substring' && e.arguments.positional.length == 1)
              '(str_length $self)',
            if (ext == 'list_sublist' && e.arguments.positional.length == 1)
              '(list_length $self)',
            if (ext == 'list_join' && e.arguments.positional.isEmpty)
              stringLit(''),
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
          final more = e.arguments.positional.single;
          if (_subclassAt(typeOf(more), typeOf(e.receiver))) {
            throw Unsupported('a value of a subtype');
          }
          return '($p <- S.(++) $p ${expr(more)})';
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
            (e.name.text == 'indexWhere' || e.name.text == 'map' ||
                e.name.text == 'every' || e.name.text == 'where') && !term) {
          return listClosureCall(e.name.text, e.receiver,
              e.arguments.positional.first);
        }
        if (owner != null &&
            _isList(owner) &&
            const {'insert', 'removeLast', '[]=', 'clear'}.contains(e.name.text)) {
          final p = place(e.receiver);
          if (p == null || term) {
            throw Unsupported('change to a collection not owned');
          }
          final args = e.arguments.positional;
          return switch (e.name.text) {
            'insert' => '($p <- list_insert $p ${expr(args[0])} ${expr(args[1])})',
            'clear' => '($p <- S.empty)',
            '[]=' => '($p <- list_set $p ${expr(args[0])} '
                '${exprAs(args[1], (typeOf(e.receiver) as InterfaceType).typeArguments.single)})',
            _ => '(let (r_, s_) = list_remove_last $p in begin $p <- s_; r_ end)',
          };
        }
        if (specFree &&
            owner != null &&
            _isList(owner) &&
            !isSet(typeOf(e.receiver)) &&
            (e.name.text == 'removeWhere' || e.name.text == 'retainWhere') &&
            e.arguments.positional.single is FunctionExpression) {
          final p = place(e.receiver);
          if (p == null || term) {
            throw Unsupported('change to a collection not owned');
          }
          final keep = e.name.text == 'retainWhere' ? 'where' : 'where_not';
          return '($p <- ${loopCall(keep, e.receiver, e.arguments.positional.single as FunctionExpression)})';
        }
        if (specFree &&
            owner != null &&
            _isList(owner) &&
            e.name.text == 'whereType') {
          if (term) throw Unsupported('whereType in a closure');
          return whereType(e.receiver, e.arguments.types.single);
        }
        if (specFree &&
            owner != null &&
            _isList(owner) &&
            e.name.text == 'fold' &&
            e.arguments.positional[1] is FunctionExpression) {
          if (term) throw Unsupported('fold in a closure');
          return foldLoop(e.receiver, e.arguments.positional[0],
              e.arguments.positional[1] as FunctionExpression, e.arguments.types.single);
        }
        if (owner != null && _isList(owner) && e.name.text == 'add') {
          if (term) throw Unsupported('change to a collection in a closure');
          final x = e.arguments.positional.single;
          final rt = typeOf(e.receiver);
          if (rt is InterfaceType &&
              rt.typeArguments.length == 1 &&
              _subclassAt(typeOf(x), rt.typeArguments.single)) {
            throw Unsupported('a value of a subtype');
          }
          final p = place(e.receiver);
          if (p != null) return '($p <- S.snoc $p ${expr(x)})';
          final v = expr(x);
          final set = specFree
              ? assignTo(e.receiver, (cur) => '(S.snoc $cur $v)')
              : null;
          if (set == null) throw Unsupported('change to a collection not owned');
          return '($set)';
        }
        if (owner != null && _isList(owner) && e.name.text == 'every' && term) {
          final (x, p) = predicate(e.arguments.positional.single, 'every');
          final q = 'q_${temps++}';
          final l = expr(e.receiver);
          return '(forall $q. 0 <= $q < S.length $l -> '
              '(let $x = S.get $l $q in $p))';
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
          } else if (!isSet(typeOf(r)) && !toSet) {
            // A list is a value here, so its copy is itself.
            return expr(r);
          }
          throw Unsupported('${e.name.text} of ${r.runtimeType}');
        }
        if (owner == target && e.receiver is ThisExpression) {
          if (term) throw Unsupported('method call in a closure');
          usedProcs.add(t);
          return call(t, e.arguments, self: true);
        }
        if (owner != null &&
            _isCore(owner, 'Uri') &&
            e.name.text == 'replace' &&
            t is Procedure) {
          if (term) throw Unsupported('method call in a closure');
          return uriReplace(t, e);
        }
        if (specFree && owner != null && t is Procedure && readOnly(owner, t)) {
          if (term) throw Unsupported('method call in a closure');
          return foreignCall(owner, t, e);
        }
        throw Unsupported('call ${owner?.name}.${e.name.text}');
      case StaticInvocation():
        final t = e.target;
        if (term) {
          // In a closure's term only a dart.mlw function of its arguments.
          final sext = extern(t.enclosingClass, t.name.text);
          if (sext == null ||
              !_logicExterns.contains(sext) ||
              _throwingExterns.contains(sext) ||
              e.arguments.named.isNotEmpty) {
            throw Unsupported('call in a closure');
          }
          return '($sext ${e.arguments.positional.map(expr).join(' ')})';
        }
        final w = e.arguments.positional.firstOrNull;
        if (t.name.text.endsWith('|get#firstOrNull') &&
            w is InstanceInvocation &&
            w.name.text == 'where' &&
            _isList(w.interfaceTarget.enclosingClass!)) {
          return listClosureCall(
              'first_where', w.receiver, w.arguments.positional.single);
        }
        final wt = w == null ? null : typeOf(w);
        if (wt is InterfaceType && _isList(wt.classNode) && !isSet(wt)) {
          switch (t.name.text) {
            case 'IterableExtensions|get#firstOrNull':
              return '(let l_ = ${expr(w!)} in if S.length l_ = 0 then None '
                  'else Some (S.get l_ 0))';
            case 'IterableExtensions|get#lastOrNull':
              return '(let l_ = ${expr(w!)} in if S.length l_ = 0 then None '
                  'else Some (S.get l_ (S.length l_ - 1)))';
            case 'NullableIterableExtensions|get#nonNulls':
              return '(list_non_nulls ${expr(w!)})';
          }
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
          if (e.arguments.named.isNotEmpty) throw Unsupported('static call ${t.name.text} with named arguments');
          if (sext == 'uri_https' && e.arguments.positional.length != 2) {
            throw Unsupported('Uri.https with a query');
          }
          final call = '($sext ${e.arguments.positional.map(expr).join(' ')})';
          return _throwingExterns.contains(sext)
              ? '(if any bool then raise DartThrow else $call)'
              : call;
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
        final copied = t.enclosingClass;
        if (copied != null &&
            const {'List', 'Map', 'LinkedHashMap', 'Set', 'LinkedHashSet'}
                .contains(copied.name) &&
            {'dart:core', 'dart:collection'}
                .contains(copied.enclosingLibrary.importUri.toString()) &&
            const {'of', 'from', 'unmodifiable'}.contains(t.name.text) &&
            e.arguments.named.isEmpty) {
          // A copy of a value is itself; a set's elements in some order, a
          // list's as a set.
          final x = e.arguments.positional.single;
          final toSet = copied.name.endsWith('Set');
          final fromSet = isSet(typeOf(x));
          if (toSet && !fromSet) return '(set_add_seq (set_empty ()) ${expr(x)})';
          if (!toSet && fromSet && _isList(copied)) return '(set_to_list ${expr(x)})';
          return expr(x);
        }
        return coreStatic(e, t);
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
        final made = coreNew(e, cls);
        if (made != null) return made;
        if (!isDataClass(cls) &&
            !(cls == target && cls.typeParameters.isEmpty && _dataShaped(cls))) {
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
        return recordLiteral(e, e.recordType);
      case RecordIndexGet():
        final n = e.receiverType.positional.length;
        final names = [for (var i = 0; i < n; i++) i == e.index ? 'x_at' : '_'];
        return '(match ${expr(e.receiver)} with (${names.join(', ')}) -> x_at end)';
      case RecordNameGet():
        final r = recordType(e.receiverType);
        return '(${expr(e.receiver)}).${r}_${ident(e.name)}';
      case IsExpression():
        return isTest(e);
      case AsExpression():
        return cast(e);
      case FunctionInvocation():
        if (e.functionType?.returnType is VoidType) {
          // A callback's effects reach state the method cannot see.
          throw Unsupported('a call of a callback');
        }
        final named = [...e.arguments.named]..sort((a, b) => a.name.compareTo(b.name));
        final args = [
          ...e.arguments.positional.map(expr),
          for (final n in named) expr(n.value),
        ];
        return '(${expr(e.receiver)} ${args.isEmpty ? '()' : args.join(' ')})';
      case LocalFunctionInvocation():
        if (recursive.contains(e.variable)) {
          if (term) throw Unsupported('local function in a closure');
          final f = localFunctions[e.variable]!;
          final args = arguments(f, e.arguments);
          return '(${varName(e.variable)} ${args.isEmpty ? '()' : args.join(' ')})';
        }
        return inline(e.variable, e.arguments);
      case FunctionExpression():
        return closureType == null ? lambda(e) : closureValue(e);
      case MapLiteral():
        if (e.entries.isNotEmpty && term) throw Unsupported('map literal in a closure');
        return e.entries.fold('(map_empty ())', (m, x) =>
            '(map_set $m ${exprAs(x.key, e.keyType)} ${exprAs(x.value, e.valueType)})');
      case SetLiteral():
        if (e.expressions.isNotEmpty) throw Unsupported('non-empty set literal');
        return '(set_empty ())';
      default:
        throw Unsupported('expression ${e.runtimeType}');
    }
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
        if (on is InterfaceType && _isCore(on.classNode, 'String')) {
          return stringSwitch(s, on, rest, end);
        }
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
        final n = labels[s] = labelsMade++;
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
      case TryCatch():
        // A throw the body makes is taken by a clause; which one is not
        // known, nor whether the clause's type matches, so the model may
        // also let it go on. A clause that reads what was thrown is not
        // taken.
        final handlers = <String>[];
        var catchesAll = false;
        // Not last in its block, a return within it leaves the method.
        if (rest.isNotEmpty) loopDepth++;
        for (final c in s.catches) {
          final reads = _Captures()..declared.addAll([]);
          c.body.accept(reads);
          if ((c.exception != null && reads.captured.contains(c.exception)) ||
              (c.stackTrace != null && reads.captured.contains(c.stackTrace))) {
            throw Unsupported('a catch that reads what was thrown');
          }
          if (c.guard is DynamicType || isTop(c.guard)) catchesAll = true;
          handlers.add(rest.isEmpty ? seq([c.body], end: end) : seq([c.body], end: () => '()'));
        }
        if (!catchesAll) handlers.add('(raise DartThrow)');
        final chosen = handlers.reversed.reduce((a, h) => '(if any bool then $h else $a)');
        // Last in its block, the try's arms end the block themselves.
        if (rest.isEmpty) {
          return '(try ${seq([s.body], end: end)} with DartThrow -> $chosen end)';
        }
        final body = seq([s.body], end: () => '()');
        loopDepth--;
        return '(let _ = try $body with DartThrow -> $chosen end in ${seq(rest, end: end)})';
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
        final kept = loopFacts(n, specFree ? lengthsKept(s, n) : '');
        final invariant = (spec['loop $method $n'] ?? '') + kept;
        loopDepth++;
        final c = expr(s.condition);
        final body = stepped(n, seq([s.body], end: () => '()'));
        loopDepth--;
        return '(${kept.isEmpty && !specFree ? '' : 'label Loop$n in '}'
            'while $c do\n$invariant    $body\n  done;\n'
            '  ${seq(rest, end: end)})';
      case ForStatement():
        // `for (init; c; update) body`, the iterator form a for-in lowers
        // to taken above where its declaration is seen.
        final n = ++loops;
        final kept = loopFacts(n, specFree ? lengthsKept(s, n) : '');
        final invariant = (spec['loop $method $n'] ?? '') +
            (specFree ? counterInvariant(s) + kept : '');
        final c = s.condition;
        loopDepth++;
        final cond = c == null ? 'true' : expr(c);
        final body = stepped(n, seq([s.body], end: () => '()'));
        final updates = [for (final u in s.updates) 'let _ = ${expr(u)} in'];
        loopDepth--;
        final loop = '(${kept.isEmpty && !specFree ? '' : 'label Loop$n in '}'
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
  /// A switch over a String: its cases tested in order, each by equality
  /// with its constants, the default (or what follows the switch) last.
  String stringSwitch(SwitchStatement s, InterfaceType on,
      List<Statement> rest, String Function() end) {
    final v = 'sw_${temps++}';
    final nullable = on.nullability == Nullability.nullable;
    String test(Expression x) {
      if (x is! ConstantExpression) throw Unsupported('case ${x.runtimeType}');
      final c = x.constant;
      if (c is NullConstant) return '(is_none $v)';
      if (c is! StringConstant) throw Unsupported('case ${c.runtimeType}');
      return nullable
          ? '(match $v with None -> false | Some s_ -> eq_str s_ ${constant(c)} end)'
          : '(eq_str $v ${constant(c)})';
    }
    final defaults = s.cases.where((c) => c.isDefault).toList();
    var out = defaults.isEmpty
        ? seq(rest, end: end)
        : seq([defaults.single.body, ...rest], end: end);
    for (final c in s.cases.reversed.where((c) => !c.isDefault)) {
      out = '(if ${c.expressions.map(test).join(' || ')} '
          'then ${seq([c.body, ...rest], end: end)} else $out)';
    }
    return '(let $v = ${expr(s.expression)} in $out)';
  }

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
    final kept = loopFacts(n, specFree ? lengthsKept(loop, n) : '');
    final invariant = (spec['loop $method $n'] ?? '') + kept;
    final x = varName(first);
    final lt = typeOf(list);
    final s = isSet(lt)
        ? '(set_to_list ${collection(list)})'
        : expr(list);
    // An element of a list of values, its variable held as an object.
    final elem = lt is InterfaceType && lt.typeArguments.length == 1
        ? lt.typeArguments.single
        : null;
    String at(String v) => elem != null &&
            isObject(first.type) &&
            !isObject(elem) &&
            elem is! NeverType &&
            elem is! NullType
        ? upcast('($v)', from: elem, to: first.type)
        : v;
    loopDepth++;
    final code = stepped(n, seq(ss.sublist(1), end: () => '()'));
    loopDepth--;
    return '(let s_$n = $s in\n'
        '  (${kept.isEmpty && !specFree ? '' : 'label Loop$n in '}'
        'for i_$n = 0 to S.length s_$n - 1 do\n'
        '$invariant'
        '    let $x = ${at('S.get s_$n i_$n')} in $code\n'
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
    final returned = fn.returnType;
    if (returned is FunctionType && returned.returnType is VoidType) {
      final closures = _Closures();
      body.accept(closures);
      if (closures.found.length != 1) {
        throw Unsupported('a function returned that is not one literal');
      }
      closureType = 'clo_$method';
    }
    // A parameter assigned is a local copy; one changed in place would be
    // the caller's too, which a value cannot show.
    final inPlace = _Mutated(inPlaceOnly: true);
    body.accept(inPlace);
    final rebound = <VariableDeclaration>[];
    for (final v in [...fn.positionalParameters, ...fn.namedParameters]) {
      if (!mutable.contains(v)) continue;
      if (!specFree || inPlace.vars.contains(v)) {
        throw Unsupported('a parameter changed');
      }
      rebound.add(v);
    }
    final ret = type(fn.returnType);
    final params = [
      if (!p.isStatic) '(self: ${recordName(target!)})',
      for (final v in [...fn.positionalParameters, ...fn.namedParameters])
        '(${varName(v)}: ${type(v.type)})',
    ];
    final name = procName(p);
    final body0 = seq([body], end: () {
      if (ret == 'unit') return '()';
      throw Unsupported('falls off the end of a non-void method');
    });
    final code = rebound.isEmpty
        ? body0
        : '(${rebound.map((v) => 'let ref ${varName(v)} = ${varName(v)} in').join(' ')} $body0)';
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

  /// [c]'s record; with [mutable] null, a field is mutable where the code
  /// may change it (not final, late, or a collection changed in place).
  String recordDecl(Class c, {required bool? mutable}) {
    final fields = c.fields.where((f) => !f.isStatic).map((f) =>
        '${mutable ?? (!f.isFinal || f.isLate || isCollection(f.type)) ? 'mutable ' : ''}'
        '${fieldName(f)} : ${type(f.type)};');
    return 'type ${recordName(c)} = {\n  ${fields.join('\n  ')}\n}\n';
  }
}

/// The procedures a member calls.
class _Calls extends RecursiveVisitor {
  final procedures = <Procedure>{};

  @override
  void visitStaticInvocation(StaticInvocation node) {
    procedures.add(node.target);
    super.visitStaticInvocation(node);
  }

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    final t = node.interfaceTarget;
    if (t is Procedure) procedures.add(t);
    super.visitInstanceInvocation(node);
  }
}
