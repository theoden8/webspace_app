// Calls of dart: libraries the translation knows by name: static
// functions and factories, and the constructors of core values. Part of
// that library, so its private names are shared.
part of 'kernel2why.dart';

/// An extension type over a value that is never null: one whose declaration
/// does not say it implements Object is potentially nullable to Dart, yet no
/// value of it is null.
bool _neverNull(DartType t) =>
    t is ExtensionType &&
    t.nullability != Nullability.nullable &&
    t.extensionTypeDeclaration.declaredRepresentationType.nullability == Nullability.nonNullable;

extension Core on Translator {
  /// Where a collection operation on [receiver] writes its result back: a
  /// field of the class or a local `let ref`, else null.
  String? place(Expression receiver) {
    if (receiver is InstanceGet &&
        receiver.receiver is ThisExpression &&
        receiver.interfaceTarget is Field &&
        receiver.interfaceTarget.enclosingClass == target) {
      return 'self.${fieldName(receiver.interfaceTarget as Field)}';
    }
    if (receiver is VariableGet && mutable.contains(receiver.variable) && !nullableAt(receiver.variable.type)) {
      return varName(receiver.variable);
    }
    if (receiver is StaticGet) return staticCell(receiver.target, place: true);
    return null;
  }

  /// A variable declared nullable, promoted to the collection it holds: its
  /// option's place.
  String? heldPlace(Expression receiver) =>
      receiver is VariableGet && mutable.contains(receiver.variable) && nullableAt(receiver.variable.type)
          ? varName(receiver.variable)
          : null;

  /// A yield of a sync* body: its value, or each of an iterable's, added to
  /// what the body has yielded.
  String yieldTo(YieldStatement s) {
    final elem = (returnType as InterfaceType).typeArguments.single;
    if (!s.isYieldStar) return '($yielded <- S.snoc $yielded ${exprAs(s.expression, elem)})';
    final it = typeOf(s.expression);
    if (it is! InterfaceType ||
        it.typeArguments.length != 1 ||
        type(it.typeArguments.single) != type(elem)) {
      throw Unsupported('yield* of another element type');
    }
    final from = isSet(it) ? '(set_to_list ${collection(s.expression)})' : expr(s.expression);
    return '($yielded <- S.(++) $yielded $from)';
  }

  /// remove and removeRange of a list the method holds, and the iterable
  /// calls run as loops: expand, takeWhile, skipWhile, firstWhere and a
  /// cast that changes nothing.
  String? listChange(InstanceInvocation e) {
    final args = e.arguments.positional;
    final String Function(String) change;
    FunctionExpression closure(Expression fn) =>
        fn is FunctionExpression
            ? fn
            : asLambda(fn, e.receiver) ??
                (throw Unsupported('list call on a tear-off ${fn.runtimeType}'));
    switch (e.name.text) {
      case 'cast' when args.isEmpty && type(typeOf(e)) == type(typeOf(e.receiver)):
        return expr(e.receiver);
      case 'expand' when args.length == 1:
        final fn = closure(args.single);
        if (!type(fn.function.returnType).startsWith('(S.seq')) {
          throw Unsupported('expand into another kind of iterable');
        }
        return loopCall('expand', e.receiver, fn);
      case 'takeWhile' when args.length == 1:
        return loopCall('take_while', e.receiver, closure(args.single));
      case 'skipWhile' when args.length == 1:
        return loopCall('skip_while', e.receiver, closure(args.single));
      case 'firstWhere' || 'lastWhere' || 'singleWhere' when args.length == 1 && e.arguments.named.length <= 1:
        final orElse = e.arguments.named.firstOrNull;
        final String none;
        if (orElse == null) {
          none = '(raise DartThrow)';
        } else if (orElse.name == 'orElse' && orElse.value is FunctionExpression) {
          none = closureBody((orElse.value as FunctionExpression).function);
        } else {
          throw Unsupported('${e.name.text} with another argument');
        }
        final op = switch (e.name.text) {
          'firstWhere' => 'first_where',
          'lastWhere' => 'last_where',
          _ => 'single_where',
        };
        return '(match ${loopCall(op, e.receiver, closure(args.single))} '
            'with Some v_fw -> v_fw | None -> $none end)';
      case 'remove' when args.length == 1:
        final x = exprAs(args.single,
            (typeOf(e.receiver) as InterfaceType).typeArguments.single);
        final n = temps++;
        final set = assignTo(e.receiver,
            (cur) => '(let (r_, s_) = list_remove $cur $x in begin rr_$n <- r_; s_ end)');
        if (set == null) throw Unsupported('change to a collection not owned');
        return '(let ref rr_$n = false in begin $set; rr_$n end)';
      case 'removeAt' when args.length == 1:
        // The element at the index, a RangeError outside the list, and the
        // list one shorter.
        final n = temps++;
        final set = assignTo(e.receiver, (cur) => '(let v_ = list_get $cur ri_$n in begin rv_$n <- Some v_; '
            'list_remove_range $cur ri_$n (B.add ri_$n ${bv(1)}) end)');
        if (set == null) throw Unsupported('change to a collection not owned');
        return '(let ri_$n = ${expr(args.single)} in let ref rv_$n = None in begin $set; unwrap rv_$n end)';
      // setAll: the elements from the index on replaced by the source's, a
      // RangeError where they do not fit.
      case 'setAll' when args.length == 2 && type(typeOf(args[1])) == type(typeOf(e.receiver)):
        final i = expr(args[0]), src = expr(args[1]);
        change = (cur) => '(let ii_ = B.to_int $i in let s_ = $src in '
            'if ii_ < 0 || ii_ + S.length s_ > S.length $cur then raise DartThrow else '
            'S.(++) (S.(++) $cur[0 .. ii_] s_) $cur[ii_ + S.length s_ .. S.length $cur])';
      case 'removeRange' when args.length == 2:
        final a = expr(args[0]), b = expr(args[1]);
        change = (cur) => '(list_remove_range $cur $a $b)';
      default:
        return null;
    }
    final set = assignTo(e.receiver, change);
    if (set == null) throw Unsupported('change to a collection not owned');
    return '($set)';
  }

  /// A static getter, read as an unknown value it may throw instead of.
  String staticGetter(Procedure t) {
    if (term) throw Unsupported('a static getter read in a closure');
    final name = ident(
        'sg_${t.enclosingClass?.name ?? ''}_${t.name.text}'.toLowerCase());
    foreignMethods[name] = 'val constant $name : ${type(t.function.returnType)}';
    return '(if any bool then raise DartThrow else $name)';
  }

  /// A static collection the program changes in place, as a cell the
  /// program holds: its value unknown at entry.
  String? staticCell(Member t, {bool place = false}) {
    if (!specFree ||
        t is! Field ||
        !t.isStatic && t.enclosingClass != null ||
        !t.isFinal ||
        t.isLate ||
        !isCollection(t.type)) {
      return null;
    }
    final name = ident(
        'sc_${t.enclosingClass?.name ?? ''}_${t.name.text}'.toLowerCase());
    foreignMethods[name] = 'type ${name}_cell = { mutable ${name}_v : ${type(t.type)} }\n'
        '  val $name : ${name}_cell';
    // A change in place reads it first: one whose initializer may throw
    // is not taken.
    if (place) return firstRead(t, '') == '' ? '$name.${name}_v' : null;
    return firstRead(t, '$name.${name}_v');
  }

  /// The end of a non-void body the translation reaches: null where the
  /// result is nullable, as Dart returns; elsewhere Dart's flow analysis
  /// says it is unreachable, so it is a throw, never a proof of it.
  String fallOff(String ret) {
    if (!specFree) throw Unsupported('falls off the end of a non-void method');
    return ret.startsWith('option') || ret.startsWith('(option') ? 'None' : '(raise DartThrow)';
  }

  /// Whether the static collection [f] is only read anywhere in the
  /// program, so its value never moves.
  bool onlyRead(Field f) => _onlyRead[f] ??= _readsOf(f, _OnlyRead(f));

  /// Whether no code of the program assigns static [f], so it names the
  /// one object its initializer made.
  bool neverSet(Field f) => _neverSet[f] ??= _readsOf(f, _OnlyRead(f, setsOnly: true));

  bool _readsOf(Field f, _OnlyRead v) => () {
        for (final l in f.enclosingLibrary.enclosingComponent!.libraries) {
          if (l.importUri.isScheme('dart')) continue;
          l.accept(v);
          if (v.changed) return false;
        }
        return true;
      }();

