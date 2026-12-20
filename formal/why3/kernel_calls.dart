// The translator's calls: dart:core members dart.mlw declares, the
// engine's own methods and constructors, and the closures they take; part
// of that library, so its private names are shared.
part of 'kernel2why.dart';

/// dart:core members dart.mlw declares, by class and member.
const _externs = {
  'Uri.tryParse': 'uri_try_parse',
  'Uri.scheme': 'uri_scheme',
  'Uri.host': 'uri_host',
  'Uri.path': 'uri_path',
  'Uri.query': 'uri_query',
  'Uri.hasPort': 'uri_has_port',
  'Uri.hasQuery': 'uri_has_query',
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
  'String.[]': 'str_at',
  'String.codeUnitAt': 'str_code_unit_at',
  'String.codeUnits': 'str_code_units',
  'String.lastIndexOf': 'str_last_index_of',
  'int.abs': 'int_abs',
  'int.toString': 'show',
  'Uri.isScheme': 'uri_is_scheme',
  'Uri.pathSegments': 'uri_path_segments',
  'Uint8List.sublist': 'list_sublist',
  'DateTime.millisecondsSinceEpoch': 'dt_ms',
  'DateTime.month': 'dt_month',
  'DateTime.day': 'dt_day',
  'String.replaceFirst': 'str_replace_first',
  'String.hashCode': 'str_hash',
  'Uri.removeFragment': 'uri_remove_fragment',
  'Iterable.join': 'list_join',
  'Iterable.single': 'list_single',
  'List.sublist': 'list_sublist',
  'DateTime.year': 'dt_year',
  'DateTime.toIso8601String': 'dt_show',
  'Object.toString': 'show',
  'Uri.queryParameters': 'uri_query_parameters',
  'Uri.decodeComponent': 'uri_decode_component',
  'Uri.encodeComponent': 'uri_encode_component',
  'Uri.encodeQueryComponent': 'uri_encode_component',
  'Uri.parseIPv6Address': 'uri_parse_ipv6',
  'int.tryParse': 'int_try_parse',
  'int.parse': 'int_parse',
  'Uri.parse': 'uri_parse',
  'Uri.https': 'uri_https',
  'DateTime.tryParse': 'dt_try_parse',
  'RegExp.': 'regexp_of',
  'RegExp.hasMatch': 'regexp_has_match',
  'RegExp.firstMatch': 're_first_match',
  'RegExp.allMatches': 're_all_matches',
  'Match.group': 'match_group',
  'Match.[]': 'match_group',
  'Match.groupCount': 'match_group_count',
  'Match.start': 'match_start',
  'Match.end': 'match_end',
  'String.runes': 'str_runes',
  'String.padLeft': 'str_pad_left',
  'String.padRight': 'str_pad_right',
  'int.toRadixString': 'int_to_radix_string',
  'List.indexOf': 'seq_index_of',
  'DateTime.toUtc': 'dt_to_utc',
  'DateTime.toLocal': 'dt_to_local',
  'DateTime.microsecondsSinceEpoch': 'dt_us_since_epoch',
};

/// The externs dart.mlw declares as functions, which a term may apply.
final Set<String> _logicExterns = {
  for (final m in RegExp(r'^\s*(?:val |let )?function (\w+)', multiLine: true)
      .allMatches(File.fromUri(Platform.script.resolve('dart.mlw'))
          .readAsStringSync()))
    m.group(1)!,
};

/// The functions and predicates of dart.mlw that only the logic has.
final RegExp _logicOnly = RegExp(r'\b(?:' +
    RegExp(r'^\s*(?:function|predicate) (\w+)', multiLine: true)
        .allMatches(File.fromUri(Platform.script.resolve('dart.mlw')).readAsStringSync())
        .map((m) => m.group(1)!)
        .join('|') +
    r')\b');

/// The externs that throw a FormatException on text they cannot read.
const _throwingExterns = {
  'int_parse',
  'uri_parse',
  'uri_decode_component',
  'uri_parse_ipv6',
};

