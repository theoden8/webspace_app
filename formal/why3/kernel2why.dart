// Translates a subset of Dart Kernel (.dill) into WhyML (Why3), for
// formal/why3/check.sh. Reads package:kernel at the SDK tag of the Dart that
// compiled the .dill, whose AST it follows.
//
// Usage:
//   dart kernel2why.dart translate <file.dill> <library-uri> <Class> [spec.mlw]
//   dart kernel2why.dart coverage  <file.dill> <library-uri-prefix>
//
// Supported subset: non-null int (as Int64, so arithmetic carries overflow
// checks) and bool fields, parameters and locals; "data classes" (all fields
// final, set straight from constructor parameters) as immutable records;
// blocks, if/else, return, local finals, field assignment, calls to methods
// and getters of the same class, int arithmetic and comparisons, !, &&, ||,
// ?:, and constants. Everything else is reported as unsupported, by reason.
//
// Statement sequences become expressions in continuation style:
//   if (c) { A; return x; } B; return y;
// becomes
//   if c then (A; x) else (B; y)
// so early returns need no exceptions.
//
// A static const int field of the class becomes a logic constant of the same
// name, so a contract reads the code's value instead of restating it.
//
// A spec file attaches contracts by name:
//   (*@ preamble *)    WhyML inserted after the types (predicates, ...)
//   (*@ method m *)    requires/ensures/writes clauses for method m
//   (*@ create *)      clauses for the generated constructor
//   (*@ epilogue *)    WhyML appended at the end of the module

import 'dart:io';

import 'package:kernel/kernel.dart';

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
};

String ident(String dartName) {
  var n = dartName.replaceAll(RegExp(r'^_+'), '');
  if (n.isEmpty) n = 'x';
  n = n[0].toLowerCase() + n.substring(1);
  if (_keywords.contains(n)) n = '${n}_';
  return n;
}

bool _isCore(Class c, String name) =>
    c.name == name && c.enclosingLibrary.importUri.toString() == 'dart:core';

class Translator {
  final Class target;
  final Map<Class, String> dataClasses = {};
  final Map<Field, String> fieldNames = {};
  final Set<Procedure> usedProcs = {};

  Translator(this.target);

  String recordName(Class c) => ident(c.name);

  String varName(VariableDeclaration v) => v.name ?? 'v';

  String initials(Class c) =>
      c.name.replaceAll(RegExp(r'[^A-Z]'), '').toLowerCase();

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

  String fieldName(Field f) {
    final existing = fieldNames[f];
    if (existing != null) return existing;
    final cls = f.enclosingClass!;
    final n = cls == target
        ? ident(f.name.text)
        : '${initials(cls)}_${ident(f.name.text)}';
    fieldNames[f] = n;
    return n;
  }

  /// Enums met so far, emitted as WhyML variant types.
  final Map<Class, String> enums = {};

  /// String literals met so far, emitted as distinct opaque constants.
  final Map<String, String> strings = {};
  bool usesString = false;

  String enumCtor(Class cls, String element) => '${cls.name}_$element';

  String stringLit(String value) {
    usesString = true;
    return strings.putIfAbsent(value, () => 's_${strings.length}');
  }

  /// Static type of the expressions the subset supports, for equality.
  DartType typeOf(Expression e) {
    switch (e) {
      case VariableGet():
        return e.variable.type;
      case InstanceGet():
        return e.resultType;
      case ConstantExpression():
        return e.type;
      case StaticGet():
        return e.target.getterType;
      case InstanceInvocation():
        return e.functionType.returnType;
      case ConditionalExpression():
        return e.staticType;
      case IntLiteral():
      case BoolLiteral():
      case StringLiteral():
        final name = e is IntLiteral
            ? 'int'
            : e is BoolLiteral
                ? 'bool'
                : 'String';
        return InterfaceType(
            target.enclosingLibrary.enclosingComponent!.libraries
                .firstWhere((l) => l.importUri.toString() == 'dart:core')
                .classes
                .firstWhere((c) => c.name == name),
            Nullability.nonNullable);
      default:
        throw Unsupported('equality on ${e.runtimeType}');
    }
  }