  /// A `double`, or a `num`, which is held as one: an int it holds is
  /// read through `dbl_of_int`, so what is known of it is less, never more.
  bool isDouble(DartType t) =>
      t is InterfaceType &&
      (_isCore(t.classNode, 'double') || _isCore(t.classNode, 'num')) &&
      t.nullability == Nullability.nonNullable;

  /// A double's getters that read its kind.
  String? doubleGet(String name, String r) => switch (name) {
        'isNaN' => '(dbl_is_nan $r)',
        'isInfinite' => '(dbl_is_infinite $r)',
        'isNegative' => '(dbl_is_negative $r)',
        'isFinite' => '(not (dbl_is_nan $r || dbl_is_infinite $r))',
        _ => null,
      };

  /// A call on a double, or an int's that makes one: arithmetic and
  /// comparison never throw, a rounding to an int throws on NaN and the
  /// infinities.
  /// A hash of package:crypto's (`sha256.convert`) or pointycastle's
  /// (`SHA3Digest(256).process`), as the digest of its size, or null.
  String? digestCall(InstanceInvocation e) {
    final r = e.receiver;
    if (typeOf(r) case InterfaceType(classNode: final c) when e.name.text == 'convert' && _isHmac(c)) {
      return '(hmac_mac ${expr(r)} ${expr(e.arguments.positional.single)})';
    }
    final bits = switch ((e.name.text, r)) {
      ('convert', StaticGet(:final target))
          when '${target.enclosingLibrary.importUri}'.startsWith('package:crypto/') =>
        const {'sha1': 160, 'sha224': 224, 'sha256': 256, 'sha384': 384, 'sha512': 512, 'md5': 128}[
            target.name.text],
      ('convert', ConstantExpression(constant: InstanceConstant(:final classNode)))
          when '${classNode.enclosingLibrary.importUri}'.startsWith('package:crypto/') =>
        const {'Sha1': 160, 'Sha224': 224, 'Sha256': 256, 'Sha384': 384, 'Sha512': 512, 'MD5': 128}[
            classNode.name.replaceFirst('_', '')],
      ('process', ConstructorInvocation(:final target, :final arguments))
          when '${target.enclosingLibrary.importUri}'.startsWith('package:pointycastle/') =>
        switch ((target.enclosingClass.name, arguments.positional)) {
          ('SHA3Digest', [IntLiteral(:final value)]) when const {224, 256, 384, 512}.contains(value) =>
            value,
          ('SHA256Digest', []) => 256,
          ('SHA512Digest', []) => 512,
          _ => null,
        },
      _ => null,
    };
    if (bits == null || e.arguments.positional.length != 1) return null;
    return '(digest $bits ${expr(e.arguments.positional.single)})';
  }

  /// `Hmac(hash, key)` of package:crypto, a hash it knows the size of.
  String? hmacNew(ConstructorInvocation e) {
    if (!_isHmac(e.target.enclosingClass)) return null;
    final [h, key] = e.arguments.positional;
    final bits = switch (h) {
      StaticGet(:final target) => _hashBits[target.name.text],
      ConstantExpression(constant: InstanceConstant(:final classNode)) =>
        _hashBits[classNode.name.replaceFirst('_', '').toLowerCase()],
      _ => null,
    };
    if (bits == null) throw Unsupported('an HMAC of an unknown hash');
    return '{ hmac_bits = $bits; hmac_key = ${expr(key)} }';
  }

  /// A `num` that is an int: `min` or `max` of ints, which the
  /// translation holds as one.
  bool _numIsInt(Expression a) =>
      a is StaticInvocation &&
      '${a.target.enclosingLibrary.importUri}' == 'dart:math' &&
      (a.target.name.text == 'min' || a.target.name.text == 'max') &&
      a.arguments.positional.every((x) => _isInt(typeOf(x)));

  /// `s.replaceAllMapped(p, f)`: [f] run on each match of `p` in `s`, in
  /// order, the string it makes unknown.
  String? replaceMapped(InstanceInvocation e, Class owner) {
    if (!specFree || term || !_isCore(owner, 'String') || e.name.text != 'replaceAllMapped') return null;
    final [pattern, f] = e.arguments.positional;
    if (f is! FunctionExpression || f.function.positionalParameters.length != 1) return null;
    final r = typeOf(pattern);
    final String all;
    if (r is InterfaceType && _isCore(r.classNode, 'RegExp')) {
      all = 're_all_matches';
    } else if (r is InterfaceType && _isCore(r.classNode, 'String')) {
      all = 'str_all_matches';
    } else {
      return null;
    }
    final n = temps++;
    final v = f.function.positionalParameters.single;
    final s = expr(e.receiver);
    final p = expr(pattern);
    return '(let rs_$n = $s in let rm_$n = $all $p rs_$n in '
        'for ri_$n = 0 to S.length rm_$n - 1 do '
        'let ${varName(v)} = S.get rm_$n ri_$n in let _ = ${closureBody(f.function)} in () done; '
        'any ${type(typeOf(e))})';
  }

  /// A call on dart:convert's `utf8` or `base64`, or null. A decode of
  /// malformed input throws.
  String? codecCall(InstanceInvocation e, Class owner) {
    if (digestCall(e) case final d?) return d;
    if (replaceMapped(e, owner) case final d?) return d;
    // A line splitter's lines; an HTML escape's text, which never throws.
    if (specFree &&
        e.name.text == 'convert' &&
        e.arguments.positional.length == 1 &&
        '${owner.enclosingLibrary.importUri}' == 'dart:convert') {
      final x = expr(e.arguments.positional.single);
      // A constant converter runs nothing to be read.
      final r = switch (e.receiver) {
        ConstantExpression() => '()',
        StaticGet(:final Field target) when target.isConst => '()',
        final o => expr(o),
      };
      switch (owner.name) {
        case 'LineSplitter':
          return '(let _ = $r in str_lines $x)';
        case 'HtmlEscape':
          return '(let _ = $r in let _ = $x in any dstring)';
      }
    }
    if (_isCore(owner, 'Pattern') && e.name.text == 'allMatches' && e.arguments.positional.length == 1) {
      // A pattern's matches, by what the pattern is.
      final r = typeOf(e.receiver);
      final s = expr(e.arguments.positional.single);
      if (r is InterfaceType && _isCore(r.classNode, 'String')) {
        return '(str_all_matches ${expr(e.receiver)} $s)';
      }
      if (r is InterfaceType && _isCore(r.classNode, 'RegExp')) {
        return '(re_all_matches ${expr(e.receiver)} $s)';
      }
      return null;
    }
    if (typeOf(e.receiver) case InterfaceType(classNode: final c)) owner = c;
    // `allowMalformed: true` reads what it cannot decode as U+FFFD.
    final lenient = switch (e.arguments.named) {
      [] => false,
      [NamedExpression(name: 'allowMalformed', value: BoolLiteral(value: true))] => true,
      _ => null,
    };
    if (owner.enclosingLibrary.importUri.toString() != 'dart:convert' ||
        e.arguments.positional.length != 1 ||
        lenient == null) {
      return null;
    }
    final codec = switch (owner.name) {
      'Utf8Codec' || 'Utf8Encoder' || 'Utf8Decoder' => 'utf8',
      'Base64Codec' || 'Base64Encoder' || 'Base64Decoder' => 'base64',
      // ASCII is UTF-8 where it does not throw, on a character or byte past
      // 127.
      'AsciiCodec' || 'AsciiEncoder' || 'AsciiDecoder' => 'ascii',
      _ => null,
    };
    if (codec == null || lenient && codec != 'utf8') return null;
    final x = expr(e.arguments.positional.single);
    if (lenient) return '(utf8_decode $x)';
    final decodes = e.name.text == 'decode' || owner.name.endsWith('Decoder');
    if (codec == 'ascii') {
      if (term) throw Unsupported('an ASCII codec in a closure');
      return '(let dc_ = $x in if any bool then raise DartThrow else utf8_${decodes ? 'de' : 'en'}code dc_)';
    }
    if (!decodes) return '(${codec}_encode $x)';
    if (term) throw Unsupported('a decode in a closure');
    return '(let dc_ = $x in if any bool then raise DartThrow else ${codec}_decode dc_)';
  }