extension Calls on Translator {
  String? extern(Class? owner, String member) {
    if (owner == null ||
        !const {'dart:core', 'dart:typed_data'}
            .contains(owner.enclosingLibrary.importUri.toString())) {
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
        if (term != null) out[memberName(cls, i.field.name.text)] = term;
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

  /// A body run where it is called: an async or generator function's runs
  /// in part later, as its caller goes on, so it is refused.
  void _runsNow(FunctionNode f) {
    if (f.asyncMarker != AsyncMarker.Sync) throw Unsupported('a local function that is not sync');
  }

  /// A local function that calls itself, as a `let rec` over the state of
  /// the method it is declared in.
  String localRec(VariableDeclaration fn, FunctionNode f) {
    _runsNow(f);
    final params = [
      for (final v in [...f.positionalParameters, ...f.namedParameters])
        '(${varName(v)}: ${type(v.type)})',
    ];
    final savedReturn = returnType,
        savedDepth = loopDepth,
        savedBreaks = returnBreaks,
        savedYielded = yielded,
        savedRaise = returnRaise;
    returnBreaks = null;
    yielded = null;
    returnRaise = null;
    returnType = f.returnType;
    loopDepth = 0;
    final ret = type(f.returnType);
    final body = seq([f.body!], end: () {
      if (ret == 'unit') return '()';
      return fallOff(ret);
    });
    returnType = savedReturn;
    loopDepth = savedDepth;
    returnBreaks = savedBreaks;
    yielded = savedYielded;
    returnRaise = savedRaise;
    final name = varName(fn);
    final clauses = spec['local $method $name'] ?? '';
    final raises =
        body.contains('raise DartAssert') ? '  raises { DartAssert -> false }\n' : '';
    // Only a function that calls itself may run forever.
    final rec = RegExp('\\b${RegExp.escape(name)}\\b').hasMatch(body);
    final free = freeClauses(body);
    return 'let ${rec ? 'rec ' : ''}$name ${params.isEmpty ? '()' : params.join(' ')} : $ret\n'
        '$clauses${rec && specFree && !free.contains('diverges') ? '  diverges\n' : ''}$free$raises= $body';
  }

  /// A call of a local function: its body, with each parameter bound to
  /// its argument, where the call stands.
  String inline(VariableDeclaration fn, Arguments a) {
    if (term) throw Unsupported('local function in a closure');
    final f = localFunctions[fn];
    if (f == null) throw Unsupported('call of an unknown local function');
    _runsNow(f);
    if (!inlining.add(fn)) throw Unsupported('recursion');
    final params = [...f.positionalParameters, ...f.namedParameters];
    // A closure given for a parameter is inlined where the body calls it.
    final given = {for (final n in a.named) n.name: n.value};
    final passed = <VariableDeclaration>[];
    if (specFree) {
      for (var i = 0; i < params.length; i++) {
        final arg = i < f.positionalParameters.length
            ? (i < a.positional.length ? a.positional[i] : null)
            : given[params[i].name];
        if (arg is FunctionExpression) {
          passedClosures[params[i]] = arg;
          passed.add(params[i]);
        }
      }
    }
    final args = passed.isEmpty
        ? arguments(f, a)
        : [
            for (var i = 0; i < params.length; i++)
              if (passed.contains(params[i]))
                ''
              else if (i < f.positionalParameters.length)
                exprAs(a.positional[i], params[i].type)
              else if (given[params[i].name] case final v?)
                exprAs(v, params[i].type)
              else if (params[i].initializer case final d?)
                exprAs(d, params[i].type)
              else if (params[i].type.nullability == Nullability.nullable)
                'None'
              else
                throw Unsupported('missing named argument'),
          ];
    final savedReturn = returnType,
        savedDepth = loopDepth,
        savedBreaks = returnBreaks,
        savedYielded = yielded,
        savedRaise = returnRaise;
    returnBreaks = null;
    yielded = null;
    returnType = f.returnType;
    loopDepth = 0;
    final loopReturn = _ReturnInLoop();
    f.body!.accept(loopReturn);
    final raise = returnRaise =
        specFree && loopReturn.found ? 'Ret_${returnExceptions.length}' : null;
    if (raise != null) returnExceptions.add('exception $raise ${type(f.returnType)}');
    final String inner;
    try {
      inner = seq([f.body!], end: () {
        if (type(f.returnType) == 'unit') return '()';
        return fallOff(type(f.returnType));
      });
    } finally {
      returnType = savedReturn;
      loopDepth = savedDepth;
      returnBreaks = savedBreaks;
      yielded = savedYielded;
      returnRaise = savedRaise;
      inlining.remove(fn);
      passed.forEach(passedClosures.remove);
    }
    final body = raise == null || !inner.contains('raise ($raise ')
        ? inner
        : '(try $inner with $raise rv_ -> rv_ end)';
    // A return from a loop inside it would leave the method it is inlined in.
    if (body.contains('(return ')) {
      throw Unsupported('return in a loop of a local function');
    }
    final binds = [
      for (var i = 0; i < params.length; i++)
        if (!passed.contains(params[i])) 'let ${varName(params[i])} = ${args[i]} in',
    ];
    return '(${binds.join(' ')} $body)';
  }

  /// A call of a closure a local function was given: its body, with each
  /// parameter bound to its argument, where the call stands.
  String callClosure(FunctionExpression fe, Arguments a) {
    if (term) throw Unsupported('call in a closure');
    final f = fe.function;
    if (f.namedParameters.isNotEmpty || a.named.isNotEmpty) {
      throw Unsupported('a passed closure with named parameters');
    }
    final binds = [
      for (var i = 0; i < f.positionalParameters.length; i++)
        'let ${varName(f.positionalParameters[i])} = '
            '${exprAs(a.positional[i], f.positionalParameters[i].type)} in',
    ];
    return '(${binds.join(' ')} ${closureBody(f)})';
  }

  /// A function literal passed on, whose body is one expression: a pure
  /// function of its parameters and what it captures, which a closure that
  /// changes a variable cannot be.
  String lambda(FunctionExpression fe) {
    final f = fe.function;
    final body = f.body;
    if (body is! ReturnStatement || body.expression == null) {
      throw Unsupported('a closure not returned');
    }
    // Named parameters follow the positional ones in name order, as the
    // function's type and its calls take them; each one every call names.
    if (f.namedParameters.any((p) => !p.isRequired)) {
      throw Unsupported('a closure with an optional named parameter');
    }
    final named = [...f.namedParameters]..sort((a, b) => a.name!.compareTo(b.name!));
    final caps = _Captures()..declared.addAll([...f.positionalParameters, ...named]);
    body.accept(caps);
    // A final variable the front end assigns once, as a pattern's, holds
    // its one value wherever a closure can read it: read as that value.
    final fixed = <VariableDeclaration>[];
    for (final c in caps.captured) {
      if (!mutable.contains(c)) continue;
      if (!specFree || term || !c.isFinal || c.isLate) {
        throw Unsupported('a closure over a changed variable');
      }
      fixed.add(c);
    }
    final wasTerm = term;
    term = true;
    final t = expr(body.expression!);
    term = wasTerm;
    final params = [
      for (final p in [...f.positionalParameters, ...named]) '(${varName(p)}: ${type(p.type)})',
    ];
    // With no contract a closure is a function of the program's, which
    // WhyML keeps non-ghost and whose calls' preconditions it checks, unless
    // its term names what only the logic has.
    final head = 'fun ${params.isEmpty ? '(_: unit)' : params.join(' ')} -> $t';
    final fun = specFree && !_logicOnly.hasMatch(t) ? '($head)' : '(pure { $head })';
    if (fixed.isEmpty) return fun;
    return '(${fixed.map((c) => 'let ${varName(c)} = ${varName(c)} in').join(' ')} $fun)';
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
    final types = [for (final c in caps.captured) declared(c.type)];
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
    // A function parameter is called as a function of its arguments, which a
    // closure written here is, as translated; a function value from
    // elsewhere is code not seen.
    if (specFree &&
        [...a.positional, ...given.values].any((x) =>
            x is! FunctionExpression &&
            x is! StaticTearOff &&
            !_ownFunctionParameter(x, library) &&
            typeOf(x) is FunctionType)) {
      throw Unsupported('a function value passed on');
    }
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

  /// Whether [m] of [c], one of the app's other classes, is a function of
  /// its object and arguments: [c]'s fields are all final values (no
  /// collection, no object of a class that is not one), nothing overrides
  /// [m], [m] asks nothing of its caller by a leading assert, and it sets
  /// no field and changes no collection.
  bool readOnly(Class c, Procedure m) {
    if (c == target ||
        c.enclosingLibrary.importUri.isScheme('dart') ||
        m.isStatic || m.isSetter || m.isAbstract ||
        m.isExternal ||
        m.function.asyncMarker != AsyncMarker.Sync ||
        m.function.typeParameters.isNotEmpty ||
        c.typeParameters.isNotEmpty ||
        isFamily(c) ||
        _subtyped(c)) {
      return false;
    }
    final body = m.function.body;
    if (body == null) return false;
    // The fields it reads must hold values; where it uses its object only to
    // read fields, the fields it does not read are none of its business.
    final reads = _SelfReads();
    body.accept(reads);
    for (Class? k = c; k != null && !k.enclosingLibrary.importUri.isScheme('dart');
        k = k.superclass) {
      for (final f in k.fields.where((f) =>
          !f.isStatic && (reads.other || reads.fields.contains(f)))) {
        // A value class's object is its record, a collection in it a value.
        final value = isDataClass(c);
        if (!f.isFinal || isCollection(f.type) && !value) return false;
        final t = f.type;
        // An object it holds is a value too, or what it reads could move.
        if (t is InterfaceType &&
            !t.classNode.enclosingLibrary.importUri.isScheme('dart') &&
            !t.classNode.isEnum &&
            !isDataClass(t.classNode)) {
          return false;
        }
        if (!frozenType(t, field: !value)) return false;
      }
    }
    // A leading assert is its caller's to meet, which a call here would not.
    if ((body is Block ? body.statements.firstOrNull : body) is AssertStatement) {
      return false;
    }
    // What it answers is a function of its object and arguments only where
    // neither they nor what it reads elsewhere can move.
    if (!m.function.positionalParameters.every((p) => frozenType(p.type, field: false)) ||
        !m.function.namedParameters.every((p) => frozenType(p.type, field: false)) ||
        readsGlobals(m)) {
      return false;
    }
    final w = _Changes();
    body.accept(w);
    return !w.changes;
  }

  /// A read of a read-only getter of another class: an uninterpreted
  /// function of the object, which may throw.
  String foreignGet(Class c, Procedure m, Expression receiver) {
    final self = type(InterfaceType(c, Nullability.nonNullable));
    final name = 'm_${memberName(c, m.name.text)}';
    foreignMethods[name] =
        'val function $name (o: $self) : ${type(m.function.returnType)}';
    return '(if any bool then raise DartThrow else ($name ${expr(receiver)}))';
  }

  /// A call of a read-only method of another class: an uninterpreted
  /// function of the object and the arguments, which may throw.
  String foreignCall(Class c, Procedure m, InstanceInvocation e) {
    final self = type(InterfaceType(c, Nullability.nonNullable));
    final name = 'm_${memberName(c, m.name.text)}';
    final fn = m.function;
    final params = [
      for (final p in fn.positionalParameters) type(p.type),
      for (final p in fn.namedParameters.toList()
        ..sort((a, b) => a.name!.compareTo(b.name!)))
        type(p.type),
    ];
    foreignMethods[name] = 'val function $name (o: $self)'
        '${[for (var i = 0; i < params.length; i++) ' (a$i: ${params[i]})'].join()}'
        ' : ${type(fn.returnType)}';
    final given = {for (final n in e.arguments.named) n.name: n.value};
    final args = [
      for (var i = 0; i < e.arguments.positional.length; i++)
        exprAs(e.arguments.positional[i], fn.positionalParameters[i].type),
      for (final p in fn.namedParameters.toList()
        ..sort((a, b) => a.name!.compareTo(b.name!)))
        exprAs(
            given[p.name] ??
                p.initializer ??
                (throw Unsupported('missing named argument')),
            p.type),
    ];
    if (e.arguments.positional.length != fn.positionalParameters.length) {
      throw Unsupported('an optional positional argument left out');
    }
    return '(if any bool then raise DartThrow else '
        '($name ${expr(e.receiver)}${args.map((a) => ' $a').join()}))';
  }

  /// `uri.replace(...)` with the parts it names: a function of the Uri and
  /// those parts, one for each set of names, which may throw on a part
  /// that does not fit.
  bool _isBuffer(DartType t) =>
      t is InterfaceType && _isCore(t.classNode, 'StringBuffer');

  /// [x] as the text a buffer's `write` adds: a string itself, anything
  /// else its `toString`.
  String shown(Expression x) {
    final t = typeOf(x);
    return t is InterfaceType &&
            _isCore(t.classNode, 'String') &&
            t.nullability == Nullability.nonNullable
        ? expr(x)
        : '(show ${expr(x)})';
  }

  /// The string a buffer holds, read where it is the receiver.
  String bufferRead(Expression receiver) {
    final was = bufferWritten;
    bufferWritten = true;
    try {
      return expr(receiver);
    } finally {
      bufferWritten = was;
    }
  }

  /// A call on a buffer, a local the method owns: its writes append to the
  /// string it holds.
  String bufferCall(InstanceInvocation e) {
    if (term) throw Unsupported('a StringBuffer in a closure');
    final pos = e.arguments.positional;
    if (e.name.text == 'toString') return bufferRead(e.receiver);
    final r = e.receiver;
    final p = r is VariableGet && mutable.contains(r.variable)
        ? varName(r.variable)
        : null;
    if (p == null) throw Unsupported('a StringBuffer not owned');
    return switch (e.name.text) {
      'write' => '($p <- str_concat $p ${shown(pos.single)})',
      'writeln' => '($p <- str_concat (str_concat $p '
          '${pos.isEmpty ? stringLit('') : shown(pos.single)}) ${stringLit('\n')})',
      'writeCharCode' => '($p <- str_concat $p (if any bool then raise DartThrow else '
          '(str_from_char_codes (S.cons ${expr(pos.single)} S.empty))))',
      'clear' => '($p <- ${stringLit('')})',
      final n => throw Unsupported('call StringBuffer.$n'),
    };
  }

  /// `Uri(...)` given named parts: an uninterpreted function of the parts
  /// given, which may throw.
  String uriNew(Procedure m, StaticInvocation e) {
    final given = [...e.arguments.named]..sort((a, b) => a.name.compareTo(b.name));
    final name = 'uri_new_${given.map((n) => ident(n.name)).join('_')}';
    // Each part at the type it is given, a part the factory takes as
    // nullable given as an option: the function is unknown either way.
    final types = <String>[], args = <String>[];
    for (final n in given) {
      final p = m.function.namedParameters.firstWhere((p) => p.name == n.name);
      final at = typeOf(n.value);
      final wrap = p.type.isPotentiallyNullable && !at.isPotentiallyNullable;
      types.add(wrap ? '(option ${type(at)})' : type(at));
      args.add(wrap ? '(Some ${expr(n.value)})' : expr(n.value));
    }
    final decl = '${[for (var i = 0; i < types.length; i++) ' (a$i: ${types[i]})'].join()}'
        '${types.isEmpty ? ' (_: unit)' : ''} : uri';
    var fn = name;
    for (var k = 2; foreignMethods.containsKey(fn) &&
        foreignMethods[fn] != 'val function $fn$decl'; k++) {
      fn = '${name}_$k';
    }
    foreignMethods[fn] = 'val function $fn$decl';
    return '(if any bool then raise DartThrow else '
        '($fn${args.isEmpty ? ' ()' : args.map((a) => ' $a').join()}))';
  }

  String uriReplace(Procedure m, InstanceInvocation e) {
    final given = [...e.arguments.named]..sort((a, b) => a.name.compareTo(b.name));
    final name = 'uri_replace_${given.map((n) => ident(n.name)).join('_')}';
    final params = [
      for (final n in given)
        m.function.namedParameters.firstWhere((p) => p.name == n.name).type,
    ];
    foreignMethods[name] = 'val function $name (u: uri)'
        '${[for (var i = 0; i < params.length; i++) ' (a$i: ${type(params[i])})'].join()}'
        ' : uri';
    final args = [
      for (var i = 0; i < given.length; i++) exprAs(given[i].value, params[i]),
    ];
    return '(if any bool then raise DartThrow else '
        '($name ${expr(e.receiver)}${args.map((a) => ' $a').join()}))';
  }
}

/// A function parameter of the method passed on as it came: called in the
/// callee as a function of its arguments, as it is here.
bool _ownFunctionParameter(Expression x, Library library) => switch (x) {
      VariableGet(:final variable) =>
        variable.parent is FunctionNode && !_assignedIn(library).contains(variable),
      _ => false,
    };
