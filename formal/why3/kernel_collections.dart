// The translator's calls on lists, sets and maps, and the closures they
// take; part of that library, so its private names are shared.
part of 'kernel2why.dart';

extension Collections on Translator {
  /// The collection [receiver] as the value an operation reads.
  String collection(Expression receiver) {
    if (receiver is InstanceGet &&
        receiver.interfaceTarget is Field &&
        receiver.receiver is ThisExpression) {
      return 'self.${fieldName(receiver.interfaceTarget as Field)}';
    }
    return expr(receiver);
  }

  /// `contains(x)` of a set of non-null values: a null [x] is in none; a
  /// set [of] nullable values holds null as it does any other.
  String nullableMember(Expression arg, String Function(String) member, {required Expression of}) {
    final keys = typeOf(of);
    final nullKeys = keys is InterfaceType &&
        keys.typeArguments.isNotEmpty &&
        keys.typeArguments.first.nullability == Nullability.nullable;
    if (nullKeys || typeOf(arg).nullability != Nullability.nullable) return member(expr(arg));
    return '(match ${expr(arg)} with None -> false | Some v_ -> ${member('v_')} end)';
  }

  String collectionCall(InstanceInvocation e, Class owner) {
    final name = e.name.text;
    final args = e.arguments.positional;
    final self = collection(e.receiver);
    if (term) {
      // A read in a closure's term: the map itself.
      if (_isCore(owner, 'Set') && name == 'contains') {
        return nullableMember(args.single, (v) => '$self[$v]', of: e.receiver);
      }
      if (_isCore(owner, 'Map') && name == 'containsKey') {
        return nullableMember(args.single, (v) => '($self[$v] <> None)', of: e.receiver);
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

    if (name == 'forEach' && specFree && args.single is FunctionExpression) {
      return forEachLoop(e, owner, self);
    }
    if (_isCore(owner, 'Map')) {
      final keyType = (typeOf(e.receiver) as InterfaceType).typeArguments[0];
      // A key where the map's key type is asked for: `Some` or an Object.
      String key(Expression k) => exprAs(k, keyType);
      switch (name) {
        case '[]':
          final valueType = (typeOf(e.receiver) as InterfaceType).typeArguments[1];
          // A nullable value's `V?` is `V`: absent and null are one null.
          String lookup(String k) {
            final get = '(map_get $self $k)';
            return nullableAt(valueType)
                ? '(match $get with None -> None | Some v_ -> v_ end)'
                : get;
          }
          final at = args.single;
          if (!term && nullableAt(typeOf(at)) && !nullableAt(keyType)) {
            // A null key, which no key of the map is, finds nothing.
            return '(match ${expr(at)} with None -> None | Some k_ -> ${lookup('k_')} end)';
          }
          return lookup(key(at));
        case '[]=':
          final mapType = typeOf(e.receiver) as InterfaceType;
          return write('(map_set $self ${key(args[0])} '
              '${exprAs(args[1], mapType.typeArguments[1])})');
        case 'containsKey':
          // A null is no key of a map of non-null keys.
          if (nullableAt(typeOf(args.single)) && !nullableAt(keyType)) {
            return nullableMember(args.single, (v) => '(map_contains_key $self $v)', of: e.receiver);
          }
          return '(map_contains_key $self ${key(args.single)})';
        case 'containsValue' when specFree:
          // Some answer; a value class's own `==` may throw.
          final base = type((typeOf(e.receiver) as InterfaceType).typeArguments[1]
              .withDeclaredNullability(Nullability.nonNullable));
          final plain = const {'B.t', 'bool', 'dstring'}.contains(base) || enums.containsValue(base);
          return '(let _ = $self in let _ = ${expr(args.single)} in '
              '${plain ? '' : 'if any bool then raise DartThrow else '}any bool)';
        case 'cast' when specFree && args.isEmpty && type(typeOf(e)) == type(typeOf(e.receiver)):
          return self;
        case 'addAll' when specFree && type(typeOf(args.single)) == type(typeOf(e.receiver)):
          return write('(map_add_all $self ${expr(args.single)})');
        case 'remove':
          final p = place(e.receiver);
          if (p == null) throw Unsupported('change to a collection not owned');
          return '(let rm_k = ${key(args.single)} in let rm_v = map_get $self rm_k in '
              'begin $p <- map_remove $self rm_k; rm_v end)';
        case 'updateAll':
        case 'removeWhere':
          return write(closureCall(name, self, e));
        case 'clear':
          return write('(map_empty ())');
        case 'update' when specFree && args[1] is FunctionExpression:
          return mapUpdate(e, self);
        case 'putIfAbsent':
          // The value the closure returns, made only where the key is new.
          final fill = args[1];
          final body = fill is FunctionExpression ? fill.function.body : null;
          if (body is! ReturnStatement || body.expression == null) {
            throw Unsupported('putIfAbsent of a closure with a body');
          }
          final p = place(e.receiver);
          if (p == null) throw Unsupported('change to a collection not owned');
          final mapType = typeOf(e.receiver) as InterfaceType;
          final given = bucketKey;
          bucketKey = null;
          final k = given ?? 'pk_${temps++}';
          return '(let $k = ${given ?? expr(args[0])} in match map_get $self $k with '
              'Some v_ -> v_ | None -> let v_ = '
              '${exprAs(body.expression!, mapType.typeArguments[1])} in '
              'begin $p <- map_set $p $k v_; v_ end end)';
      }
    }
    if (_isCore(owner, 'Set')) {
      switch (name) {
        case 'contains':
          return nullableMember(args.single, (v) => '(set_contains $self $v)', of: e.receiver);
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
          return isSet(typeOf(args.single))
              ? '($p <- set_union $self ${collection(args.single)})'
              : '($p <- set_add_seq $self ${expr(args.single)})';
        case 'clear':
          return write('(set_empty ())');
        case 'difference' || 'intersection' || 'union'
            when isSet(typeOf(args.single)) && type(typeOf(args.single)) == type(typeOf(e.receiver)):
          final op = switch (name) {
            'difference' => 'set_minus',
            'intersection' => 'set_inter',
            _ => 'set_union',
          };
          return '($op $self ${collection(args.single)})';
        case 'add':
        case 'remove':
          final p = place(e.receiver);
          final st = typeOf(e.receiver);
          final x = st is InterfaceType && st.typeArguments.length == 1
              ? exprAs(args.single, st.typeArguments.single)
              : expr(args.single);
          if (p != null) {
            return '(let (r_, s_) = set_$name $self $x in '
                'begin $p <- s_; r_ end)';
          }
          final set = specFree
              ? assignTo(e.receiver,
                  (cur) => '(let (r_, s_) = set_$name $cur $x in begin sr_ <- r_; s_ end)')
              : null;
          if (set == null) throw Unsupported('change to a collection not owned');
          return '(let ref sr_ = false in begin $set; sr_ end)';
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
    if (body == null) throw Unsupported('$op of a closure with no body');
    final wasTerm = term;
    term = true;
    try {
      return (varName(f.positionalParameters.single), termOf([body], op));
    } finally {
      term = wasTerm;
    }
  }

  /// A closure's body as a term: its final locals bound by `let`, its ifs
  /// that return a branch, and the value it returns.
  String termOf(List<Statement> ss, String op) {
    if (ss.isEmpty) throw Unsupported('$op of a closure that may not return');
    final s = ss.first, rest = ss.sublist(1);
    switch (s) {
      case Block():
        return termOf([...s.statements, ...rest], op);
      case ReturnStatement(:final expression?):
        return expr(expression);
      case VariableDeclaration(:final initializer?) when s.isFinal:
        return '(let ${varName(s)} = ${exprAs(initializer, s.type)} in ${termOf(rest, op)})';
      case IfStatement():
        final otherwise = s.otherwise;
        return '(if ${expr(s.condition)} then ${termOf([s.then, ...rest], op)} '
            'else ${termOf([if (otherwise != null) otherwise, ...rest], op)})';
      default:
        throw Unsupported('$op of a block-bodied closure');
    }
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
  String sorted(String list, Expression fn, {DartType? item}) {
    if (fn is! FunctionExpression && specFree && !term && item != null) {
      // A static function or a stable receiver's method as the comparator
      // that calls it on each pair.
      final Procedure p;
      final Expression Function(VariableDeclaration, VariableDeclaration) call;
      switch (fn) {
        case StaticTearOff(:final target) ||
              ConstantExpression(constant: StaticTearOffConstant(:final target)):
          p = target;
          call = (a, b) => StaticInvocation(p, Arguments([VariableGet(a), VariableGet(b)]));
        case InstanceTearOff(:final receiver, :final name, :final interfaceTarget) when _stable(receiver):
          p = interfaceTarget;
          call = (a, b) => InstanceInvocation(InstanceAccessKind.Instance, receiver, name,
              Arguments([VariableGet(a), VariableGet(b)]),
              interfaceTarget: p, functionType: p.function.computeFunctionType(Nullability.nonNullable));
        default:
          throw Unsupported('sort by a tear-off');
      }
      if (p.function.typeParameters.isNotEmpty || p.function.requiredParameterCount != 2) {
        throw Unsupported('sort by a tear-off');
      }
      final a = VariableDeclaration('x_sa', type: item, isFinal: true);
      final b = VariableDeclaration('x_sb', type: item, isFinal: true);
      return sortedBy(list, FunctionNode(Block([ReturnStatement(call(a, b))]),
          positionalParameters: [a, b], returnType: p.function.returnType));
    }
    if (fn is! FunctionExpression) throw Unsupported('sort by a tear-off');
    final f = fn.function;
    final body = f.body;
    if (body is! ReturnStatement || body.expression == null) {
      if (specFree && !term) return sortedBy(list, f);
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

  /// A sort by a comparator with a body: the comparator run on every pair
  /// of elements, which holds each pair the sort compares, and the result a
  /// permutation of the list, its order unknown.
  /// A val that answers some reordering of a list of [elem]: a sort whose
  /// order nothing here knows.
  String permutation(String elem) {
    final name = 'list_permuted_${closureVals.length}';
    closureVals.add('val $name (s: S.seq $elem) : S.seq $elem\n'
        '  ensures { S.length result = S.length s }\n'
        '  ensures { forall j. 0 <= j < S.length s ->\n'
        '    exists k. 0 <= k < S.length result /\\ S.get result k = S.get s j }\n'
        '  ensures { forall k. 0 <= k < S.length result ->\n'
        '    exists j. 0 <= j < S.length s /\\ S.get result k = S.get s j }\n');
    return name;
  }

  /// `[...xs]..sort(compare)` as the sorted copy, [list] typed [lt].
  String sortedCopy(String list, DartType lt, InstanceInvocation sort) {
    if (term) throw Unsupported('sort in a closure');
    final by = sort.arguments.positional;
    if (by.isNotEmpty) {
      return sorted(list, by.single,
          item: lt is InterfaceType && lt.typeArguments.length == 1 ? lt.typeArguments.single : null);
    }
    if (!specFree || lt is! InterfaceType || lt.typeArguments.length != 1) {
      throw Unsupported('a sort by natural order');
    }
    return '(${permutation(type(lt.typeArguments.single))} $list)';
  }

  /// `list.sort()` or `list.sort(compare)` on a list this code owns.
  String? sortCall(InstanceInvocation e) {
    final args = e.arguments.positional;
    final p = place(e.receiver);
    if (p == null || term || !specFree) return null;
    final lt = typeOf(e.receiver);
    if (lt is! InterfaceType || lt.typeArguments.length != 1) return null;
    final now = args.isEmpty
        ? '(${permutation(type(lt.typeArguments.single))} $p)'
        : sorted(p, args.single, item: lt.typeArguments.single);
    return '($p <- $now)';
  }

  String sortedBy(String list, FunctionNode f) {
    final elem = type(f.positionalParameters[0].type);
    final body = closureBody(f);
    final n = temps++;
    final name = permutation(elem);
    return '(let ss_$n = $list in '
        'for si_$n = 0 to S.length ss_$n - 1 do for sj_$n = 0 to S.length ss_$n - 1 do '
        'let ${varName(f.positionalParameters[0])} = S.get ss_$n si_$n in '
        'let ${varName(f.positionalParameters[1])} = S.get ss_$n sj_$n in '
        'let _ = $body in () done done; $name ss_$n)';
  }

  /// `any` and `where(...).firstOrNull` over a list: a val whose contract
  /// states the closure's body, made for this call.
  /// A tear-off of a function of one argument as the closure that calls it
  /// on a list's element: `list.map(f)` as `list.map((x) => f(x))`.
  /// A receiver read again for each element reads what the tear-off read
  /// once: a variable, this, a constant, or a final field or record field
  /// of one.
  static bool _stable(Expression r) => switch (r) {
        VariableGet() || ThisExpression() || StaticGet() || ConstantExpression() => true,
        InstanceGet(:final receiver, :final interfaceTarget) =>
          interfaceTarget is Field &&
              interfaceTarget.isFinal &&
              interfaceTarget.enclosingClass?.isEnum != true &&
              _stable(receiver),
        RecordNameGet(:final receiver) || RecordIndexGet(:final receiver) => _stable(receiver),
        _ => false,
      };

  FunctionExpression? asLambda(Expression fn, Expression list) {
    final lt = typeOf(list);
    if (lt is! InterfaceType || lt.typeArguments.length != 1) return null;
    final Procedure p;
    final Expression Function(VariableDeclaration) body;
    switch (fn) {
      case StaticTearOff(:final target) ||
            ConstantExpression(constant: StaticTearOffConstant(:final target)):
        p = target;
        body = (v) => StaticInvocation(p, Arguments([VariableGet(v)]));
      case InstanceTearOff(:final receiver, :final name, :final interfaceTarget)
          when _stable(receiver):
        p = interfaceTarget;
        body = (v) => InstanceInvocation(InstanceAccessKind.Instance, receiver,
            name, Arguments([VariableGet(v)]),
            interfaceTarget: p,
            functionType: p.function.computeFunctionType(Nullability.nonNullable));
      default:
        return null;
    }
    final f = p.function;
    if (f.typeParameters.isNotEmpty ||
        f.positionalParameters.isEmpty ||
        f.requiredParameterCount != 1 ||
        f.namedParameters.any((n) => n.isRequired)) {
      return null;
    }
    final v = VariableDeclaration('x_to', type: lt.typeArguments.single, isFinal: true);
    return FunctionExpression(FunctionNode(ReturnStatement(body(v)),
        positionalParameters: [v], returnType: f.returnType));
  }

  String listClosureCall(String op, Expression list, Expression fn) {
    if (term) throw Unsupported('list call in a closure');
    if (fn is! FunctionExpression) {
      fn = asLambda(fn, list) ?? (throw Unsupported('list call on a tear-off ${fn.runtimeType}'));
    }
    final f = fn.function;
    final String x, p;
    try {
      (x, p) = predicate(fn, op);
    } on Unsupported {
      if (!specFree) rethrow;
      return loopCall(op, list, fn);
    }
    final elem = type(f.positionalParameters.single.type);
    final listType = typeOf(list);
    if (listType is InterfaceType &&
        listType.typeArguments.length == 1 &&
        type(listType.typeArguments.single) != elem) {
      throw Unsupported('a closure over a supertype of the elements');
    }
    final (params, args) = captures(f, f.positionalParameters);
    final name = 'list_${ident(op)}_${closureVals.length}';
    final at = (String i) => 'let $x = S.get s $i in $p';
    final String result, post;
    if (op == 'any') {
      result = 'bool';
      post = 'result <-> exists i. 0 <= i < S.length s /\\ (${at('i')})';
    } else if (op == 'every') {
      result = 'bool';
      post = 'result <-> forall i. 0 <= i < S.length s -> (${at('i')})';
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
    final from = isSet(listType) ? '(set_to_list ${collection(list)})' : expr(list);
    return '($name ${[from, ...args].join(' ')})';
  }

  /// `fold` over a list: a loop that runs the closure's body on the value so
  /// far and each element.
  String foldLoop(Expression list, Expression init, FunctionExpression fn,
      DartType acc) {
    final f = fn.function;
    final [a, v] = f.positionalParameters;
    final listType = typeOf(list);
    if (listType is! InterfaceType ||
        listType.typeArguments.length != 1 ||
        type(listType.typeArguments.single) != type(v.type) ||
        type(a.type) != type(acc)) {
      throw Unsupported('a fold over a supertype');
    }
    final body = closureBody(f);
    final n = temps++;
    final s = 'ls_$n', i = 'li_$n', r = 'lr_$n';
    final from = isSet(listType) ? '(set_to_list ${collection(list)})' : expr(list);
    return '(let $s = $from in let ref $r = ${exprAs(init, acc)} in\n'
        '  for $i = 0 to S.length $s - 1 do '
        '$r <- (let ${varName(a)} = $r in let ${varName(v)} = S.get $s $i in $body) '
        'done; $r)';
  }

  /// `whereType<T>()` over a list: the elements that are T, as T.
  String whereType(Expression list, DartType to) {
    final lt = typeOf(list);
    if (lt is! InterfaceType || lt.typeArguments.length != 1) {
      throw Unsupported('whereType of an untyped list');
    }
    final elem = lt.typeArguments.single;
    final from = isSet(lt) ? '(set_to_list ${collection(list)})' : expr(list);
    if (type(elem) == type(to)) return from;
    if (!isObject(elem) || isTop(to) || to.nullability != Nullability.nonNullable) {
      throw Unsupported('whereType from $elem to $to');
    }
    final tag = testTag(to);
    final n = temps++;
    final s = 'ls_$n', i = 'li_$n', r = 'lr_$n';
    final keep = 'if is_$tag v_w then $r <- S.snoc $r (cast_$tag v_w)';
    final step = nullableAt(elem)
        ? 'match S.get $s $i with None -> () | Some v_w -> $keep end'
        : 'let v_w = S.get $s $i in $keep';
    return '(let $s = $from in let ref $r = (S.empty : S.seq ${type(to)}) in\n'
        '  for $i = 0 to S.length $s - 1 do $step done; $r)';
  }

  /// A closure's body as program code, its return the value it gives.
  String closureBody(FunctionNode f) {
    _runsNow(f);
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
    final String body;
    try {
      body = seq([f.body!], end: () {
        if (type(f.returnType) == 'unit') return '()';
        return fallOff(type(f.returnType));
      });
    } finally {
      returnType = savedReturn;
      loopDepth = savedDepth;
      returnBreaks = savedBreaks;
      yielded = savedYielded;
      returnRaise = savedRaise;
    }
    if (body.contains('(return ')) throw Unsupported('return in a loop of a closure');
    return body;
  }

  /// A list call whose closure is no term: a loop that runs the closure's
  /// body on each element, so its obligations are checked where it runs.
  /// Nothing is said of the result past its type.
  /// A collection's forEach: its body run on each element, or each key and
  /// value of a map, in a loop.
  String forEachLoop(InstanceInvocation e, Class owner, String self) {
    final f = (e.arguments.positional.single as FunctionExpression).function;
    final params = f.positionalParameters;
    final n = temps++;
    final String from;
    final String bind;
    if (_isCore(owner, 'Map') && params.length == 2) {
      from = '(map_entries $self)';
      bind = 'let (${varName(params[0])}, ${varName(params[1])}) = S.get fs_$n fi_$n in';
    } else if (params.length == 1) {
      from = isSet(typeOf(e.receiver)) ? '(set_to_list $self)' : self;
      bind = 'let ${varName(params[0])} = S.get fs_$n fi_$n in';
    } else {
      throw Unsupported('forEach of another shape');
    }
    final saved = returnBreaks;
    final b = returnBreaks = labelsMade++;
    loopDepth++;
    final body = seq([f.body!], end: () => '()');
    loopDepth--;
    returnBreaks = saved;
    return '(let fs_$n = $from in for fi_$n = 0 to S.length fs_$n - 1 do '
        '$bind try begin $body end with Break_$b -> () end done)';
  }

  /// A map's update: the closure's value of the one held, else ifAbsent's,
  /// else a throw.
  String mapUpdate(InstanceInvocation e, String self) {
    final args = e.arguments.positional;
    String term(Expression fn, int arity) {
      final f = (fn as FunctionExpression).function;
      final body = f.body;
      if (f.positionalParameters.length != arity ||
          body is! ReturnStatement ||
          body.expression == null) {
        throw Unsupported('update of a closure with a body');
      }
      return exprAs(body.expression!, (typeOf(e.receiver) as InterfaceType).typeArguments[1]);
    }
    final p = place(e.receiver);
    if (p == null) throw Unsupported('change to a collection not owned');
    final mapType = typeOf(e.receiver) as InterfaceType;
    final f = (args[1] as FunctionExpression).function;
    final absent = e.arguments.named.where((a) => a.name == 'ifAbsent').firstOrNull;
    if (e.arguments.named.length != (absent == null ? 0 : 1)) {
      throw Unsupported('update with other arguments');
    }
    final n = temps++;
    return '(let uk_$n = ${exprAs(args[0], mapType.typeArguments[0])} in '
        'let uv_$n = match map_get $self uk_$n with '
        'Some v_ -> (let ${varName(f.positionalParameters.single)} = v_ in ${term(args[1], 1)}) '
        '| None -> ${absent == null ? '(raise DartThrow)' : term(absent.value, 0)} end in '
        'begin $p <- map_set $p uk_$n uv_$n; uv_$n end)';
  }

  String loopCall(String op, Expression list, FunctionExpression fn) {
    final f = fn.function;
    final v = f.positionalParameters.single;
    final elem = type(v.type);
    final listType = typeOf(list);
    if (listType is! InterfaceType ||
        listType.typeArguments.length != 1 ||
        type(listType.typeArguments.single) != elem) {
      throw Unsupported('a closure over a supertype of the elements');
    }
    final body = closureBody(f);
    final n = temps++;
    final s = 'ls_$n', i = 'li_$n', r = 'lr_$n';
    final at = '(let ${varName(v)} = S.get $s $i in $body)';
    final (String init, String step) = switch (op) {
      'any' => ('false', 'if not $r then $r <- $at'),
      'every' => ('true', 'if $r then $r <- $at'),
      'map' => (
          '(S.empty : S.seq ${type(f.returnType)})',
          '$r <- S.snoc $r $at'
        ),
      'where' => (
          '(S.empty : S.seq $elem)',
          'if $at then $r <- S.snoc $r (S.get $s $i)'
        ),
      'where_not' => (
          '(S.empty : S.seq $elem)',
          'if not $at then $r <- S.snoc $r (S.get $s $i)'
        ),
      'indexWhere' => (
          '(0xffffffffffffffff:B.t)',
          'if B.eq $r (0xffffffffffffffff:B.t) then if $at then $r <- B.of_int $i'
        ),
      'first_where' => (
          '(None : option $elem)',
          'match $r with None -> if $at then $r <- Some (S.get $s $i) | Some _ -> () end'
        ),
      'last_where' => ('(None : option $elem)', 'if $at then $r <- Some (S.get $s $i)'),
      // A second match throws as it is found.
      'single_where' => (
          '(None : option $elem)',
          'if $at then match $r with None -> $r <- Some (S.get $s $i) | Some _ -> raise DartThrow end'
        ),
      'expand' => (
          '(S.empty : ${type(f.returnType)})',
          '$r <- S.(++) $r $at'
        ),
      'take_while' => (
          '(S.empty : S.seq $elem)',
          'if S.length $r = $i then if $at then $r <- S.snoc $r (S.get $s $i)'
        ),
      'skip_while' => (
          '(S.empty : S.seq $elem)',
          'if S.length $r > 0 || not $at then $r <- S.snoc $r (S.get $s $i)'
        ),
      _ => throw Unsupported('$op over a closure that is no term'),
    };
    final from = isSet(listType) ? '(set_to_list ${collection(list)})' : expr(list);
    return '(let $s = $from in let ref $r = $init in\n'
        '  for $i = 0 to S.length $s - 1 do $step done; $r)';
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

  /// With no contract, bounds a loop might keep, each proposed for the check
  /// to prove or drop: each int local its condition reads and its body
  /// changes stays at least 0 and at most the length of each list or string
  /// the loop indexes. A local the loop leaves alone needs none, since the
  /// proof keeps what held of it before. The check keeps only the bounds that
  /// prove where the loop starts and at each step, so a wrong guess costs a
  /// run, never soundness.
  String candidates(Statement loop, {required Expression? condition}) {
    if (condition == null) return '';
    final declared = _Declared();
    loop.accept(declared);
    final read = _IntsRead();
    condition.accept(read);
    final written = _SetsIn();
    loop.accept(written);
    final lengths = _Indexed();
    loop.accept(lengths);
    condition.accept(lengths);
    String? logic(Expression e) {
      final wasTerm = term;
      term = true;
      try {
        return expr(e);
      } on Unsupported {
        return null;
      } finally {
        term = wasTerm;
      }
    }
    final sizes = <String>{
      for (final l in lengths.receivers)
        if (!(l is VariableGet && declared.variables.contains(l.variable)))
          if (logic(l) case final t?) _isString(typeOf(l)) ? "B.t'int (str_length $t)" : 'S.length $t',
    };
    final out = StringBuffer();
    for (final v in read.variables) {
      if (declared.variables.contains(v) || !written.variables.contains(v)) continue;
      final x = "B.t'int ${varName(v)}";
      out.writeln('    invariant { [@candidate] 0 <= $x }');
      for (final size in sizes) {
        out.writeln('    invariant { [@candidate] $x <= $size }');
      }
    }
    return out.toString();
  }

  bool _isString(DartType t) => t is InterfaceType && _isCore(t.classNode, 'String');

  /// `(m[k] ??= []).add(x)`, or with a set: x added to k's entry, made
  /// empty where there is none.
  String? entryAdd(InstanceInvocation e) {
    final entry = _entryAdd(e);
    if (entry == null) return null;
    final p = place(entry.map);
    if (p == null || term) throw Unsupported('change to a collection not owned');
    final k = 'key_${temps++}';
    if (e.name.text == '[]=') {
      // As Dart runs it: the empty entry made, then the index and the value.
      final [i, x] = e.arguments.positional;
      return '(let $k = ${expr(entry.key)} in '
          '$p <- (match map_get $p $k with None -> map_set $p $k (map_empty ()) | Some _ -> $p end); '
          'let i_ = ${expr(i)} in let x_ = ${expr(x)} in '
          '$p <- map_set $p $k (match map_get $p $k with None -> map_set (map_empty ()) i_ x_ '
          '| Some m_ -> map_set m_ i_ x_ end))';
    }
    final x = expr(e.arguments.positional.single);
    final isSet = _isCollection(e.interfaceTarget.enclosingClass!, 'Set');
    final held = '(match map_get $p $k with None -> '
        '${isSet ? 'set_empty ()' : 'S.empty'} | Some l_ -> l_ end)';
    final add = isSet
        ? '(let (r_, s_) = set_add $held $x in begin $p <- map_set $p $k s_; r_ end)'
        : '($p <- map_set $p $k (S.snoc $held $x))';
    return '(let $k = ${expr(entry.key)} in $add)';
  }

  /// `m.putIfAbsent(k, () => []).add(x)`: x appended to k's list.
  String putIfAbsentAdd(InstanceInvocation e) {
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
}

extension Loops on Translator {
  /// A switch over a String, an int or a bool: its cases tested in order, each by equality
  /// with its constants, the default (or what follows the switch) last.
  String constantSwitch(SwitchStatement s, InterfaceType on,
      List<Statement> rest, String Function() end) {
    final v = 'sw_${temps++}';
    final nullable = on.nullability == Nullability.nullable;
    String test(Expression e) {
      final x = e;
      if (x is! ConstantExpression) throw Unsupported('case ${x.runtimeType}');
      final c = x.constant;
      if (c is NullConstant) return '(is_none $v)';
      final String Function(String) eq = switch (c) {
        StringConstant() => (x) => '(eq_str $x ${constant(c)})',
        IntConstant() => (x) => '(B.eq $x ${constant(c)})',
        BoolConstant(:final value) => (x) => value ? x : '(not $x)',
        _ => throw Unsupported('case ${c.runtimeType}'),
      };
      // A constant's `==` over an object: true of one of its own kind
      // alone.
      String of(String x) => isTop(on)
          ? '(is_${testTag(typeOf(e))} $x && ${eq('(as_${objTag(typeOf(e))} $x)')})'
          : eq(x);
      return nullable
          ? '(match $v with None -> false | Some s_ -> ${of('s_')} end)'
          : of(v);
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
    final kept = loopFacts(n, specFree ? lengthsKept(loop, n) + selfBounds() : '');
    final invariant = (spec['loop $method $n'] ?? '') + kept;
    final x = varName(first);
    final lt = typeOf(list);
    final s = isSet(lt)
        ? '(set_to_list ${collection(list)})'
        : lt is InterfaceType && (!lt.classNode.enclosingLibrary.importUri.isScheme('dart') || (specFree && _opaque(lt.classNode)))
            ? specFree
                // A class's own iterable, or a handle (a queue): elements nothing is known of.
                ? '(let _ = ${expr(list)} in any (S.seq ${type(first.type)}))'
                : throw Unsupported('a for loop over a class')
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

  /// `List.of`, `Map.from`, `Set.unmodifiable` and the like: a copy of a
  /// value is itself; a set's elements in some order, a list's as a set.
  /// Null where [t] is no such copy.
  String? sdkCopy(StaticInvocation e, Procedure t) {
    final copied = t.enclosingClass;
    if (copied == null ||
        !const {'List', 'Map', 'LinkedHashMap', 'Set', 'LinkedHashSet'}.contains(copied.name) ||
        !{'dart:core', 'dart:collection'}.contains(copied.enclosingLibrary.importUri.toString()) ||
        !const {'of', 'from', 'unmodifiable'}.contains(t.name.text) ||
        e.arguments.named.isNotEmpty) {
      return null;
    }
    final x = e.arguments.positional.single;
    final toSet = copied.name.endsWith('Set');
    final fromSet = isSet(typeOf(x));
    if (toSet && !fromSet) return '(set_add_seq (set_empty ()) ${expr(x)})';
    if (!toSet && fromSet && _isList(copied)) return '(set_to_list ${expr(x)})';
    final listed = InterfaceType(env.coreTypes.listClass, Nullability.nonNullable, e.arguments.types);
    if ((_isList(copied) && specFree && !term ? handleAsList(x, typeOf(x), listed) : null) case final h?) return h;
    if (_isList(copied) && !toSet) return listAs(x, e.arguments.types.single);
    if (!sameArgs(typeOf(x), e.arguments.types)) {
      // `from` casts each element, a throw where one is not of its type: a
      // new collection, or that throw.
      if (!specFree || term || t.name.text != 'from') throw Unsupported('a collection copied at another type');
      final ct = env.coreTypes;
      final kind = copied.name.endsWith('Map') ? ct.mapClass : ct.setClass;
      return '(let _ = ${expr(x)} in if any bool then raise DartThrow else '
          'any ${type(InterfaceType(kind, Nullability.nonNullable, e.arguments.types))})';
    }
    return expr(x);
  }
}