  /// A call on a `ByteData` view or a `BytesBuilder`, or null.
  String? bytesCall(InstanceInvocation e) {
    final op = e.name.text;
    final args = e.arguments.positional;
    final width = {'Uint8': 1, 'Int8': 1, 'Uint16': 2, 'Int16': 2, 'Uint32': 4, 'Int32': 4,
        'Uint64': 8, 'Int64': 8};
    if (op.startsWith('get') ? width[op.substring(3)] : null case final n?) {
      return '(byte_data_int ${expr(e.receiver)} ${expr(args.first)} $n ${op.startsWith('getU')})';
    }
    // A write through a view of a list the method holds: its bytes stay as
    // many, and stay bytes.
    if (op.startsWith('set') ? width[op.substring(3)] : null case final n?) {
      final p = switch (_viewedBy(e.receiver)) { final list? => place(list), _ => null };
      if (p == null || term) throw Unsupported('change to a collection not owned');
      if (args.length > 2 && args[2] is! ConstantExpression && args[2] is! StaticGet) {
        throw Unsupported('an endianness not constant');
      }
      return '($p <- byte_data_set $p ${expr(args[0])} $n ${expr(args[1])})';
    }
    final self = expr(e.receiver);
    String change(String to) {
      final p = place(e.receiver);
      if (p == null || term) throw Unsupported('change to a collection not owned');
      return to.replaceAll(r'$p', p);
    }
    return switch (op) {
      'addByte' => change('(\$p <- S.snoc \$p (B.bw_and ${expr(args.single)} (B.of_int 255)))'),
      'add' => change('(\$p <- S.(++) \$p (bytes_of ${expr(args.single)}))'),
      'clear' => change('(\$p <- (S.empty : S.seq B.t))'),
      'takeBytes' => change('(let tb_ = \$p in begin \$p <- (S.empty : S.seq B.t); tb_ end)'),
      'toBytes' => self,
      'toString' => '(hex_of $self)',
      _ => null,
    };
  }

  String? doubleCall(InstanceInvocation e) {
    final op = e.name.text;
    final args = e.arguments.positional;
    final from = typeOf(e.receiver);
    if (_isInt(from)) {
      if (op == 'toDouble' && args.isEmpty) return '(dbl_of_int ${expr(e.receiver)})';
      if (op == '/' && args.length == 1 && _isInt(typeOf(args.single))) {
        return '(dbl_div (dbl_of_int ${expr(e.receiver)}) (dbl_of_int ${expr(args.single)}))';
      }
      if (args.length != 1 || !isDouble(typeOf(args.single)) || _numIsInt(args.single)) {
        return null;
      }
    } else if (!isDouble(from)) {
      return null;
    }
    String dbl(Expression x) {
      final t = typeOf(x);
      if (_isInt(t) || _numIsInt(x)) return '(dbl_of_int ${expr(x)})';
      if (isDouble(t)) return expr(x);
      throw Unsupported('a double with a num');
    }
    final r = dbl(e.receiver);
    String rounded(String fn, String of) {
      if (term) throw Unsupported('rounding in a closure');
      final n = temps++;
      return '(let d_$n = $of in if dbl_is_nan d_$n || dbl_is_infinite d_$n '
          'then raise DartThrow else $fn d_$n)';
    }
    const binary = {
      '+': 'dbl_add', '-': 'dbl_sub', '*': 'dbl_mul', '/': 'dbl_div', '%': 'dbl_mod',
      '<': 'dbl_lt', '<=': 'dbl_le', '>': 'dbl_gt', '>=': 'dbl_ge',
      'compareTo': 'dbl_compare',
    };
    if (binary[op] case final fn? when args.length == 1) return '($fn $r ${dbl(args.single)})';
    if (op == '~/' && args.length == 1) {
      return rounded('dbl_truncate', '(dbl_div $r ${dbl(args.single)})');
    }
    if (args.isNotEmpty) {
      // clamp: an ArgumentError where the bounds compare out of order, else
      // some double (NaN compares above every bound).
      if (op == 'clamp' && args.length == 2 && specFree && !term) {
        final n = temps++;
        return '(let _ = $r in let lo_$n = ${dbl(args[0])} in let hi_$n = ${dbl(args[1])} in '
            'if B.sgt (dbl_compare lo_$n hi_$n) B.zeros then raise DartThrow else any ddouble)';
      }
      if (op == 'toStringAsFixed' && args.length == 1) {
        return '(dbl_show_fixed $r ${expr(args.single)})';
      }
      return null;
    }
    return switch (op) {
      'unary-' => '(dbl_neg $r)',
      'abs' => '(dbl_abs $r)',
      'toString' => '(dbl_show $r)',
      'toDouble' => r,
      'round' || 'floor' || 'ceil' || 'truncate' || 'toInt' =>
        rounded('dbl_${op == 'toInt' ? 'truncate' : op}', r),
      _ => null,
    };
  }

  /// A getter of an int: its parity and sign.
  String? intGet(String name, String r) {
    final odd = '(B.eq (B.bw_and $r (0x1:B.t)) (0x1:B.t))';
    return switch (name) {
      'isOdd' => odd,
      'isEven' => '(not $odd)',
      'isNegative' => '(B.slt $r B.zeros)',
      _ => null,
    };
  }

  /// A record where a nullable one of another shape is asked for: made as
  /// that shape, then `Some`.
  String? someRecord(Expression e, {required DartType from, required DartType to}) {
    if (from is! RecordType || to is! RecordType) return null;
    if (from.nullability != Nullability.nonNullable || to.nullability != Nullability.nullable) return null;
    final inner = to.withDeclaredNullability(Nullability.nonNullable);
    if (recordType(from) == recordType(inner)) return null;
    return '(Some ${exprAs(e, inner)})';
  }

  /// An int's compareTo: -1, 0 or 1, in terms a contract may read too.
  String intCompare(String a, String b) => '(let ca_ = $a in let cb_ = $b in '
      'if B.slt ca_ cb_ then ${bv(-1)} else if B.sle ca_ cb_ then ${bv(0)} else ${bv(1)})';