  String type(DartType t) {
    if (t is VoidType) return 'unit';
    if (t is InterfaceType) {
      if (t.nullability == Nullability.nullable) {
        throw Unsupported('nullable type ${t.classNode.name}?');
      }
      if (_isCore(t.classNode, 'int')) return 'int64';
      if (_isCore(t.classNode, 'bool')) return 'bool';
      if (_isCore(t.classNode, 'String')) {
        usesString = true;
        return 'dstring';
      }
      if (t.classNode.isEnum) {
        return enums[t.classNode] = ident(t.classNode.name);
      }
      if (isDataClass(t.classNode)) {
        dataClasses[t.classNode] = recordName(t.classNode);
        for (final f in t.classNode.fields.where((f) => !f.isStatic)) {
          type(f.type);
        }
        return recordName(t.classNode);
      }
      if (t.classNode == target) return recordName(target);
      throw Unsupported('type ${t.classNode.name}');
    }
    throw Unsupported('type ${t.runtimeType}');
  }

  // ---------------------------------------------------------------- exprs

  String constant(Constant c) {
    if (c is IntConstant) return '(${c.value}:int64)';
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
      type(InterfaceType(cls, Nullability.nonNullable));
      final parts = <String>[];
      c.fieldValues.forEach((ref, v) {
        parts.add('${fieldName(ref.asField)} = ${constant(v)}');
      });
      return '{ ${parts.join('; ')} }';
    }
    throw Unsupported('constant ${c.runtimeType}');
  }

  static const _intOps = {
    '+': '+', '-': '-', '*': '*', '<': '<', '<=': '<=', '>': '>', '>=': '>=',
  };

  String expr(Expression e) {
    switch (e) {
      case ThisExpression():
        return 'self';
      case IntLiteral():
        return '(${e.value}:int64)';
      case BoolLiteral():
        return '${e.value}';
      case ConstantExpression():
        return constant(e.constant);
      case VariableGet():
        type(e.variable.type);
        return ident(varName(e.variable));
      case Not():
        return '(not ${expr(e.operand)})';
      case LogicalExpression():
        final op =
            e.operatorEnum == LogicalExpressionOperator.AND ? '&&' : '||';
        return '(${expr(e.left)} $op ${expr(e.right)})';
      case ConditionalExpression():
        return '(if ${expr(e.condition)} then ${expr(e.then)} '
            'else ${expr(e.otherwise)})';
      case StringLiteral():
        return stringLit(e.value);
      case StaticGet():
        final t = e.target;
        if (t is Field && t.isEnumElement) {
          type(InterfaceType(t.enclosingClass!, Nullability.nonNullable));
          return enumCtor(t.enclosingClass!, t.name.text);
        }
        throw Unsupported('static get ${t.name.text}');
      case EqualsCall():
        final ty = type(typeOf(e.left));
        final l = expr(e.left), r = expr(e.right);
        if (ty == 'int64') return '($l = $r)';
        if (ty == 'bool') return '(eqb $l $r)';
        if (ty == 'dstring') return '(eq_str $l $r)';
        if (enums.containsValue(ty)) return '(eq_$ty $l $r)';
        throw Unsupported('equality on $ty');
      case InstanceGet():
        final t = e.interfaceTarget;
        if (t is Field) {
          type(t.type);
          return '${expr(e.receiver)}.${fieldName(t)}';
        }
        if (t is Procedure &&
            t.isGetter &&
            t.enclosingClass == target &&
            e.receiver is ThisExpression) {
          usedProcs.add(t);
          return '(get_${ident(t.name.text)} self)';
        }
        throw Unsupported('get of ${t.enclosingClass?.name}.${t.name.text}');
      case InstanceSet():
        final t = e.interfaceTarget;
        if (t is Field && e.receiver is ThisExpression) {
          type(t.type);
          return 'self.${fieldName(t)} <- ${expr(e.value)}';
        }
        throw Unsupported('set of ${t.name.text}');
      case InstanceInvocation():
        final t = e.interfaceTarget;
        final owner = t.enclosingClass;
        if (owner != null &&
            (_isCore(owner, 'num') || _isCore(owner, 'int')) &&
            _intOps.containsKey(e.name.text) &&
            e.arguments.positional.length == 1) {
          return '(${expr(e.receiver)} ${_intOps[e.name.text]} '
              '${expr(e.arguments.positional.single)})';
        }
        if (owner == target && e.receiver is ThisExpression) {
          usedProcs.add(t);
          final given = {for (final n in e.arguments.named) n.name: n.value};
          final args = [
            ...e.arguments.positional.map(expr),
            // Named arguments in declaration order; a missing one takes its
            // default value.
            for (final p in t.function.namedParameters)
              expr(given[p.name] ??
                  p.initializer ??
                  (throw Unsupported('missing named argument'))),
          ].join(' ');
          return '(${ident(t.name.text)} self${args.isEmpty ? '' : ' $args'})';
        }
        throw Unsupported('call ${owner?.name}.${e.name.text}');
      case ConstructorInvocation():
        final cls = e.target.enclosingClass;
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
          params[fn.namedParameters
              .firstWhere((p) => p.name == n.name)] =
              n.value;
        }
        final parts = <String>[];
        for (final init
            in e.target.initializers.whereType<FieldInitializer>()) {
          final get = init.value;
          final v = get is VariableGet ? params[get.variable] : null;
          if (v == null) throw Unsupported('defaulted constructor argument');
          parts.add('${fieldName(init.field)} = ${expr(v)}');
        }
        return '{ ${parts.join('; ')} }';
      default:
        throw Unsupported('expression ${e.runtimeType}');
    }
  }

  // ----------------------------------------------------------- statements

  String seq(List<Statement> ss, bool isVoid) {
    if (ss.isEmpty) {
      if (isVoid) return '()';
      throw Unsupported('falls off the end of a non-void method');
    }
    final s = ss.first;
    final rest = ss.sublist(1);
    switch (s) {
      case Block():
        return seq([...s.statements, ...rest], isVoid);
      case EmptyStatement():
        return seq(rest, isVoid);
      case ReturnStatement():
        final v = s.expression;
        return v == null ? '()' : expr(v);
      case IfStatement():
        final c = expr(s.condition);
        final t = seq([s.then, ...rest], isVoid);
        final o = s.otherwise;
        final f = seq([if (o != null) o, ...rest], isVoid);
        return '(if $c then begin $t end else begin $f end)';
      case ExpressionStatement():
        return '(let _ = ${expr(s.expression)} in ${seq(rest, isVoid)})';
      case VariableDeclaration():
        final init = s.initializer;
        if (init == null) throw Unsupported('uninitialized local');
        type(s.type);
        return '(let ${ident(varName(s))} = ${expr(init)} '
            'in ${seq(rest, isVoid)})';
      default:
        throw Unsupported('statement ${s.runtimeType}');
    }
  }

  // ------------------------------------------------------------- members

  /// One WhyML function for [p], or throws [Unsupported].
  String procedure(Procedure p, String clauses) {
    final fn = p.function;
    if (fn.asyncMarker != AsyncMarker.Sync) {
      throw Unsupported('async (${fn.asyncMarker.name})');
    }
    if (fn.typeParameters.isNotEmpty) throw Unsupported('generic method');
    final body = fn.body;
    if (body == null) throw Unsupported('no body');
    final ret = type(fn.returnType);
    final params = [
      if (!p.isStatic) '(self: ${recordName(target)})',
      for (final v in fn.positionalParameters)
        '(${ident(varName(v))}: ${type(v.type)})',
      for (final v in fn.namedParameters)
        '(${ident(varName(v))}: ${type(v.type)})',
    ];
    final name = p.isGetter ? 'get_${ident(p.name.text)}' : ident(p.name.text);
    if (p.isSetter) throw Unsupported('setter');
    final code = seq([body], ret == 'unit');
    return 'let $name ${params.isEmpty ? '()' : params.join(' ')} : $ret\n'
        '$clauses'
        '= $code\n';
  }

  String constructor(String clauses) {
    final fields = target.fields.where((f) => !f.isStatic).toList();
    if (fields.isEmpty) throw Unsupported('class without instance fields');
    final ctors = target.constructors;
    if (ctors.length != 1 ||
        ctors.single.function.positionalParameters.isNotEmpty ||
        ctors.single.function.namedParameters.isNotEmpty) {
      throw Unsupported('constructor with parameters');
    }
    final parts = <String>[];
    for (final f in fields) {
      final init = f.initializer;
      if (init == null) throw Unsupported('field without initializer');
      parts.add('${fieldName(f)} = ${expr(init)}');
    }
    return 'let create () : ${recordName(target)}\n$clauses'
        '= { ${parts.join('; ')} }\n';
  }

  String recordDecl(Class c, {required bool mutable}) {
    final fields = c.fields.where((f) => !f.isStatic).map(
        (f) => '${mutable ? 'mutable ' : ''}${fieldName(f)} : ${type(f.type)};');
    return 'type ${recordName(c)} = {\n  ${fields.join('\n  ')}\n}\n';
  }
}

