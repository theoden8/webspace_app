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
import 'package:kernel/type_algebra.dart';
import 'package:kernel/type_environment.dart';
import 'package:kernel/visitor.dart';

part 'kernel_queries.dart';
part 'kernel_alias.dart';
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
  /// The constant strings a RegExp is made of with no flags.
  final Set<String> patterns = {};
  final List<String> closureVals = [];

  /// An app class the translated code reads and does not translate: an
  /// abstract type of objects, each member read a function of the object
  /// (name to type), and each field the library assigns a map from object
  /// to value, the heap ([heap], name to type).
  final Map<Class, Map<String, String>> views = {};

  /// The view types a constant of a class with no fields was named at.
  final Set<String> fieldless = {};

  /// The SDK's types a value is only held as, never looked into.
  final Set<String> opaques = {};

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

  /// The closures passed to a local function inlined where it is called,
  /// each by the parameter that names it there.
  final Map<VariableDeclaration, FunctionExpression> passedClosures = {};

  /// Local functions that call themselves: a `let rec` each, contracted by
  /// the spec's `(*@ local <method> <name> *)`.
  final Set<VariableDeclaration> recursive = {};
  final Set<VariableDeclaration> inlining = {};

  /// A function literal the method returns: its captured variables and the
  /// apply function the spec's `(*@ closure m *)` contracts.
  final List<String> closureTypes = [];
  final List<String> applies = [];

  /// The `vacuity_` check [procedure] last wrote after its function.
  String lastVacuity = '';

  /// The write of a map's value back at its key ([bucketOf]), at the mark
  /// after each statement that names it.
  final Map<EmptyStatement, String> writeBacks = {};

  /// The name the next `putIfAbsent` binds its key to, where a bucket's
  /// value is first named, so its write-back reads the same key.
  String? bucketKey;

  /// The bodies of closures a constructor keeps, each proved apart, and
  /// what each calls.
  final List<String> lifted = [];
  final List<Set<Procedure>> liftedCalls = [];
  final Set<Procedure> closureCalls = {};

  /// Whether a closure's body is being translated.
  bool inClosure = false;
  String? closureType;
  final Map<LabeledStatement, int> labels = {};

  /// How many break labels the translation has numbered, a statement
  /// translated twice taking a second.
  int labelsMade = 0;
  final Map<String, String> spec;
  static TypeEnvironment? _env;
  StaticTypeContext? ctx;

  /// What `this` names where another member's code is read at a call.
  String? thisName;
  DartType? returnType;
  String method = '';
  int loops = 0;
  int asserts = 0;
  int temps = 0;

  /// Whether a StringBuffer read now is the receiver of its own member.
  bool bufferWritten = false;
  int loopDepth = 0;

  /// The label a void return breaks to inside a forEach body, which ends
  /// that element's turn.
  int? returnBreaks;

  /// The exception a return raises inside an inlined local function that
  /// returns from a loop, and the declarations of each made.
  String? returnRaise;
  final List<String> returnExceptions = [];

  /// A sync* body's list of what it has yielded so far.
  String? yielded;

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
      } on Unsupported {
        // One the logic cannot state: the body's own check of it, from
        // there on, is all that holds it.
        if (!specFree) rethrow;
        break;
      } finally {
        term = wasTerm;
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

  /// What a proposal says [p] returns (`proposed ensures <stem> <name>`):
  /// its own file proves it from its body, and every caller takes it.
  String proposedEnsures(Procedure p) {
    final key = 'proposed ensures ${stemOf(p)} ${specKey(p).split(' ').last}';
    final proposed = spec[key];
    if (proposed == null) return '';
    usedProposals.add(key);
    return proposed;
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

  void enter(Member m) {
    ctx = StaticTypeContext(m, env);
    _member = m;
  }

  Member? _member;

  String recordName(Class c) => _preludeTypes.contains(ident(c.name)) ? '${ident(c.name)}_' : ident(c.name);

  String initials(Class c) => _capitals(c);

  String _capitals(Class c) => c.name.replaceAll(RegExp(r'[^A-Z]'), '').toLowerCase();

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
  bool _dataShaped(Class c, {bool own = false}) {
    // Its record holds its own fields, so none may come from a superclass.
    for (var s = c.superclass; s != null; s = s.superclass) {
      if (s.fields.any((f) => !f.isStatic)) return false;
    }
    final fields = c.fields.where((f) => !f.isStatic).toList();
    // The translated class's own record may hold a field it sets again.
    if (fields.isEmpty || fields.any((f) => f.isLate || (!f.isFinal && !(own && specFree)))) {
      return false;
    }
    final ctors = c.constructors.toList();
    if (ctors.length != 1) return false;
    final inits = ctors.single.initializers.whereType<FieldInitializer>();
    if (inits.length != fields.length) return false;
    return (own && specFree) || inits.every((i) => i.value is VariableGet);
  }

  String fieldName(Field f) => fieldNames.putIfAbsent(f, () {
        final cls = f.enclosingClass!, n = ident(f.name.text);
        if (cls != target) return memberName(cls, f.name.text);
        // A private field named as a method of its class is told apart.
        return cls.procedures.any((o) => o.kind == ProcedureKind.Method && !o.name.isPrivate && ident(o.name.text) == n) ? '${n}_p' : n;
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
  bool isObject(DartType t) => t is DynamicType ||
      (t is InterfaceType && (_isCore(t.classNode, 'Object') || isFamily(t.classNode)));

  /// An abstract class of the app's (not the translated one) that another
  /// class of the app's extends or implements: its values are `dobject`s,
  /// each of the class it was made as, which `is_fam_<name>` holds of.
  bool isFamily(Class c) =>
      (c != target || (specFree && !c.fields.any((f) => !f.isStatic))) &&
      c.isAbstract &&
      !c.isEnum &&
      !c.enclosingLibrary.importUri.isScheme('dart') &&
      !(specFree && _opaque(c)) &&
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
            !strings.values.contains('str_$spelled') &&
            !_preludeNames.contains('str_$spelled');
        return named ? 'str_$spelled' : Iterable.generate(1 << 20, (k) => 'str_${strings.length + k}').firstWhere((n) => !strings.values.contains(n));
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
      !c.enclosingLibrary.importUri.isScheme('dart') &&
      !(specFree && _opaque(c));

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
    final onHeap = written.contains(m) || movesUnseen(c, m);
    if (written.contains(m) && isFamily(c)) throw Unsupported('a family member on the heap');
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

  String type(DartType t) {
    // What never answers: a call of it throws, so no value is read.
    if (t is VoidType || (specFree && t is NeverType && t.nullability == Nullability.nonNullable)) return 'unit';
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
        n = specFree ? 'dobject' : typeParams.putIfAbsent(t.parameter, () => 'tparam');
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
    if (t is FutureOrType && specFree) {
      // A value or a future of it, which only an await reads: as a future.
      final future = library.enclosingComponent!.libraries
          .firstWhere((l) => l.importUri.toString() == 'dart:async')
          .classes
          .firstWhere((c) => c.name == 'Future');
      return type(InterfaceType(future, t.declaredNullability, [t.typeArgument]));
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
        // Named parameters follow the positional ones in name order, as Kernel sorts them; a function of none takes unit.
        heldInFunction(t);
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
      if (_isCore(c, 'double') || _isCore(c, 'num')) return 'ddouble';
      if (_isCore(c, 'bool')) return 'bool';
      if (_isCore(c, 'String')) return 'dstring';
      if (_isCore(c, 'Uri')) return 'uri';
      if (_isCore(c, 'RegExp')) return 'regexp';
      if (_isCore(c, 'Match') || _isCore(c, 'RegExpMatch')) return 'rmatch';
      if (_isCore(c, 'Runes')) return '(S.seq B.t)';
      if (_isCore(c, 'DateTime')) return 'datetime';
      // A buffer is the string it has built, read only where it is written.
      if (_isCore(c, 'StringBuffer') && specFree) return 'dstring';
      if (_isCore(c, 'Duration')) return 'B.t';
      if (_isList(c) || const ['Map', 'Set', 'MapEntry'].any((n) => _isCore(c, n))) heldIn(t.typeArguments);
      if (_isCore(c, 'Map')) {
        return '(map ${type(t.typeArguments[0])} '
            '(option ${type(t.typeArguments[1])}))';
      }
      if (_isCore(c, 'Set')) return '(map ${type(t.typeArguments[0])} bool)';
      if (_isCore(c, 'MapEntry')) {
        return '(${type(t.typeArguments[0])}, ${type(t.typeArguments[1])})';
      }
      if (_isBytes(c) || _isByteBuffer(c)) return '(S.seq B.t)';
      if (_isHmac(c)) return 'hmac';
      if (_isList(c)) return '(S.seq ${type(t.typeArguments[0])})';
      if (c.isEnum) return enums[c] = ident(c.name);
      if (specFree && _opaque(c)) return opaqueType(c);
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

  /// [e] where a value of type [to] is expected: a non-null value in a
  /// nullable place is `Some`.
  String exprAs(Expression e, DartType to) {
    if (e is NullLiteral) return to is VoidType ? '()' : 'None';
    final from = typeOf(e);
    if (specFree && !term && from is NeverType && to is! NeverType && to is! VoidType) {
      return '(let _ = ${expr(e)} in any ${type(to)})';
    }
    if (specFree && !term && to is FutureOrType && type(from) != type(to)) {
      // A value where a future of it may stand: some value of the union,
      // which an await reads as any value anyway.
      return '(let _ = ${expr(e)} in any ${type(to)})';
    }
    // A handle where another kind of handle is asked for: some handle,
    // of which every read answers any value too.
    if ((specFree && !term ? handleAsList(e, from, to) : null) case final s?) return s;
    if (specFree && !term && (_handleBelow(from, to) || _handleBelow(to, from) || _asHandle(from, to))) {
      return '(let _ = ${expr(e)} in any ${type(to)})';
    }
    if (from is FunctionType &&
        to is FunctionType &&
        type(from.withDeclaredNullability(Nullability.nonNullable)) !=
            type(to.withDeclaredNullability(Nullability.nonNullable))) {
      return functionAs(e, from: from, to: to);
    }
    if (to is TypeParameterType &&
        to.parameter.declaration is Class &&
        type(from) != type(to)) {
      return heldForParameter(e, from: from, to: to);
    }
    if (to is InterfaceType &&
        _isList(to.classNode) &&
        !_isBytes(to.classNode) &&
        isSet(from) &&
        (from.nullability == Nullability.nonNullable || to.nullability == Nullability.nullable) && (!specFree || listOfPoly(from, to) == null)) {
      // A set where an iterable is asked for: its elements in some order.
      if (from.nullability == Nullability.nonNullable) return to.nullability == Nullability.nullable ? '(Some (set_to_list ${expr(e)}))' : '(set_to_list ${expr(e)})';
      return '(match ${expr(e)} with None -> None | Some s_ -> Some (set_to_list s_) end)';
    }
    if ((_isInt(from) || _numIsInt(e)) && to is InterfaceType && _isCore(to.classNode, 'num')) {
      return to.nullability == Nullability.nullable ? '(Some (dbl_of_int ${expr(e)}))' : '(dbl_of_int ${expr(e)})';
    }
    if (isObject(to) && !isObject(from) && from is! NeverType && from is! NullType) {
      return upcast(expr(e), from: from, to: to);
    }
    if (isObject(to) && isObject(from) && nullableAt(to) && !nullableAt(from)) {
      return '(Some ${expr(e)})';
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
        from.nullability == Nullability.undetermined &&
        !_neverNull(from)) {
      // A type variable is one WhyML type whatever it stands for, so `T?`
      // over a nullable `T` would hold a null that is not None.
      throw Unsupported('a type variable made nullable');
    }
    if (someRecord(e, from: from, to: to) case final r?) return r;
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
      if (to case InterfaceType(classNode: final c, typeArguments: [final elem]) when _isList(c)) return listAs(e, elem);
      if ((specFree && !term ? asFixedBase(e, to) : null) case final s?) return s;
      throw Unsupported('a value of a subtype');
    }
    if ((specFree ? listOfPoly(from, to) : null) case final elem?) return polyListAs(e, elem);
    final s = expr(e);
    if (to is! DynamicType &&
        to is! VoidType &&
        to.nullability == Nullability.nullable &&
        (from.nullability == Nullability.nonNullable || _neverNull(from))) {
      return '(Some $s)';
    }
    return s;
  }

  // ---------------------------------------------------------------- exprs

  String expr(Expression e) {
    switch (e) {
      case NullLiteral():
        return 'None';
      case ThisExpression():
        return thisName ?? 'self';
      case AwaitExpression(:final operand) when specFree:
        return awaited(e, operand);
      case IntLiteral():
        return bv(e.value);
      case DoubleLiteral():
        return '(dbl_lit ${stringLit(e.value.toString())})';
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
        return typedConstant(c, e.type);
      case VariableGet():
        if (passedClosures.containsKey(e.variable)) throw Unsupported('a passed closure passed on');
        type(e.variable.type);
        if (_isBuffer(e.variable.type) && !bufferWritten) {
          throw Unsupported('a StringBuffer passed on');
        }
        final local = e.variable.parent is FunctionDeclaration && !recursive.contains(e.variable);
        if (local && specFree && !term) return localAsValue(e);
        if (!names.containsKey(e.variable) && ((e.variable.name?.startsWith('#') ?? true) || local)) {
          // A front end's copy of a variable, or a local function read as a value.
          throw Unsupported('a variable read outside its binding');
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
        if (promoted != null && specFree && _handleBelow(e.variable.type, promoted)) {
          // A handle known to be of a kind of its own: another handle, of
          // which every read answers any value too.
          if (term) throw Unsupported('a handle promoted in a closure');
          return 'any ${type(promoted)}';
        }
        if (promoted != null &&
            e.variable.type.nullability == Nullability.nullable &&
            (promoted.nullability == Nullability.nonNullable || _neverNull(promoted))) {
          return '(unwrap $n)';
        }
        return n;
      case VariableSet():
        if (term) throw Unsupported('assignment in a closure');
        if (e.parent is! ExpressionStatement && e.parent is! ForStatement) return setRead(e);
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
        return nullableAt(typeOf(e.operand)) ? '(unwrap ${expr(e.operand)})' : expr(e.operand);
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
            return sortedCopy(exprAs(init, v.type), v.type, st.expression as InstanceInvocation);
          }
        }
        final reads = _Reads(v);
        e.body.accept(reads);
        if (!reads.found) return '(let _ = ${expr(init)} in ${expr(e.body)})';
        type(v.type);
        if (sameAs(v) != null) return expr(e.body);
        final ref = mutable.contains(v) ? 'ref ' : '';
        return '(let $ref${varName(v)} = ${exprAs(init, v.type)} in ${expr(e.body)})';
      case BlockExpression():
        if (term) throw Unsupported('block in a closure');
        return seq(e.body.statements, end: () => expr(e.value));
      case Throw() || Rethrow():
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
                ((t.isFinal || neverSet(t)) &&
                    !t.isLate &&
                    !isCollection(t.type) &&
                    t.type is InterfaceType &&
                    switch ((t.type as InterfaceType).classNode) {
                      final k => k.enclosingLibrary.importUri.isScheme('dart') ||
                          k.isEnum || isDataClass(k) || isView(k),
                    }))) {
          // A static that never moves: a constant of its type, its value
          // unknown.
          final name = ident(
              'sf_${t.enclosingClass?.name ?? ''}_${t.name.text}'.toLowerCase());
          foreignMethods[name] = 'val constant $name : ${type(t.type)}${specFree ? regexpFieldFacts(t, name) : ''}';
          return firstRead(t, name);
        }
        if (specFree &&
            t is Field &&
            t.isFinal &&
            !t.isLate &&
            isCollection(t.type) &&
            onlyRead(t)) {
          final name = ident(
              'sf_${t.enclosingClass?.name ?? ''}_${t.name.text}'.toLowerCase());
          foreignMethods[name] = 'val constant $name : ${type(t.type)}';
          return firstRead(t, name);
        }
        if (specFree && t is Procedure && t.isGetter) return staticGetter(t);
        if (!term) {
          if (staticCell(t) case final cell?) return cell;
        }
        if (globalValue(t) case final g?) return g;
        return staticElse(t);
      case EqualsCall():
        return equality(e.left, e.right);
      case InstanceGet():
        final t = e.interfaceTarget;
        final owner = handleOwner(e.receiver, t) ?? t.enclosingClass;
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
          if (rc != owner && !isView(rc)) {
            if (!specFree || rc != target || !isFamily(owner) || (t is Field && !t.isFinal)) {
              throw Unsupported('an inherited member');
            }
            // This object's final member, declared by the family it is one
            // of: read of it held as one.
            return readMember(owner, t, upcast(expr(e.receiver),
                from: rt, to: InterfaceType(owner, Nullability.nonNullable)));
          }
          final read = readMember(rc, t, expr(e.receiver));
          if ((rc.typeParameters.isNotEmpty || owner.typeParameters.isNotEmpty) && type(t.getterType) != type(typeOf(e))) {
            return readAsArgument(t.getterType, at: typeOf(e), read: read);
          }
          return read;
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
        if (owner != null &&
            (_isCore(owner, 'int') || _isCore(owner, 'num')) &&
            _isInt(typeOf(e.receiver))) {
          final got = intGet(t.name.text, expr(e.receiver));
          if (got != null) return got;
        }
        if (owner != null && isDouble(typeOf(e.receiver))) {
          if (doubleGet(t.name.text, expr(e.receiver)) case final d?) return d;
        }
        if (owner != null && _isByteBuffer(owner) && t.name.text == 'bytes') return expr(e.receiver);
        if (owner != null && _isCore(owner, 'Duration')) {
          final unit = _durationUnits[t.name.text];
          final r = expr(e.receiver);
          if (unit == 1) return r;
          if (unit != null) return '(B.sdiv $r ${bv(unit)})';
          if (t.name.text == 'isNegative') return term ? '(B.slt $r B.zeros)' : '(int_lt $r B.zeros)';
          throw Unsupported('get of Duration.${t.name.text}');
        }
        if (t is Field && owner != null && owner.isEnum && !t.isStatic) {
          return '(${enumField(owner, t)} ${expr(e.receiver)})';
        }
        if (t is Field && owner != null && !t.isStatic && _opaque(owner)) {
          return term ? throw Unsupported('a field not seen read in a closure') : opaqueMember(owner, t, e.receiver, answer: typeOf(e)) ?? (throw Unsupported('a field of a handle'));
        }
        if (t is Field) {
          // A superclass's field read through a subclass, whose record does not hold it.
          if (typeOf(e.receiver) case InterfaceType(:final classNode) when classNode != owner) throw Unsupported('an inherited field');
          if (isCollection(t.type) && !t.isFinal && !_readOnce(e)) {
            throw Unsupported('a collection field read whole');
          }
          final read = '${expr(e.receiver)}.${fieldName(t)}';
          // A field of a type parameter read at another type.
          if (type(t.type) != type(typeOf(e))) return readAsArgument(t.type, at: typeOf(e), read: read);
          return read;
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
                if (term) return '(B.of_int (S.length $self))';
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
            if (term && specFree) throw Unsupported('getter call in a closure');
            usedProcs.add(t);
            return '(get_${memberIdent(t)} self)';
          }
        }
        if ((owner != null && !term ? opaqueMember(owner, t, e.receiver, answer: typeOf(e)) : null) case final d?) return d;
        if (specFree && owner != null && t is Procedure && t.isGetter &&
            readOnly(owner, t)) {
          if (term) throw Unsupported('get in a closure');
          return foreignGet(owner, t, e.receiver);
        }
        if ((specFree && !term && owner != null ? sdkGet(e, owner) : null) case final d?) return d;
        return otherGet(e, owner, t);
      case InstanceSet():
        final t = e.interfaceTarget;
        if (term) throw Unsupported('assignment in a closure');
        if (t is Field && e.receiver is ThisExpression) {
          return ownFieldWrite(e, t);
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
        final owner = handleOwner(e.receiver, t) ?? t.enclosingClass;
        if (owner != null && _isCore(owner, 'StringBuffer') && specFree) {
          return bufferCall(e);
        }
        if (owner != null && _isByteBuffer(owner)) {
          if (bytesCall(e) case final d?) return d;
        }
        if (owner != null) {
          if (codecCall(e, owner) case final d?) return d;
        }
        if (owner != null && (_isCore(owner, 'num') || _isCore(owner, 'double') || _isCore(owner, 'int'))) {
          if (doubleCall(e) case final d?) return d;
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
          if (op == 'compareTo' &&
              args.length == 1 &&
              _isInt(typeOf(e.receiver)) &&
              _isInt(typeOf(args.single))) {
            return intCompare(expr(e.receiver), expr(args.single));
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
            const re = {
              'str_split', 'str_replace_all', 'str_replace_first', 'str_starts_with',
              'str_contains', 'str_index_of', 'str_last_index_of',
            };
            final t = e.interfaceTarget;
            if (ext == 'str_index_of' && pos.length == 2 && specFree && !term) return reIndexFrom(e);
            if (!re.contains(ext) ||
                (t is Procedure && pos.length > t.function.requiredParameterCount)) {
              throw Unsupported('a String method given a pattern');
            }
            return '(${ext}_re ${expr(e.receiver)} ${pos.map(expr).join(' ')})';
          }
          final given = e.arguments.positional.length;
          if ((ext == 'str_index_of' || ext == 'str_contains') && given == 2) {
            return '(${ext == 'str_contains' ? 'str_contains_from' : 'str_index_of_from'} '
                '${expr(e.receiver)} ${e.arguments.positional.map(expr).join(' ')})';
          }
          // These take an optional start the extern does not.
          const fromStart = {
            'str_last_index_of', 'str_starts_with', 'str_replace_first',
            'seq_index_of', 're_all_matches', 're_first_match',
          };
          final t = e.interfaceTarget;
          if (fromStart.contains(ext) &&
              t is Procedure &&
              given > t.function.requiredParameterCount) {
            throw Unsupported('an optional argument of ${e.name.text} passed');
          }
          final self = expr(e.receiver);
          final lt = typeOf(e.receiver);
          // A list's element asked for, as `contains` and `indexOf` take it.
          final elem = const {'seq_contains', 'seq_index_of'}.contains(ext) &&
                  lt is InterfaceType && lt.typeArguments.length == 1
              ? lt.typeArguments.single
              : null;
          final args = [
            self,
            for (final a in e.arguments.positional) elem != null ? exprAs(a, elem) : expr(a),
            // substring(start) and sublist(start) run to the end.
            if (ext == 'str_substring' && e.arguments.positional.length == 1)
              '(str_length $self)',
            if ((ext == 'list_sublist' || ext == 're_match_prefix') && e.arguments.positional.length == 1)
              ext == 'list_sublist' ? '(list_length $self)' : bv(0),
            if (ext == 'list_join' && e.arguments.positional.isEmpty)
              stringLit(''),
            // padLeft(n) and padRight(n) pad with spaces.
            if ((ext == 'str_pad_left' || ext == 'str_pad_right') &&
                e.arguments.positional.length == 1)
              stringLit(' '),
          ];
          return '($ext ${args.join(' ')})';
        }
        if (entryAdd(e) case final s?) return s;
        if (owner != null &&
            (_isCore(owner, 'Map') || _isCore(owner, 'Set'))) {
          return collectionCall(e, owner);
        }
        if (owner != null &&
            _isList(owner) &&
            e.name.text == 'add' &&
            e.receiver is InstanceInvocation &&
            (e.receiver as InstanceInvocation).name.text == 'putIfAbsent') {
          return putIfAbsentAdd(e);
        }
        if (owner != null && _isList(owner) && e.name.text == 'sort') {
          if (sortCall(e) case final s?) return s;
        }
        if (owner != null && _isList(owner) && e.name.text == 'addAll') {
          final p = place(e.receiver);
          if (p == null || term) {
            throw Unsupported('change to a collection not owned');
          }
          final more = e.arguments.positional.single;
          final into = switch (typeOf(e.receiver)) { InterfaceType(typeArguments: [final a]) => a, _ => null };
          return '($p <- S.(++) $p ${isSet(typeOf(more)) ? exprAs(more, typeOf(e.receiver)) : into == null ? expr(more) : listAs(more, into)})';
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
        if (specFree && !term && owner != null && _isList(owner)) {
          if (listChange(e) case final c?) return c;
        }
        if (owner != null && _isList(owner)) {
          if (listMutation(e) case final m?) return m;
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
          final elem = rt is InterfaceType && rt.typeArguments.length == 1 ? rt.typeArguments.single : null;
          if (elem != null && _subclassAt(typeOf(x), elem) && !isObject(elem) && !(specFree && elem is InterfaceType && _opaque(elem.classNode))) {
            throw Unsupported('a value of a subtype');
          }
          // An element of a family's list is held as an object, and a record's fields as theirs.
          final v = elem != null && (isObject(elem) || elem is RecordType || (specFree && elem is InterfaceType && _opaque(elem.classNode))) ? exprAs(x, elem) : expr(x);
          final p = place(e.receiver);
          if (p != null) return '($p <- S.snoc $p $v)';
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
            if (from) {
              final kept = setWhere(r.receiver, r.arguments.positional.single);
              return toSet ? kept : '(set_to_list $kept)';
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
        if ((owner != null && !term && e.arguments.positional.isEmpty && e.arguments.named.isEmpty ? opaqueMember(owner, t, e.receiver, answer: typeOf(e)) : null) case final d?) return d;
        if ((owner != null && !term ? opaqueCall(owner, e) : null) case final d?) return d;
        if (specFree && owner != null && t is Procedure && readOnly(owner, t)) {
          if (term) throw Unsupported('method call in a closure');
          return foreignCall(owner, t, e);
        }
        if ((specFree && !term && owner != null ? callOut(e, owner, t) : null) case final d?) return d;
        if ((specFree && !term && owner != null ? sdkCall(e, owner) : null) case final d?) return d;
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
        if (specFree && _isUnawaited(t) && w != null) return unawaitedCall(w);
        if (frameworkCall(e) case final f?) return f;
        if (t.name.text.endsWith('|get#firstOrNull') &&
            w is InstanceInvocation &&
            w.name.text == 'where' &&
            _isList(w.interfaceTarget.enclosingClass!)) {
          return listClosureCall(
              'first_where', w.receiver, w.arguments.positional.single);
        }
        final wt = w == null ? null : typeOf(w);
        if (wt is InterfaceType && _isList(wt.classNode) && !isSet(wt)) {
          // A nullable element is already the answer's option.
          final some = wt.typeArguments.length == 1 && wt.typeArguments.single.nullability == Nullability.nullable ? '' : 'Some ';
          switch (t.name.text) {
            case 'IterableExtensions|get#firstOrNull':
              return '(let l_ = ${expr(w!)} in if S.length l_ = 0 then None else ${some}(S.get l_ 0))';
            case 'IterableExtensions|get#lastOrNull':
              return '(let l_ = ${expr(w!)} in if S.length l_ = 0 then None '
                  'else $some(S.get l_ (S.length l_ - 1)))';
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
          // Named arguments or a query: the cases coreStatic knows.
          if (e.arguments.named.isNotEmpty ||
              (sext == 'uri_https' && e.arguments.positional.length != 2)) {
            return coreStatic(e, t);
          }
          final call = '($sext ${e.arguments.positional.map(expr).join(' ')})';
          if (sext == 'regexp_of' ? _stringConstant(w) : null case final p?) patterns.add(p);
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
        if (sdkCopy(e, t) case final c?) return c;
        return coreStatic(e, t);
      case ConstructorInvocation():
        if (hmacNew(e) case final d?) return d;
        final cls = e.target.enclosingClass;
        if (_isCore(cls, 'MapEntry')) {
          return '(${e.arguments.positional.map(expr).join(', ')})';
        }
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
        final made = coreNew(e, cls) ?? handleNew(e, cls);
        if (made != null) return made;
        if (!isDataClass(cls) &&
            !(cls == target && (specFree || cls.typeParameters.isEmpty) && _dataShaped(cls, own: true))) {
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
          if (init.value case VariableGet(:final variable) when names[variable] != null) {
            parts.add('${fieldName(init.field)} = ${names[variable]}');
          } else {
            // The class's own constructor computes the field: in the order
            // its initializers run.
            final v = 'fi_${temps++}';
            binds.add('let $v = ${exprAs(init.value, init.field.type)} in');
            parts.add('${fieldName(init.field)} = $v');
          }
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
        if (n == 1) return expr(e.receiver);
        final names = [for (var i = 0; i < n; i++) i == e.index ? 'x_at' : '_'];
        return '(match ${expr(e.receiver)} with (${names.join(', ')}) -> x_at end)';
      case RecordNameGet():
        return recordField(e);
      case IsExpression():
        return isTest(e);
      case AsExpression():
        return cast(e);
      case FunctionInvocation()
          when e.receiver is VariableGet &&
              passedClosures.containsKey((e.receiver as VariableGet).variable):
        return callClosure(passedClosures[(e.receiver as VariableGet).variable]!, e.arguments);
      case FunctionInvocation():
        return callbackCall(e);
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
      case TypeLiteral() when specFree && !term:
        return '(any ${type(coreType('Type'))})';
      case MapLiteral():
        if (e.entries.isNotEmpty && term) throw Unsupported('map literal in a closure');
        return e.entries.fold('(map_empty ())', (m, x) =>
            '(map_set $m ${exprAs(x.key, e.keyType)} ${exprAs(x.value, e.valueType)})');
      case SetLiteral():
        if (e.expressions.isNotEmpty) throw Unsupported('non-empty set literal');
        return '(set_empty ())';
      case StaticSet() when globalWrite(e) != null:
        return globalWrite(e)!;
      default:
        return otherExpr(e);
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
      case EmptyStatement() when writeBacks.containsKey(s):
        return '(let _ = ${writeBacks[s]} in ${seq(rest, end: end)})';
      case EmptyStatement():
        return seq(rest, end: end);
      case SwitchStatement():
        // A switch over an enum, each case its own arm with what follows
        // the switch, as an if's branches are.
        final on = typeOf(s.expression);
        if (on is InterfaceType &&
            (_isCore(on.classNode, 'String') ||
                _isCore(on.classNode, 'int') ||
                _isCore(on.classNode, 'bool') ||
                (isTop(on) &&
                    s.cases.every((c) => c.expressions.every((x) =>
                        x is ConstantExpression &&
                        (x.constant is StringConstant || x.constant is IntConstant || x.constant is BoolConstant)))))) {
          return constantSwitch(s, on, rest, end);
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
      case ReturnStatement() when yielded != null && s.expression == null:
        return '(return $yielded)';
      case YieldStatement() when yielded != null:
        return '(let _ = ${yieldTo(s)} in ${seq(rest, end: end)})';
      case ReturnStatement() when returnRaise != null:
        final v = s.expression;
        return '(raise ($returnRaise ${v == null ? '()' : returnedValue(v)}))';
      case ReturnStatement() when returnBreaks != null && s.expression == null:
        return '(raise Break_$returnBreaks)';
      case ReturnStatement():
        final v = s.expression;
        final value = v == null ? '()' : returnedValue(v);
        return loopDepth > 0 ? '(return $value)' : value;
      case LabeledStatement() when !_breaksTo(s):
        // A label nothing breaks to, as the front end puts on a switch.
        return seq([s.body, ...rest], end: end);
      case LabeledStatement():
        // A return inside leaves the block too, as a loop's does.
        final escapes = loopDepth == 0 && _returns(s.body);
        if (escapes && !specFree) {
          throw Unsupported('return out of a block broken out of');
        }
        final n = labels[s] = labelsMade++;
        if (escapes) loopDepth++;
        final inner = seq([s.body], end: () => '()');
        if (escapes) loopDepth--;
        return '(let _ = try $inner '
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
      case TryFinally():
        return tryFinally(s, rest: rest, end: end);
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
          final binds = caught(c, reads.captured);
          if (c.guard is DynamicType || isTop(c.guard)) catchesAll = true;
          handlers.add('($binds${rest.isEmpty ? seq([c.body], end: end) : seq([c.body], end: () => '()')})');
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
        // One that returns from inside a loop is a function of its own, as
        // inlined its return would leave the method.
        final loopReturn = _ReturnInLoop();
        s.function.body?.accept(loopReturn);
        final takesClosure = [
          ...s.function.positionalParameters,
          ...s.function.namedParameters,
        ].any((p) => p.type is FunctionType);
        if (!self.found && !(specFree && loopReturn.found && !takesClosure)) {
          return seq(rest, end: end);
        }
        recursive.add(s.variable);
        return '(${localRec(s.variable, s.function)} in\n  ${seq(rest, end: end)})';
      case WhileStatement():
        final n = ++loops;
        final kept = loopFacts(n, specFree ? lengthsKept(s, n) + selfBounds() : '');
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
        final kept = loopFacts(n, specFree ? lengthsKept(s, n) + selfBounds() : '');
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
        if (sameAs(s) != null) return seq(rest, end: end);
        if ((specFree ? bucketOf(s) : null) case final b? when init != null) {
          final mapType = b.map.type;
          if (mapType is! InterfaceType || mapType.typeArguments.length != 2) {
            throw Unsupported('a map of another type');
          }
          final m = varName(b.map);
          // The key read once, where the value is first named.
          final k = 'bk_${temps++}';
          final back = '($m <- map_set $m $k ${varName(s)})';
          final marked = <Statement>[];
          for (final st in rest) {
            marked.add(st);
            final u = _Uses(s);
            st.accept(u);
            if (u.found) {
              final mark = EmptyStatement();
              writeBacks[mark] = back;
              marked.add(mark);
            }
          }
          bucketKey = k;
          final value = exprAs(init, s.type);
          if (bucketKey != null) throw Unsupported('a map value named while it changes');
          final key = expr((init as InstanceInvocation).arguments.positional.first);
          return '(let $k = $key in let ref ${varName(s)} : ${type(s.type)} = $value '
              'in ${seq(marked, end: end)})';
        }
        final ty = type(s.type);
        final ref = mutable.contains(s) ? 'ref ' : '';
        if (init == null && s.type.nullability == Nullability.nullable && s.type is! VoidType) {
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
  String procedureOnce(Procedure p, String clauses) {
    final fn = p.function;
    final gen = specFree && fn.asyncMarker == AsyncMarker.SyncStar;
    final async = specFree && fn.asyncMarker == AsyncMarker.Async;
    if (fn.asyncMarker != AsyncMarker.Sync && !gen && !async) {
      throw Unsupported('async (${fn.asyncMarker.name})');
    }
    if (p.isSetter) throw Unsupported('setter');
    final body = fn.body;
    if (body == null) throw Unsupported('no body');
    final m = _Mutated(names: specFree ? library : null);
    body.accept(m);
    mutable = m.vars;
    enter(p);
    returnType = async ? fn.emittedValueType : fn.returnType;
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
    if ((specFree ? _AliasHazard.of(p, env) : null) case final f?) throw Unsupported(f);
    // A parameter assigned is a local copy; one changed in place would be
    // the caller's too, which a value cannot show.
    final inPlace = _Mutated(inPlaceOnly: true, names: specFree ? library : null);
    body.accept(inPlace);
    final rebound = <VariableDeclaration>[];
    for (final v in [...fn.positionalParameters, ...fn.namedParameters]) {
      if (!mutable.contains(v)) continue;
      if (!specFree || (inPlace.vars.contains(v) && !_changedAlone(p, v))) {
        throw Unsupported('a parameter changed');
      }
      rebound.add(v);
    }
    final ret = type(returnType!);
    final params = [
      if (!p.isStatic) '(self: ${isFamily(target!) ? 'dobject' : recordName(target!)})',
      for (final v in [...fn.positionalParameters, ...fn.namedParameters])
        '(${_paramsUnseen && v.type is FunctionType && !nullableAt(v.type) && onlyCalled(v, fn.body) ? 'ghost ' : ''}${varName(v)}: ${type(v.type)})',
    ];
    final name = procName(p);
    yielded = gen ? 'yl_' : null;
    final calledBefore = usedProcs.remove(p);
    final body0 = gen
        ? '(let ref yl_ = (S.empty : $ret) in let _ = ${seq([body], end: () => '()')} in yl_)'
        : seq([body], end: () {
            if (ret == 'unit') return '()';
            return fallOff(ret);
          });
    yielded = null;
    // A method that calls itself, which may run forever; a call in a closure dropped as code not seen is none.
    final rec = specFree && usedProcs.contains(p) && RegExp('\\b${RegExp.escape(name)}\\b').hasMatch(body0);
    if (calledBefore) usedProcs.add(p);
    if (body0.contains(havocMark) && rebound.any(inPlace.vars.contains)) throw Unsupported('a parameter changed');
    final body1 = withHavoc(p, body0);
    final code = rebound.isEmpty
        ? body1
        : '(${rebound.map((v) => 'let ref ${varName(v)} = ${varName(v)} in').join(' ')} $body1)';
    final raises =
        code.contains('raise DartAssert') ? '  raises { DartAssert -> false }\n' : '';
    final assumed = specFree
        ? '${entryAsserts(body)}${classInvariants(p)}'
        : '';
    final args = params.isEmpty ? '()' : params.join(' ');
    // Assumptions that contradict each other prove every goal: false must
    // not follow from them.
    final vacuity = assumed.isEmpty
        ? ''
        : 'let vacuity_$name $args : unit\n$assumed  ensures { false }\n= ()\n';
    lastVacuity = vacuity;
    return 'let ${rec ? 'rec ' : ''}$name $args : $ret\n'
        '$clauses$assumed${rec && !freeClauses(code).contains('diverges') ? '  diverges\n' : ''}${freeClauses(code)}$raises'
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