  /// A static call of a dart: library function or factory.
  String coreStatic(StaticInvocation e, Procedure t) {
    final lib = t.enclosingLibrary.importUri.toString();
    final at = '$lib::${t.enclosingClass?.name ?? ''}.${t.name.text}';
    final pos = e.arguments.positional;
    switch (at) {
      // Iterable.generate(n): 0 to n - 1, a RangeError for a negative n.
      case 'dart:core::Iterable.generate' when specFree && pos.length == 1:
        final n = temps++;
        return '(let gn_$n = ${expr(pos.single)} in if B.slt gn_$n B.zeros '
            "then raise DartThrow else let ref gs_$n = S.empty in for i_ = 0 to B.to_uint gn_$n - 1 do "
            'gs_$n <- S.snoc gs_$n (B.of_int i_) done; gs_$n)';
      case 'dart:async::Timer.' || 'dart:async::Timer.periodic' || 'dart:async::Future.delayed' ||
              'dart:async::Future.value' || 'dart:async::Future.microtask'
          when specFree && !term:
        return later([...pos, for (final n in e.arguments.named) n.value], answer: typeOf(e));
      case 'dart:math::.min' || 'dart:math::.max'
          when _isInt(e.arguments.types.single) ||
              pos.every((a) => _isInt(typeOf(a))):
        // Held as an int even where asked for as a num (`_numIsInt`).
        return '(int_${t.name.text} ${pos.map(expr).join(' ')})';
      case 'dart:math::.min' || 'dart:math::.max'
          when pos.every((a) => isDouble(typeOf(a)) || _isInt(typeOf(a))):
        String d(Expression a) => _isInt(typeOf(a)) || _numIsInt(a) ? '(dbl_of_int ${expr(a)})' : expr(a);
        return '(dbl_${t.name.text} ${pos.map(d).join(' ')})';
      case 'dart:core::.EnumName|get#name':
        // An enum's own: the name each of its values is declared with.
        if (typeOf(pos.single) case InterfaceType(:final classNode, nullability: Nullability.nonNullable)
            when classNode.isEnum && specFree) {
          final arms = [
            for (final el in classNode.fields.where((x) => x.isEnumElement))
              '| ${enumCtor(classNode, el.name.text)} -> ${stringLit(el.name.text)}',
          ];
          return '(match ${expr(pos.single)} with ${arms.join(' ')} end)';
        }
        return '(show ${expr(pos.single)})';
      case 'dart:core::RegExp.escape' when pos.length == 1:
        return '(regexp_escape ${expr(pos.single)})';
      case 'dart:core::.EnumByName|asNameMap' when specFree && !term && pos.length == 1:
        // The values by name: some map of the enum's values.
        return '(let _ = ${expr(pos.single)} in any ${type(typeOf(e))})';
      case 'dart:core::.EnumByName|byName' when specFree && !term && pos.length == 2:
        return '(let _ = ${expr(pos[0])} in let _ = ${expr(pos[1])} in '
            'if any bool then raise DartThrow else any ${type(typeOf(e))})';
      case 'dart:core::.identityHashCode' when specFree && !term && pos.length == 1:
        return '(let _ = ${expr(pos.single)} in any B.t)';
      case 'dart:convert::.base64Encode' when pos.length == 1:
        return '(base64_encode ${expr(pos.single)})';
      case 'dart:convert::.base64Decode' when pos.length == 1 && !term:
        return '(let dc_ = ${expr(pos.single)} in if any bool then raise DartThrow else base64_decode dc_)';
      case 'dart:core::.identical' when specFree && pos.length == 2:
        return '(let _ = ${expr(pos[0])} in let _ = ${expr(pos[1])} in any bool)';
      case 'dart:core::int.tryParse' when pos.length == 1 &&
          e.arguments.named.length == 1 &&
          e.arguments.named.single.name == 'radix':
        return '(int_try_parse_radix ${expr(pos.single)} '
            '${expr(e.arguments.named.single.value)})';
      case 'dart:core::_Uri.https' when pos.length == 2 && e.arguments.named.isEmpty:
        return '(uri_https ${pos.map(expr).join(' ')})';
      case 'dart:math::Random.' || 'dart:math::Random.secure' when specFree && !term && pos.isEmpty:
        // A secure source the platform lacks is an UnsupportedError.
        return '(if any bool then raise DartThrow else any ${type(typeOf(e))})';
      case 'dart:core::RegExp.' when specFree && pos.length == 1:
        // Flags make another pattern: a RegExp known only by its groups.
        final p = _stringConstant(pos.single);
        if ((p == null ? null : regexpGroups(p)) case (final n, final always)) {
          // A val, not `any ... ensures`: the facts are the pattern's, read
          // off it here, and an abstract regexp has no witness to show.
          final name = 're_of_$n${always.map((g) => '_$g').join()}';
          foreignMethods[name] = 'val $name (_: unit) : regexp ensures { '
              're_group_count result = $n'
              '${always.map((g) => ' /\\ re_mandatory result $g').join()} }';
          return '(let _ = ${expr(pos.single)} in $name ())';
        }
        return '(let _ = ${expr(pos.single)} in any regexp)';
      case 'dart:core::String.fromCharCode' when pos.length == 1:
        return '(if any bool then raise DartThrow else '
            '(str_from_char_codes (S.singleton ${expr(pos.single)})))';
      case 'dart:convert::LineSplitter.split' when pos.length == 1:
        return '(str_lines ${expr(pos.single)})';
      case 'dart:convert::.jsonEncode' when specFree && !term && pos.length == 1:
        // Throws on a value JSON cannot hold.
        return '(let _ = ${expr(pos.single)} in '
            'if any bool then raise DartThrow else any dstring)';
      case 'dart:convert::.jsonDecode' when specFree && pos.length == 1:
        return '(let _ = ${expr(pos.single)} in '
            'if any bool then raise DartThrow else any (option dobject))';
      case 'dart:typed_data::Uint8List.' when pos.length == 1:
        final n = temps++;
        return '(let un_$n = ${expr(pos.single)} in if B.slt un_$n B.zeros '
            'then raise DartThrow else list_filled un_$n B.zeros)';
      case 'dart:core::_Uri.https' || 'dart:core::Uri.https'
          when specFree && pos.length == 3 &&
              !switch (typeOf(pos[2])) {
                InterfaceType(typeArguments: [_, final v]) =>
                  v is InterfaceType && _isCore(v.classNode, 'String'),
                _ => false,
              }:
        // A query of other values: a Uri nothing is known of.
        return '(let _ = ${expr(pos[0])} in let _ = ${expr(pos[1])} in '
            'let _ = ${expr(pos[2])} in any uri)';
      case 'dart:core::_Uri.https' || 'dart:core::Uri.https'
          when pos.length == 3 &&
              e.arguments.named.isEmpty &&
              switch (typeOf(pos[2])) {
                InterfaceType(typeArguments: [_, final v]) =>
                  v is InterfaceType && _isCore(v.classNode, 'String'),
                _ => false,
              }:
        return '(uri_https_query ${pos.map(expr).join(' ')})';
      case 'dart:core::_Uri.' when specFree && pos.isEmpty:
        return uriNew(t, e);
      case 'dart:core::String.fromCharCodes' when pos.length == 1:
        return '(if any bool then raise DartThrow else '
            '(str_from_char_codes ${expr(pos.single)}))';
      case 'dart:collection::.NullableIterableExtensions|get#nonNulls' when pos.length == 1:
        return '(list_non_nulls ${expr(pos.single)})';
      case 'dart:math::.pow' when pos.length == 2:
        String d(Expression a) => _isInt(typeOf(a)) ? '(dbl_of_int ${expr(a)})' : expr(a);
        return '(dbl_pow ${d(pos[0])} ${d(pos[1])})';
      case 'dart:collection::.IterableExtensions|get#indexed'
          when specFree && !term && pos.length == 1:
        // Each element with its index, as a pair.
        final lt = typeOf(pos.single);
        if (lt is! InterfaceType || lt.typeArguments.length != 1) break;
        final n = temps++;
        final from = isSet(lt) ? '(set_to_list ${collection(pos.single)})' : expr(pos.single);
        return '(let ls_$n = $from in let ref lr_$n = (S.empty : S.seq (B.t, ${type(lt.typeArguments.single)})) in '
            'for li_$n = 0 to S.length ls_$n - 1 do '
            'lr_$n <- S.snoc lr_$n (B.of_int li_$n, S.get ls_$n li_$n) done; lr_$n)';
      case 'dart:core::_GrowableList.generate' || 'dart:core::List.generate' ||
          'dart:core::Iterable.generate'
          when specFree && !term && pos.length == 2 && pos[1] is FunctionExpression &&
              e.arguments.named.isEmpty:
        // n elements, each the closure's value at its index; a negative n
        // throws.
        final f = (pos[1] as FunctionExpression).function;
        final body = closureBody(f);
        final n = temps++;
        final count = expr(pos[0]);
        return '(let lc_$n = $count in if B.slt lc_$n B.zeros then raise DartThrow else '
            'let ref lr_$n = (S.empty : S.seq ${type(f.returnType)}) in '
            'let lb_$n = list_filled lc_$n () in '
            'for li_$n = 0 to S.length lb_$n - 1 do '
            'lr_$n <- S.snoc lr_$n (let ${varName(f.positionalParameters.single)} = B.of_int li_$n in $body) '
            'done; lr_$n)';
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
      case 'dart:_internal::BytesBuilder.':
        return '(S.empty : S.seq B.t)';
      case 'dart:typed_data::Uint8List.sublistView' ||
          'dart:typed_data::ByteData.sublistView':
        final whole = expr(pos[0]);
        final start = pos.length > 1 ? expr(pos[1]) : 'B.zeros';
        if (pos.length > 2 && !_isInt(typeOf(pos[2]))) {
          throw Unsupported('a view whose end may be null');
        }
        final end = pos.length > 2 ? expr(pos[2]) : '(list_length $whole)';
        return '(list_sublist $whole $start $end)';
    }
    final given = [...pos, for (final n in e.arguments.named) n.value];
    if (specFree &&
        !term &&
        // A factory makes a new object, unless of a handle whose every read
        // answers any value, so a new one is any one.
        (!t.isFactory || (t.enclosingClass != null && _opaque(t.enclosingClass!))) &&
        given.every((a) => a is! FunctionExpression && _sdkValue(typeOf(a))) &&
        (_readsOnly.contains(at) || !given.any((a) => _changeable(typeOf(a))))) {
      // A function of the SDK given no callback reaches none of the program's
      // state, and changes no collection it is given: some value, or a throw.
      final t = type(typeOf(e));
      return '(${given.map((a) => 'let _ = ${expr(a)} in ').join()}'
          'if any bool then raise DartThrow else ${t == 'unit' ? '()' : 'any $t'})';
    }
    throw Unsupported('static call $at');
  }

