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

extension Values on Translator {
  String constant(Constant c) {
    if (c is NullConstant) return 'None';
    if (c is IntConstant) return bv(c.value);
    if (c is DoubleConstant) return '(dbl_lit ${stringLit(c.value.toString())})';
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
    var s = constant(c);
    if (c is NullConstant) return s;
    if (c is InstanceConstant &&
        !c.classNode.isEnum &&
        isObject(to) &&
        !isFamily(c.classNode)) {
      // A constant of one of the app's classes where its family or Object
      // is asked for.
      s = '(obj_${objTag(InterfaceType(c.classNode, Nullability.nonNullable))} $s)';
    }
    if (to.nullability != Nullability.nullable) return s;
    return '(Some $s)';
  }

  List<Expression> args0(InstanceInvocation e) => e.arguments.positional;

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
}