Map<String, String> readSpec(String? path) {
  final out = <String, String>{};
  if (path == null) return out;
  String? key;
  final buf = StringBuffer();
  for (final line in File(path).readAsLinesSync()) {
    final m = RegExp(r'^\(\*@\s*(.*?)\s*\*\)\s*$').firstMatch(line);
    if (m != null) {
      if (key != null) out[key] = buf.toString();
      key = m.group(1);
      buf.clear();
    } else if (key != null) {
      buf.writeln(line);
    }
  }
  if (key != null) out[key] = buf.toString();
  return out;
}

String translateClass(Class cls, Map<String, String> spec) {
  final tr = Translator(cls);
  // Methods first, so the types they mention are known.
  final procs = cls.procedures
      .where((p) => !p.isAbstract && !p.isSynthetic && !p.isForwardingStub)
      .toList();
  final bodies = <Procedure, String>{};
  for (final p in procs) {
    final key = p.isGetter
        ? 'method get_${ident(p.name.text)}'
        : 'method ${ident(p.name.text)}';
    bodies[p] = tr.procedure(p, spec[key] ?? '');
  }
  final create = tr.constructor(spec['create'] ?? '');
  // Callees before callers (no recursion in the subset).
  final order = <Procedure>[];
  final calls = <Procedure, Set<Procedure>>{};
  for (final p in procs) {
    final t = Translator(cls)..dataClasses.addAll(tr.dataClasses);
    try {
      t.procedure(p, '');
    } on Unsupported {
      // already succeeded above
    }
    calls[p] = t.usedProcs;
  }
  void visit(Procedure p, Set<Procedure> stack) {
    if (order.contains(p)) return;
    if (!stack.add(p)) throw Unsupported('recursion');
    for (final q in calls[p] ?? const <Procedure>{}) {
      visit(q, stack);
    }
    order.add(p);
  }

  for (final p in procs) {
    visit(p, {});
  }
  final out = StringBuffer()
    ..writeln('(* Generated by kernel2why.dart from Kernel of '
        '${cls.enclosingLibrary.importUri}, class ${cls.name}. *)')
    ..writeln('module ${cls.name}')
    ..writeln('  use int.Int')
    ..writeln('  use mach.int.Int64')
    ..writeln('  use bool.Bool')
    ..writeln();
  if (tr.usesString) {
    out
      ..writeln('(* Dart String, opaque: only equality and literals. *)')
      ..writeln('type dstring')
      ..writeln('val eq_str (a b: dstring) : bool ensures { result <-> a = b }');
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
    out.writeln();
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
  for (final d in tr.dataClasses.keys) {
    out.writeln(tr.recordDecl(d, mutable: false));
  }
  out.writeln(tr.recordDecl(cls, mutable: true));
  for (final f in cls.fields.where((f) => f.isStatic && f.isConst)) {
    final init = f.initializer;
    final value = switch (init) {
      IntLiteral(:final value) => value,
      ConstantExpression(constant: IntConstant(:final value)) => value,
      _ => null,
    };
    if (value != null) {
      out.writeln('  constant ${ident(f.name.text)} : int = $value');
    }
  }
  if (spec['preamble'] != null) out.writeln(spec['preamble']);
  out.writeln(create);
  for (final p in order) {
    out.writeln(bodies[p]);
  }
  if (spec['epilogue'] != null) out.writeln(spec['epilogue']);
  out.writeln('end');
  return out.toString();
}

void coverage(Component c, String prefix) {
  final reasons = <String, int>{};
  final typeNames = <String, int>{};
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
          Translator(cls).procedure(p, '');
          ok++;
          counts[0]++;
        } on Unsupported catch (u) {
          final r = u.reason.replaceAll(RegExp(r'type \w+'), 'type <class>');
          reasons[r] = (reasons[r] ?? 0) + 1;
          if (u.reason.startsWith('type ') ||
              u.reason.startsWith('nullable type ')) {
            typeNames[u.reason] = (typeNames[u.reason] ?? 0) + 1;
          }
        }
      }
    }
  }
  print('methods translated: $ok / $total');
  print('\nper library (translated / methods):');
  final libs = perLib.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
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
  print('\nunsupported types, by count:');
  final types = typeNames.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  for (final e in types.take(25)) {
    print('  ${e.value.toString().padLeft(4)}  ${e.key}');
  }
}

void main(List<String> args) {
  if (args.length < 3) {
    stderr.writeln('usage: see header of kernel2why.dart');
    exit(64);
  }
  final component = loadComponentFromBinary(args[1]);
  if (args[0] == 'coverage') {
    coverage(component, args[2]);
    return;
  }
  final lib = component.libraries
      .firstWhere((l) => l.importUri.toString() == args[2]);
  final cls = lib.classes.firstWhere((c) => c.name == args[3]);
  try {
    stdout.write(
        translateClass(cls, readSpec(args.length > 4 ? args[4] : null)));
  } on Unsupported catch (u) {
    stderr.writeln('unsupported: $u');
    exit(1);
  }
}