  /// A method of the SDK's on a value of the SDK's that cannot change, given
  /// values of the SDK's: it runs no code of the program and changes nothing
  /// the code holds, so it answers some value, or throws.
  String? sdkCall(InstanceInvocation e, Class owner) {
    final given = [...e.arguments.positional, for (final n in e.arguments.named) n.value];
    final on = typeOf(e.receiver);
    if (!owner.enclosingLibrary.importUri.isScheme('dart') ||
        !_sdkValue(on) ||
        _changeable(on) ||
        !given.every((a) => a is! FunctionExpression && _sdkValue(typeOf(a)) && !_changeable(typeOf(a)))) {
      return null;
    }
    final t = type(typeOf(e));
    return '(let _ = ${expr(e.receiver)} in ${given.map((a) => 'let _ = ${expr(a)} in ').join()}'
        'if any bool then raise DartThrow else ${t == 'unit' ? '()' : 'any $t'})';
  }

  /// A getter of the SDK's on a value of the SDK's that cannot change: some
  /// value, or a throw. An object's runtime type is a [Type] nothing is
  /// known of, where no class of the program's answers it itself.
  String? sdkGet(InstanceGet e, Class owner) {
    if (!owner.enclosingLibrary.importUri.isScheme('dart')) return null;
    final r = expr(e.receiver);
    if (e.name.text == 'runtimeType' && !_runtimeTypeAnswered(owner)) {
      return '(let _ = $r in any ${type(typeOf(e))})';
    }
    final on = typeOf(e.receiver);
    if (!_sdkValue(on) || _changeable(on)) return null;
    return '(let _ = $r in if any bool then raise DartThrow else any ${type(typeOf(e))})';
  }

  /// Whether a class of the program's declares its own `runtimeType`.
  static bool _runtimeTypeAnswered(Class owner) =>
      owner.enclosingLibrary.enclosingComponent!.libraries
          .where((l) => !l.importUri.isScheme('dart'))
          .expand((l) => l.classes)
          .any((c) => c.procedures.any((p) => p.name.text == 'runtimeType'));

  /// A value no code of the program's runs on: one of the SDK's types over
  /// such values, or an enum's. Not Object, whose value may be the
  /// program's and have its toString or toJson called.
  static bool _sdkValue(DartType t) => switch (t) {
        InterfaceType(classNode: final c, :final typeArguments) =>
          (c.isEnum ||
                  (c.enclosingLibrary.importUri.isScheme('dart') &&
                      c.name != 'Object' &&
                      c.name != 'Function')) &&
              typeArguments.every(_sdkValue),
        NullType() => true,
        _ => false,
      };

  /// Functions of the SDK that read the collection they are given and
  /// change nothing.
  static const _readsOnly = {
    'dart:core::.EnumByName|asNameMap',
    'dart:core::.EnumByName|byName',
  };

  /// A constructor of a core value the translation models, or null.
  String? coreNew(ConstructorInvocation e, Class cls) {
    if (specFree && _isCore(cls, 'StringBuffer')) {
      final pos = e.arguments.positional;
      return pos.isEmpty ? stringLit('') : shown(pos.single);
    }
    if (specFree &&
        _isCore(cls, 'DateTime') &&
        e.target.name.text == 'now') {
      return '(any datetime)';
    }
    if (specFree &&
        _isCore(cls, 'DateTime') &&
        const {'utc', 'fromMillisecondsSinceEpoch'}.contains(e.target.name.text) &&
        e.arguments.named.isEmpty) {
      if (term) throw Unsupported('new in a closure');
      final pos = e.arguments.positional;
      final name = 'dt_${ident(e.target.name.text).toLowerCase()}_${pos.length}';
      foreignMethods[name] = 'val function $name'
          '${[for (var i = 0; i < pos.length; i++) ' (a$i: B.t)'].join()} : datetime';
      return '(if any bool then raise DartThrow else '
          '($name${pos.map((a) => ' ${expr(a)}').join()}))';
    }
    if (specFree &&
        _isCore(cls, 'DateTime') &&
        e.target.name.text.isEmpty &&
        e.arguments.named.isEmpty) {
      // A local date from its parts, which it normalises; out of range,
      // it throws.
      if (term) throw Unsupported('new in a closure');
      final pos = e.arguments.positional;
      final name = 'dt_local_${pos.length}';
      foreignMethods[name] = 'val function $name'
          '${[for (var i = 0; i < pos.length; i++) ' (a$i: B.t)'].join()} : datetime';
      return '(if any bool then raise DartThrow else '
          '($name${pos.map((a) => ' ${expr(a)}').join()}))';
    }
    final given = [...e.arguments.positional, for (final n in e.arguments.named) n.value];
    if (specFree &&
        !term &&
        cls.enclosingLibrary.importUri.isScheme('dart') &&
        !_changeableClass(cls) &&
        given.every((a) => a is! FunctionExpression && _sdkValue(typeOf(a)) && !_changeable(typeOf(a)))) {
      // A value of the SDK's made of values of the SDK's runs no code of the
      // program: some value, or a throw.
      return '(${given.map((a) => 'let _ = ${expr(a)} in ').join()}'
          'if any bool then raise DartThrow else any ${type(typeOf(e))})';
    }
    return null;
  }

  /// `x is T`.
  String isTest(IsExpression e) {
    final from = typeOf(e.operand);
    final to = e.type;
    if (isObject(from) && to.nullability == Nullability.nonNullable) {
      final o = expr(e.operand);
      if (isTop(to)) return nullableAt(from) ? '(not (is_none $o))' : 'true';
      final tag = testTag(to);
      return nullableAt(from)
          ? '(match $o with None -> false | Some v_is -> is_$tag v_is end)'
          : '(is_$tag $o)';
    }
    if (isTop(to) && to.nullability == Nullability.nullable) return 'true';
    if (from is NullType) {
      return to.nullability == Nullability.nullable || to is DynamicType
          ? 'true'
          : 'false';
    }
    if (isObject(from) && to.nullability == Nullability.nullable && !isTop(to)) {
      // `x is T?`: absent, or a T.
      final o = expr(e.operand);
      final tag = testTag(to);
      return nullableAt(from)
          ? '(match $o with None -> true | Some v_is -> is_$tag v_is end)'
          : '(is_$tag $o)';
    }
    if (to is RecordType &&
        from is RecordType &&
        from.nullability == Nullability.nullable &&
        to.named.map((f) => f.name).join(',') ==
            from.named.map((f) => f.name).join(',')) {
      return '(not (is_none ${expr(e.operand)}))';
    }
    // A test the types cannot answer, as of the target's own object, which
    // is its record: either answer.
    if (specFree && !term && e.operand is ThisExpression) return 'any bool';
    // A test of a class's type arguments, which the model erases: a value
    // there, and either answer.
    if (specFree && !term && _sameClass(from, to)) {
      if (!nullableAt(from)) return 'any bool';
      return '(if is_none ${expr(e.operand)} then '
          '${to.nullability == Nullability.nullable} else any bool)';
    }
    // A handle tested for a kind of its own, of which every read answers
    // any value: either answer.
    if (specFree && !term && _handleBelow(from, to)) {
      if (!nullableAt(from)) return '(let _ = ${expr(e.operand)} in any bool)';
      return '(if is_none ${expr(e.operand)} then '
          '${to.nullability == Nullability.nullable} else any bool)';
    }
    // A test for a type the value already has: whether it is there.
    if (specFree &&
        !term &&
        env.isSubtypeOf(from.withDeclaredNullability(Nullability.nonNullable),
            to.withDeclaredNullability(Nullability.nonNullable))) {
      final o = expr(e.operand);
      if (!nullableAt(from) || to.nullability == Nullability.nullable) return '(let _ = $o in true)';
      return '(not (is_none $o))';
    }
    throw Unsupported('is test of $from as $to');
  }

  /// Whether [to] is a kind of the handle [from] is, both handles of the
  /// SDK's that answer any value to every read ([_opaque]).
  bool _handleBelow(DartType from, DartType to) =>
      from is InterfaceType &&
      to is InterfaceType &&
      _opaque(from.classNode) &&
      _opaque(to.classNode) &&
      from.classNode != to.classNode &&
      env.isSubtypeOf(to.withDeclaredNullability(Nullability.nonNullable),
          from.withDeclaredNullability(Nullability.nonNullable));

  /// An app object where a handle of the SDK's is asked for: a handle too.
  bool _asHandle(DartType from, DartType to) => switch (to) {
        // A function's type parameter, held as its bound.
        TypeParameterType(:final parameter) when parameter.declaration is! Class =>
          type(to) != type(from) && _asHandle(from, parameter.bound),
        _ => _asHandleOf(from, to),
      };

  bool _asHandleOf(DartType from, DartType to) =>
      // A value of a class's type parameter, held as an object, whose bound is the handle.
      (from is TypeParameterType &&
          to is InterfaceType &&
          _opaque(to.classNode) &&
          type(from) != type(to) &&
          env.isSubtypeOf(from.parameter.bound.withDeclaredNullability(Nullability.nonNullable),
              to.withDeclaredNullability(Nullability.nonNullable))) ||
      // A record where the SDK's Record is asked for.
      (from is RecordType &&
          to is InterfaceType &&
          _opaque(to.classNode) &&
          env.isSubtypeOf(from.withDeclaredNullability(Nullability.nonNullable),
              to.withDeclaredNullability(Nullability.nonNullable))) ||
      (from is InterfaceType &&
      to is InterfaceType &&
      !_opaque(from.classNode) &&
      _opaque(to.classNode) &&
      env.isSubtypeOf(from.withDeclaredNullability(Nullability.nonNullable),
          to.withDeclaredNullability(Nullability.nonNullable)));

  /// `x as T`, checked or the front end's own.
  String cast(AsExpression e) {
    final from = typeOf(e.operand);
    final to = e.type;
    if (isObject(from) &&
        !isTop(to) &&
        (!e.isUnchecked ||
            (from is InterfaceType && isFamily(from.classNode)) ||
            // A value held as an object, wanted as its own kind.
            (specFree &&
                !isObject(to) &&
                _heldAsObject(e.operand)))) {
      // Checked, or unchecked where the front end knows the type from a
      // test before it (a pattern): the proof then shows it holds.
      if (term) throw Unsupported('cast in a closure');
      return downcast(expr(e.operand), from: from, to: to);
    }
    // A checked cast to the type the value has: the front end's check of a
    // covariant type parameter, which sound generics pass.
    if (specFree && !e.isUnchecked && from == to) return expr(e.operand);
    // A checked cast to the class the value has, at other type arguments,
    // which the model erases: the value, or a throw.
    if (specFree && !term && !e.isUnchecked && _sameClass(from, to) &&
        (to.nullability == Nullability.nullable || !nullableAt(from))) {
      return '(if any bool then raise DartThrow else ${expr(e.operand)})';
    }
    if (specFree && !term && _handleBelow(from, to)) {
      final h = 'any ${type(to)}';
      return e.isUnchecked
          ? '(let _ = ${expr(e.operand)} in $h)'
          : '(let _ = ${expr(e.operand)} in if any bool then raise DartThrow else $h)';
    }
    if (!e.isUnchecked) throw Unsupported('cast');
    final operand = e.operand;
    if (operand is VariableGet &&
        operand.promotedType == null &&
        operand.variable.type.nullability == Nullability.nullable &&
        to.nullability == Nullability.nonNullable &&
        to is! DynamicType) {
      // The front end casts where it knows the value is not null: any
      // value of the type stands in for the null it cannot be.
      if (term) throw Unsupported('cast in a closure');
      return '(match ${expr(e.operand)} with None -> any ${type(to)} | Some v_nn -> v_nn end)';
    }
    return expr(e.operand);
  }

  /// Whether [from] and [to] are one class at type arguments, and the
  /// model types them alike.
  bool _sameClass(DartType from, DartType to) =>
      from is InterfaceType &&
      to is InterfaceType &&
      from.classNode == to.classNode &&
      from.typeArguments.isNotEmpty &&
      type(from.withDeclaredNullability(Nullability.nonNullable)) ==
          type(to.withDeclaredNullability(Nullability.nonNullable));

  /// Whether [t] is `Object`, `Object?` or `dynamic` itself.
  bool isTop(DartType t) =>
      t is DynamicType || (t is InterfaceType && _isCore(t.classNode, 'Object'));

  /// [s], a value of type [from], held as an object of type [to].
  String upcast(String s, {required DartType from, required DartType to}) {
    final tag = objTag(from);
    if (nullableAt(from)) {
      if (!nullableAt(to)) throw Unsupported('a nullable value as an Object');
      return '(match $s with None -> None | Some v_up -> Some (obj_$tag v_up) end)';
    }
    return nullableAt(to) ? '(Some (obj_$tag $s))' : '(obj_$tag $s)';
  }

  /// [e], a function, where one taking or answering a class's type
  /// parameter is asked for, or the other way: the same function, each
  /// argument and its answer held as an object or read as its kind. Dart's
  /// generics are sound, so an object passed through such a position is
  /// one of the kind it is read as. Where only a method's own type
  /// parameter differs, WhyML instantiates its type variable at the call.
  String functionAs(Expression e, {required FunctionType from, required FunctionType to}) {
    bool held(DartType t) => t is TypeParameterType && t.parameter.declaration is Class;
    bool instantiated(DartType t) => t is TypeParameterType && t.parameter.declaration is! Class;
    final ins = [...from.positionalParameters, for (final n in from.namedParameters) n.type];
    final outs = [...to.positionalParameters, for (final n in to.namedParameters) n.type];
    if (!specFree ||
        term ||
        from.nullability == Nullability.nullable ||
        to.nullability == Nullability.nullable ||
        from.namedParameters.map((n) => n.name).join(',') != to.namedParameters.map((n) => n.name).join(',') ||
        ins.length != outs.length) {
      throw Unsupported('a function given at another type');
    }
    bool same(DartType a, DartType b) => type(a) == type(b);
    if ([for (var i = 0; i < ins.length; i++) same(ins[i], outs[i]) || instantiated(outs[i])].every((x) => x) &&
        (same(from.returnType, to.returnType) || instantiated(to.returnType))) {
      return expr(e);
    }
    // [s], of type [a], where [b] is wanted.
    String across(String s, {required DartType a, required DartType b}) {
      if (same(a, b)) return s;
      if (held(b) && !held(a)) return boxed(s, from: a, to: b);
      if (held(a) && !held(b)) return readAsArgument(a, at: b, read: s);
      throw Unsupported('a function given at another type');
    }
    final n = temps++;
    final args = [for (var i = 0; i < ins.length; i++) 'fa_${n}_$i'];
    final given = [for (var i = 0; i < ins.length; i++) across(args[i], a: outs[i], b: ins[i])];
    final call = '(fv_$n ${given.isEmpty ? '()' : given.join(' ')})';
    final body = across(call, a: from.returnType, b: to.returnType);
    final params = [for (var i = 0; i < ins.length; i++) '(${args[i]}: ${type(outs[i])})'];
    // A function of the program's, not a `pure` term, which WhyML holds as
    // ghost wherever it is not a function's name alone.
    return '(let fv_$n = ${expr(e)} in '
        '(fun ${params.isEmpty ? '(_: unit)' : params.join(' ')} -> $body))';
  }

  /// [s], a value of type [from], held as an object of a class's type
  /// parameter [to]: a value of a method's own type parameter through
  /// `obj_poly`, any other by its tag.
  String boxed(String s, {required DartType from, required DartType to}) {
    if (!type(from).contains("'")) return upcast(s, from: from, to: to);
    if (nullableAt(from)) {
      if (!nullableAt(to)) throw Unsupported('a nullable value as an Object');
      return '(match $s with None -> None | Some v_up -> Some (obj_poly v_up) end)';
    }
    return nullableAt(to) ? '(Some (obj_poly $s))' : '(obj_poly $s)';
  }

  /// The class of a handle [receiver] is, whose member [t] a class of
  /// another kind declares (a queue's length, Iterable's): read as the
  /// handle's own, which answers any value.
  Class? handleOwner(Expression receiver, Member t) {
    if (!specFree || term) return null;
    final rt = typeOf(receiver);
    if (rt is! InterfaceType || !_opaque(rt.classNode)) return null;
    final decl = t.enclosingClass;
    return decl == null || _opaque(decl) ? null : rt.classNode;
  }

  /// [e], a queue or a list of floats, which are handles, where a list is
  /// asked for: some list of its elements.
  String? handleAsList(Expression e, DartType from, DartType to) {
    if (from is! InterfaceType || to is! InterfaceType || !_isList(to.classNode) || !_opaque(from.classNode)) return null;
    final elem = switch (from.typeArguments) {
      [final a] => a,
      [] when from.classNode.name == 'Float64List' => env.coreTypes.doubleNonNullableRawType,
      _ => null,
    };
    if (elem == null) return null;
    final list = '(S.seq ${type(elem)})';
    return '(let _ = ${expr(e)} in ${nullableAt(to) ? 'Some (any $list)' : 'any $list'})';
  }

  /// [e], of a subclass, where its base class is asked for and nothing of
  /// the base changes (every field final and no collection): some value of
  /// the base, which a read of it, any value, covers, and which no change
  /// through it can tell from the object itself.
  String? asFixedBase(Expression e, DartType to) {
    if (to is! InterfaceType || to.nullability == Nullability.nullable || to.classNode == target) return null;
    final c = to.classNode;
    for (Class? k = c; k != null; k = k.superclass) {
      if (k.fields.any((f) => !f.isStatic && (!f.isFinal || f.isLate || isCollection(f.type)))) return null;
    }
    return '(let _ = ${expr(e)} in any ${type(to)})';
  }

  /// [x], a list, as a list of [elem]: each element held as an object
  /// where [elem] is one and [x]'s elements are not.
  String listAs(Expression x, DartType elem) {
    final from = typeOf(x);
    final fe = from is InterfaceType && from.typeArguments.length == 1 ? from.typeArguments.single : null;
    if (fe == null || !_subclassAt(from, InterfaceType((from as InterfaceType).classNode, Nullability.nonNullable, [elem]))) {
      return expr(x);
    }
    if (term || !isObject(elem) || isObject(fe)) throw Unsupported('a value of a subtype');
    final n = temps++;
    return '(let lu_$n = ${expr(x)} in let ref lr_$n = (S.empty : S.seq ${type(elem)}) in '
        'for li_$n = 0 to S.length lu_$n - 1 do '
        'lr_$n <- S.snoc lr_$n ${upcast('(S.get lu_$n li_$n)', from: fe, to: elem)} done; lr_$n)';
  }

  /// [o], a value of type [from] held as an object, as one of [to].
  String downcast(String o, {required DartType from, required DartType to}) {
    if (term) throw Unsupported('cast in a closure');
    final tag = testTag(to);
    final toNull = to.nullability == Nullability.nullable;
    if (!nullableAt(from)) {
      return toNull ? '(Some (cast_$tag $o))' : '(cast_$tag $o)';
    }
    if (toNull) {
      return '(match $o with None -> None | Some v_as -> Some (cast_$tag v_as) end)';
    }
    return '(cast_$tag (unwrap $o))';
  }

  /// Whether [e]'s value comes from a local held as an object, as a
  /// pattern's variable does: its WhyML value is then a `dobject`.
  bool _heldAsObject(Expression e) => switch (e) {
        VariableGet(:final variable) ||
        VariableSet(:final variable) =>
          isObject(variable.type),
        ConditionalExpression(:final then, :final otherwise) =>
          _heldAsObject(then) && _heldAsObject(otherwise),
        BlockExpression(:final value) => _heldAsObject(value),
        Let(:final body) => _heldAsObject(body),
        _ => false,
      };

  bool nullableAt(DartType t) =>
      t is DynamicType || t.nullability == Nullability.nullable;

  /// What [r] reads, set to [f] of its value: a place, or an element of a
  /// list or a map held in one, each index worked out once.
  String? assignTo(Expression r, String Function(String cur) f) {
    final p = place(r);
    if (p != null) return '$p <- ${f(p)}';
    if (heldPlace(r) case final h?) return '$h <- Some ${f('(unwrap $h)')}';
    // A field of another object the code changes: its heap map at the object.
    if (specFree && r is InstanceGet && r.interfaceTarget is Field) {
      final c = r.interfaceTarget.enclosingClass;
      if (c != null && isView(c)) {
        final (:name, :onHeap) = viewMember(c, r.interfaceTarget);
        if (onHeap) {
          final o = 'o_${temps++}';
          return 'let $o = ${expr(r.receiver)} in $name <- map_put $name $o ${f('(map_at $name $o)')}';
        }
      }
    }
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

  String enumField(Class cls, Field f) {
    final known = enumFields[f];
    if (known != null) return known;
    final name = enumFields[f] = 'ef_${ident(cls.name)}_${ident(f.name.text)}';
    final self = type(InterfaceType(cls, Nullability.nonNullable));
    // A generic enum's field is held at its type parameter's bound.
    final ft = Substitution.fromPairs(cls.typeParameters, [for (final p in cls.typeParameters) p.bound]).substituteType(f.type);
    final ret = type(ft);
    final arms = <String>[];
    for (final el in cls.fields.where((x) => x.isEnumElement)) {
      final init = el.initializer;
      if (init is! ConstantExpression || init.constant is! InstanceConstant) {
        throw Unsupported('enum element without a constant');
      }
      final v = (init.constant as InstanceConstant).fieldValues[f.fieldReference];
      if (v == null) throw Unsupported('enum element without ${f.name.text}');
      final value = _heldConstant(v, ft.withDeclaredNullability(Nullability.nonNullable));
      final wrapped = ft.nullability == Nullability.nullable && v is! NullConstant
          ? '(Some $value)'
          : value;
      arms.add('  | ${enumCtor(cls, el.name.text)} -> $wrapped');
    }
    enumFieldDefs.add('let function $name (o: $self) : $ret =\n  match o with\n'
        '${arms.join('\n')}\n  end');
    return name;
  }

  /// [v] as a value of [to]: a constant of the app's own class, or a list
  /// of them, held as objects where [to] asks for its family's.
  String _heldConstant(Constant v, DartType to) {
    // A number, a string or a bool held as an object.
    if (isObject(to) && v is PrimitiveConstant && v is! NullConstant) return '(obj_poly ${constant(v)})';
    if (v is InstanceConstant) {
      final held = InterfaceType(v.classNode, Nullability.nonNullable, v.typeArguments);
      return isObject(to) && !isObject(held) ? upcast(constant(v), from: held, to: to) : constant(v);
    }
    if (v is ListConstant &&
        to is InterfaceType &&
        _isList(to.classNode) &&
        to.typeArguments.length == 1 &&
        isObject(to.typeArguments.single) &&
        !isObject(v.typeArgument)) {
      return v.entries.reversed.fold('S.empty',
          (s, x) => '(S.cons ${_heldConstant(x, to.typeArguments.single)} $s)');
    }
    return constant(v);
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


  /// The tag of [t], a type that is not `Object`, made non-nullable.
  /// Refuses a function type over this object where it changes: WhyML's
  /// functions take and answer only values that do not.
  void heldInFunction(FunctionType t) =>
      heldIn([t.returnType, ...t.positionalParameters, for (final n in t.namedParameters) n.type]);

  /// Refuses this object, where it changes, among [types]: a function's or a
  /// collection's, whose WhyML types hold only values that do not change.
  void heldIn(Iterable<DartType> types) {
    final c = target;
    if (c == null || !c.fields.any((f) => !f.isStatic && (!f.isFinal || f.isLate || isCollection(f.type)))) return;
    for (final x in types) {
      if (x is InterfaceType && x.classNode == c) throw Unsupported('a function or collection of an object that changes');
    }
  }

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

  /// [e], of type [from], where a class's type parameter [to] is wanted: held
  /// as an object, as every value of a class's type parameter is in safety
  /// mode.
  String heldForParameter(Expression e, {required DartType from, required DartType to}) {
    if (!specFree) throw Unsupported('a value given for a type parameter');
    if (type(from).contains("'") || (nullableAt(from) && !nullableAt(to))) {
      throw Unsupported('a value given for a type parameter');
    }
    return upcast(expr(e), from: from, to: to);
  }

  /// [read], a value of a class's type parameter [held], at [at], the type
  /// argument it is read through: Dart's generics are sound, so the object
  /// read is one of [at] and its tag's projection is the value.
  String readAsArgument(DartType held, {required DartType at, required String read}) {
    if (specFree && !term && held is FunctionType && at is FunctionType) {
      return functionRead(held, at: at, read: read);
    }
    if (!specFree ||
        held is! TypeParameterType ||
        held.parameter.declaration is! Class ||
        (nullableAt(at) && !nullableAt(held))) {
      throw Unsupported('a type parameter read as its argument');
    }
    // Read through a type parameter of a method's own: some value of it,
    // one for each object, as a value of an abstract type is.
    final poly = type(at).contains("'");
    final tag = poly ? '' : testTag(at);
    if (tag.startsWith('fam_')) return read;
    final whole = type(at.withDeclaredNullability(Nullability.nonNullable));
    String of(String o) => poly ? '(poly_of $o : $whole)' : '(as_$tag $o)';
    if (!nullableAt(at)) return of(nullableAt(held) ? '(unwrap $read)' : read);
    if (!nullableAt(held)) return '(Some ${of(read)})';
    return '(match $read with None -> None | Some v_ta -> Some ${of('v_ta')} end)';
  }

  /// The element type of [to] where [from] is a list of a method's type
  /// parameter and [to] a list of objects, or null.
  DartType? listOfPoly(DartType from, DartType to) {
    if (from is! InterfaceType || to is! InterfaceType || isSet(to)) return null;
    if (!(_isList(from.classNode) || isSet(from)) || !_isList(to.classNode)) return null;
    if (from.typeArguments.length != 1 || to.typeArguments.length != 1) return null;
    if (from.nullability == Nullability.nullable) return null;
    final f = from.typeArguments.single, t = to.typeArguments.single;
    // A class's type parameter is held as an object too.
    if (!(isObject(t) || (t is TypeParameterType && type(t).endsWith('dobject'))) || type(f) == type(t)) return null;
    // A list of a kind of its own stays one where its elements are compared as objects.
    if (!type(f).contains("'") && !isSet(from)) return null;
    if (nullableAt(f) && !nullableAt(t)) return null;
    return t;
  }

  /// [x], a list or set of values of another type, as a list of objects:
  /// each some object, one for each value.
  String polyListAs(Expression x, DartType elem) {
    if (term) throw Unsupported('a list of a type parameter in a closure');
    final fe = ((typeOf(x) as InterfaceType).typeArguments.single);
    final n = temps++;
    final one = nullableAt(fe)
        ? '(match S.get lu_$n li_$n with None -> None | Some v_ -> Some (obj_poly v_) end)'
        : nullableAt(elem)
            ? '(Some (obj_poly (S.get lu_$n li_$n)))'
            : '(obj_poly (S.get lu_$n li_$n))';
    final xs = isSet(typeOf(x)) ? '(set_to_list ${expr(x)})' : expr(x);
    return '(let lu_$n = $xs in let ref lr_$n = (S.empty : S.seq ${type(elem)}) in '
        'for li_$n = 0 to S.length lu_$n - 1 do lr_$n <- S.snoc lr_$n $one done; lr_$n)';
  }

  /// [read], a function held through a class's type parameters, as the
  /// function of [at] it is read through: its result read as its argument.
  String functionRead(FunctionType held, {required FunctionType at, required String read}) {
    final ins = [...held.positionalParameters, for (final n in held.namedParameters) n.type];
    final outs = [...at.positionalParameters, for (final n in at.namedParameters) n.type];
    if (held.nullability == Nullability.nullable ||
        at.nullability == Nullability.nullable ||
        held.namedParameters.map((n) => n.name).join(',') != at.namedParameters.map((n) => n.name).join(',') ||
        ins.length != outs.length ||
        [for (var i = 0; i < ins.length; i++) type(ins[i]) == type(outs[i])].contains(false)) {
      throw Unsupported('a type parameter read as its argument');
    }
    final n = temps++;
    final args = [for (var i = 0; i < ins.length; i++) 'fr_${n}_$i'];
    final call = '(fv_$n ${args.isEmpty ? '()' : args.join(' ')})';
    final body = type(held.returnType) == type(at.returnType)
        ? call
        : readAsArgument(held.returnType, at: at.returnType, read: call);
    final params = [for (var i = 0; i < ins.length; i++) '(${args[i]}: ${type(outs[i])})'];
    return '(let fv_$n = $read in '
        '(fun ${params.isEmpty ? '(_: unit)' : params.join(' ')} -> $body))';
  }

  /// insert, removeLast, []= and clear of a list the method holds.
  String? listMutation(InstanceInvocation e) {
    if (!const {'insert', 'removeLast', '[]=', 'clear'}.contains(e.name.text)) return null;
    final p = place(e.receiver);
    if (p == null || term) {
      throw Unsupported('change to a collection not owned');
    }
    if (typeOf(e.receiver) case InterfaceType(typeArguments: [_, _, ...] || [])) {
      throw Unsupported('change to a typed list');
    }
    final args = e.arguments.positional;
    return switch (e.name.text) {
      'insert' when !specFree => '($p <- list_insert $p ${expr(args[0])} ${expr(args[1])})',
      'insert' => '(let i_ = ${expr(args[0])} in let x_ = ${expr(args[1])} in $p <- list_insert $p i_ x_)',
      'clear' => '($p <- S.empty)',
      '[]=' when !specFree => '($p <- list_set $p ${expr(args[0])} '
          '${exprAs(args[1], (typeOf(e.receiver) as InterfaceType).typeArguments.single)})',
      '[]=' => '(let i_ = ${expr(args[0])} in let x_ = '
          '${exprAs(args[1], (typeOf(e.receiver) as InterfaceType).typeArguments.single)} in $p <- list_set $p i_ x_)',
      _ => '(let (r_, s_) = list_remove_last $p in begin $p <- s_; r_ end)',
    };
  }
}

String? _stringConstant(Expression? e) => switch (e) {
      StringLiteral(:final value) => value,
      ConstantExpression(constant: StringConstant(:final value)) => value,
      _ => null,
    };

/// What a static RegExp made once from a constant pattern is known by: its
/// groups, and those that take part in every match. Flags make another
/// pattern but not other groups.
String regexpFieldFacts(Field f, String name) {
  if (f.initializer case StaticInvocation(:final target, :final arguments)
      when target.enclosingClass != null &&
          _isCore(target.enclosingClass!, 'RegExp') &&
          target.name.text.isEmpty &&
          arguments.positional.length == 1) {
    if (_stringConstant(arguments.positional.single) case final p?) {
      final groups = switch (regexpGroups(p)) {
        (final n, final always) => '\naxiom groups_$name: re_group_count $name = $n'
            '${always.map((g) => '\naxiom group_${g}_$name: re_mandatory $name $g').join()}',
        null => '',
      };
      return '$groups${_matchesEmpty(p) ? '\naxiom empty_$name: forall s i. B.sle B.zeros i -> '
          'B.sle i (str_length s) -> re_match_prefix $name s i <> None' : ''}';
    }
  }
  return '';
}

/// Whether pattern [p] matches the empty string wherever it is asked to: it
/// does at the start of "", and has no anchor, word boundary or lookaround,
/// so what it matches there it matches anywhere.
bool _matchesEmpty(String p) {
  if (p.contains('^') || p.contains(r'$') || p.contains(r'\b') || p.contains(r'\B') || p.contains('(?')) {
    return false;
  }
  try {
    return RegExp(p).matchAsPrefix('') != null;
  } on FormatException {
    return false;
  }
}

/// A pattern's capturing groups, and those at its top level that take part in
/// every match: no `|` at the top level, and the group not repeated zero
/// times. Null where the pattern is not read whole.
(int, List<int>)? regexpGroups(String p) {
  var count = 0, depth = 0, i = 0;
  final always = <int>[];
  var alternates = false;
  final open = <int?>[];
  while (i < p.length) {
    final ch = p[i];
    if (ch == r'\') {
      i += 2;
      continue;
    }
    if (ch == '[') {
      i++;
      if (i < p.length && p[i] == '^') i++;
      while (i < p.length && p[i] != ']') {
        i += p[i] == r'\' ? 2 : 1;
      }
      if (i >= p.length) return null;
      i++;
      continue;
    }
    if (ch == '(') {
      int? group;
      if (p.startsWith('(?<', i) && !p.startsWith('(?<=', i) && !p.startsWith('(?<!', i)) {
        group = ++count;
      } else if (!p.startsWith('(?', i)) {
        group = ++count;
      }
      open.add(depth == 0 ? group : null);
      depth++;
      i++;
      continue;
    }
    if (ch == ')') {
      if (open.isEmpty) return null;
      final group = open.removeLast();
      depth--;
      i++;
      final optional = i < p.length &&
          (p[i] == '?' || p[i] == '*' || p.startsWith('{0', i) || p.startsWith('{,', i));
      if (group != null && !optional) always.add(group);
      continue;
    }
    if (ch == '|' && depth == 0) alternates = true;
    i++;
  }
  if (depth != 0 || i != p.length) return null;
  return (count, alternates ? const [] : always);
}
