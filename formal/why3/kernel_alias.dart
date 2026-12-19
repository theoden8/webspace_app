// Aliases the translation cannot show: a collection is a value in WhyML, so
// a change made in place through one of its names is not seen through
// another. A method that gives a collection a second name while either name
// changes in place, or that loops over one while the loop changes it, is not
// translated; part of kernel2why.dart, so its private names are shared.
part of 'kernel2why.dart';

/// The root [v] is only another name of: a cascade's variable, or a final
/// local given a local or a field of this class that is never assigned
/// anew. The translation reads and changes the root in its place.
Expression? _sameAs(VariableDeclaration v, Library lib, Class? cls) {
  final n = v.name;
  if (n != null && !n.startsWith('#') && !(v.isFinal && _changeable(v.type))) {
    return null;
  }
  final init = v.initializer;
  final Object root;
  switch (init) {
    case VariableGet(:final variable):
      root = variable;
    case StaticGet(:final target) when target is Field:
      if (!target.isFinal && !target.name.isPrivate) return null;
      root = target;
    case InstanceGet(receiver: ThisExpression(), :final interfaceTarget)
        when interfaceTarget is Field &&
            interfaceTarget.enclosingClass == cls:
      if (!interfaceTarget.isFinal && !interfaceTarget.name.isPrivate) return null;
      root = interfaceTarget;
    default:
      return null;
  }
  return _assignedIn(lib).contains(root) ? null : init;
}

/// What any code of a library assigns anew: its locals and fields.
class _Assigned extends RecursiveVisitor {
  final Set<Object> to = {};

  @override
  void visitVariableSet(VariableSet node) {
    to.add(node.variable);
    super.visitVariableSet(node);
  }

  @override
  void visitInstanceSet(InstanceSet node) {
    to.add(node.interfaceTarget);
    super.visitInstanceSet(node);
  }

  @override
  void visitStaticSet(StaticSet node) {
    to.add(node.target);
    super.visitStaticSet(node);
  }
}

final _libraryAssigned = Expando<Set<Object>>();

Set<Object> _assignedIn(Library lib) {
  final known = _libraryAssigned[lib];
  if (known != null) return known;
  final a = _Assigned();
  lib.accept(a);
  return _libraryAssigned[lib] = a.to;
}

extension SameAs on Translator {
  /// The place [v] names when it is only another name of one
  /// ([_sameAs]); [v] then reads and writes it there.
  String? sameAs(VariableDeclaration v) {
    if (!specFree) return null;
    final init = _sameAs(v, library, target);
    if (init == null) return null;
    final p = place(init);
    if (p == null) return null;
    return names[v] = p;
  }
}

/// The calls that change their receiver in place.
const _inPlace = {
  ..._Changes._mutators,
  'write', 'writeln', 'writeCharCode', 'writeAll',
};

/// The calls of a collection that answer a new one, not a view of it.
const _fresh = {
  'toList', 'toSet', 'sublist', '+', 'toString', 'join', 'takeBytes', 'toBytes',
};

bool _sdk(Member m) => m.enclosingLibrary.importUri.isScheme('dart');

/// What can be changed in place: an SDK class that is not a value
/// (a string, a number, a bool, a type, null).
bool _changeable(DartType t) => t is InterfaceType && _changeableClass(t.classNode);

/// Whether objects of [c] can be changed in place, and so what its members
/// answer can be a view of the receiver.
bool _changeableClass(Class? c) {
  if (c == null) return false;
  if (!c.enclosingLibrary.importUri.isScheme('dart')) return false;
  if (c.isEnum) return false;
  return !const {
    'String', 'int', 'double', 'num', 'bool', 'Object', 'Null', 'Type',
    'Duration', 'DateTime', 'Uri', 'RegExp', 'Function', 'Pattern', 'Symbol',
    'Record', 'BigInt', 'Iterator', 'Match', 'RegExpMatch',
  }.contains(c.name);
}

/// The variables and fields [e] may be the same object as: what it reads,
/// through a view or an element of a collection, never a copy.
Set<Object> _rootsOf(Expression e, Map<VariableDeclaration, Set<Object>> aliases) {
  switch (e) {
    case VariableGet(:final variable):
      return {variable, ...?aliases[variable]};
    case StaticGet(:final target) when target is Field:
      return {target};
    case InstanceGet(:final interfaceTarget, :final receiver):
      if (interfaceTarget is Field) return {interfaceTarget};
      return _sdk(interfaceTarget) && _changeableClass(interfaceTarget.enclosingClass)
          ? _rootsOf(receiver, aliases)
          : {};
    case InstanceInvocation(:final name, :final interfaceTarget, :final receiver):
      if (_fresh.contains(name.text) ||
          !_sdk(interfaceTarget) ||
          !_changeableClass(interfaceTarget.enclosingClass)) {
        return {};
      }
      return _rootsOf(receiver, aliases);
    case NullCheck(:final operand) || AsExpression(:final operand):
      return _rootsOf(operand, aliases);
    case ConditionalExpression(:final then, :final otherwise):
      return {..._rootsOf(then, aliases), ..._rootsOf(otherwise, aliases)};
    case Let(:final variable, :final body):
      return _through(_rootsOf(body, aliases), [variable], aliases);
    case BlockExpression(:final body, :final value):
      return _through(_rootsOf(value, aliases),
          body.statements.whereType<VariableDeclaration>(), aliases);
    default:
      return {};
  }
}

/// [roots] once [locals] end: each is what its value named.
Set<Object> _through(Set<Object> roots, Iterable<VariableDeclaration> locals,
    Map<VariableDeclaration, Set<Object>> aliases) {
  final out = {...roots};
  for (final v in locals) {
    if (out.remove(v)) {
      if (v.initializer case final e?) out.addAll(_rootsOf(e, aliases));
    }
  }
  return out;
}

/// The variable or field a change in place through [e] reaches: the
/// receiver's root through elements and null checks.
Object? _changedRoot(Expression e) => switch (e) {
      VariableGet(:final variable) => variable,
      StaticGet(:final target) when target is Field => target,
      InstanceGet(:final interfaceTarget) when interfaceTarget is Field => interfaceTarget,
      InstanceInvocation(:final name, :final receiver)
          when name.text == '[]' || name.text == 'putIfAbsent' =>
        _changedRoot(receiver),
      InstanceGet(:final interfaceTarget, :final receiver) when _sdk(interfaceTarget) =>
        _changedRoot(receiver),
      NullCheck(:final operand) || AsExpression(:final operand) => _changedRoot(operand),
      _ => null,
    };

/// What a member's code changes in place, and the members of the app it
/// calls.
class _InPlaceChanges extends RecursiveVisitor {
  final Set<Object> roots = {};
  final Set<Member> calls = {};

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    if (_inPlace.contains(node.name.text) && _sdk(node.interfaceTarget)) {
      if (_changedRoot(node.receiver) case final r?) roots.add(r);
    }
    if (!_sdk(node.interfaceTarget)) calls.add(node.interfaceTarget);
    super.visitInstanceInvocation(node);
  }

  @override
  void visitStaticInvocation(StaticInvocation node) {
    if (!_sdk(node.target)) calls.add(node.target);
    super.visitStaticInvocation(node);
  }

  @override
  void visitInstanceGet(InstanceGet node) {
    if (!_sdk(node.interfaceTarget)) calls.add(node.interfaceTarget);
    super.visitInstanceGet(node);
  }

  @override
  void visitConstructorInvocation(ConstructorInvocation node) {
    if (!_sdk(node.target)) calls.add(node.target);
    super.visitConstructorInvocation(node);
  }
}

final _directChanges = Expando<_InPlaceChanges>();
final _libraryChanges = Expando<Set<Object>>();

_InPlaceChanges _changesOf(Member m) {
  final known = _directChanges[m];
  if (known != null) return known;
  final v = _InPlaceChanges();
  m.accept(v);
  return _directChanges[m] = v;
}

/// What running [m] may change in place, through the app's members it
/// calls too.
Set<Object> _reachedChanges(Member m) {
  final seen = <Member>{};
  final out = <Object>{};
  final todo = [m];
  while (todo.isNotEmpty) {
    final next = todo.removeLast();
    if (!seen.add(next)) continue;
    final c = _changesOf(next);
    out.addAll(c.roots);
    todo.addAll(c.calls);
  }
  return out;
}

/// What any member of [lib] changes in place.
Set<Object> _changedInLibrary(Library lib) => _libraryChanges[lib] ??= {
      for (final m in [...lib.members, for (final c in lib.classes) ...c.members])
        ..._changesOf(m).roots,
    };

/// A body's nodes in the order they run, as far as text tells: where each
/// change in place and each call of the app's members is, and what changes
/// inside a closure, which may run at any later point.
class _Order extends RecursiveVisitor {
  final Expando<int> at = Expando();
  final Expando<int> end = Expando();
  final List<(int, Object)> changes = [];
  final List<(int, Member)> calls = [];
  final Set<Object> inClosures = {};
  int _n = 0;
  int _closures = 0;

  @override
  void defaultTreeNode(TreeNode node) {
    at[node] = _n++;
    node.visitChildren(this);
    end[node] = _n;
  }

  void _change(Object r) => _closures > 0 ? inClosures.add(r) : changes.add((_n, r));

  void _call(Member m) {
    if (_closures > 0) {
      inClosures.addAll(_reachedChanges(m));
    } else {
      calls.add((_n, m));
    }
  }

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    if (_inPlace.contains(node.name.text) && _sdk(node.interfaceTarget)) {
      if (_changedRoot(node.receiver) case final r?) _change(r);
    }
    if (!_sdk(node.interfaceTarget)) _call(node.interfaceTarget);
    super.visitInstanceInvocation(node);
  }

  @override
  void visitStaticInvocation(StaticInvocation node) {
    if (!_sdk(node.target)) _call(node.target);
    super.visitStaticInvocation(node);
  }

  @override
  void visitInstanceGet(InstanceGet node) {
    if (!_sdk(node.interfaceTarget)) _call(node.interfaceTarget);
    super.visitInstanceGet(node);
  }

  @override
  void visitConstructorInvocation(ConstructorInvocation node) {
    if (!_sdk(node.target)) _call(node.target);
    super.visitConstructorInvocation(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    _closures++;
    super.visitFunctionExpression(node);
    _closures--;
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _closures++;
    super.visitFunctionDeclaration(node);
    _closures--;
  }
}

/// The first alias of [m]'s that the translation would not show, or null.
class _AliasHazard extends RecursiveVisitor {
  _AliasHazard(this.member, this.typeOf)
      : changed = _reachedChanges(member),
        library = _changedInLibrary(member.enclosingLibrary);

  /// Why [m]'s code cannot be translated as values, or null.
  static String? of(Member m, DartType Function(Expression) typeOf) {
    final h = _AliasHazard(m, typeOf);
    final f = m.function;
    if (f == null) return null;
    f.accept(h.order);
    f.accept(h);
    for (final (v, at) in h.bound) {
      if (h._changedAfter(v, at)) {
        return 'a collection named twice while it changes in place';
      }
    }
    return h.found;
  }

  final _Order order = _Order();

  /// Each alias bound, and where.
  final List<(VariableDeclaration, TreeNode)> bound = [];

  /// Whether what [v] names may change in place while [v] still names it:
  /// [v] itself anywhere, its roots after [at] within [v]'s scope, or
  /// either from a closure.
  bool _changedAfter(VariableDeclaration v, TreeNode at) {
    if (changed.contains(v)) return true;
    final roots = aliases[v] ?? const {};
    bool hits(Object r) => r == v || roots.contains(r) || (aliases[r]?.any(roots.contains) ?? false);
    if (order.inClosures.any(hits)) return true;
    final scope = v.parent;
    final from = order.at[at];
    final to = scope == null ? null : order.end[scope];
    if (from == null || to == null) return true;
    for (final (o, r) in order.changes) {
      if (o > from && o < to && hits(r)) return true;
    }
    for (final (o, m) in order.calls) {
      if (o > from && o < to && _reachedChanges(m).any(hits)) return true;
    }
    return false;
  }

  final Member member;
  final DartType Function(Expression) typeOf;
  final Set<Object> changed;
  final Set<Object> library;
  final Map<VariableDeclaration, Set<Object>> aliases = {};
  String? found;

  Set<Object> _named(Expression e, DartType t) =>
      _changeable(t) ? _rootsOf(e, aliases) : const {};

  void _bind(VariableDeclaration v, Expression e, {required TreeNode at}) {
    final roots = _named(e, v.type);
    if (roots.isEmpty) return;
    aliases[v] = {...?aliases[v], ...roots};
    if (_sameAs(v, member.enclosingLibrary, member.enclosingClass) != null) return;
    // A for loop's iterator; the loop is checked as a walk.
    if (v.name?.startsWith(':sync-for-iterator') ?? false) return;
    bound.add((v, at));
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (node.initializer case final e?) _bind(node, e, at: node);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitVariableSet(VariableSet node) {
    _bind(node.variable, node.value, at: node);
    super.visitVariableSet(node);
  }

  void _stored(Member target, Expression value, DartType t) {
    final roots = _named(value, t);
    if (roots.isEmpty) return;
    if (library.contains(target) || roots.any(changed.contains)) {
      found ??= 'a collection stored where it changes in place';
    }
  }

  @override
  void visitInstanceSet(InstanceSet node) {
    _stored(node.interfaceTarget, node.value, node.interfaceTarget.setterType);
    super.visitInstanceSet(node);
  }

  @override
  void visitStaticSet(StaticSet node) {
    final t = node.target;
    if (t is Field) _stored(t, node.value, t.type);
    super.visitStaticSet(node);
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    final e = node.expression;
    if (e != null) {
      final roots = _named(e, typeOf(e));
      if (roots.any((r) => r is Field && library.contains(r))) {
        found ??= 'a collection returned that changes in place';
      }
    }
    final was = returning;
    returning = true;
    super.visitReturnStatement(node);
    returning = was;
  }

  /// Whether the code visited is what a method returns, after which none
  /// of its locals is read again.
  bool returning = false;

  void _given(Arguments args, Member callee) {
    // A local handed over as the method returns, to a callee that changes
    // none of its parameters in place, is never seen through two names.
    final given = [...args.positional, for (final n in args.named) n.value];
    if ((returning ? callee.function : null) case final f?) {
      final params = {...f.positionalParameters, ...f.namedParameters};
      final seen = <Object>{};
      final once = given.every((a) => _rootsOf(a, aliases).every(seen.add));
      if (once && !_reachedChanges(callee).any(params.contains)) return;
    }
    for (final a in given) {
      if (_named(a, typeOf(a)).any(changed.contains)) {
        found ??= 'a collection given away while it changes in place';
      }
    }
  }

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    if (!_sdk(node.interfaceTarget) ||
        const {'[]=', 'add', 'insert', 'addAll', 'putIfAbsent', 'update'}
            .contains(node.name.text)) {
      _given(node.arguments, node.interfaceTarget);
    }
    // A loop's iterator moved on while its collection changes in place.
    if (node.name.text == 'forEach' && _sdk(node.interfaceTarget)) {
      final roots = _rootsOf(node.receiver, aliases);
      final f = node.arguments.positional.firstOrNull;
      if (f is FunctionExpression && _changesWithin(f.function.body, roots)) {
        found ??= 'a collection changed while it is walked';
      }
    }
    super.visitInstanceInvocation(node);
  }

  @override
  void visitStaticInvocation(StaticInvocation node) {
    if (!_sdk(node.target)) _given(node.arguments, node.target);
    super.visitStaticInvocation(node);
  }

  @override
  void visitConstructorInvocation(ConstructorInvocation node) {
    if (!_sdk(node.target)) _given(node.arguments, node.target);
    super.visitConstructorInvocation(node);
  }

  @override
  void visitListLiteral(ListLiteral node) {
    for (final e in node.expressions) {
      if (_named(e, typeOf(e)).any(changed.contains)) {
        found ??= 'a collection held in another while it changes in place';
      }
    }
    super.visitListLiteral(node);
  }

  @override
  void visitForInStatement(ForInStatement node) {
    if (_changesWithin(node.body, _rootsOf(node.iterable, aliases))) {
      found ??= 'a collection changed while it is walked';
    }
    super.visitForInStatement(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    final c = node.condition;
    if (c is InstanceInvocation && c.name.text == 'moveNext') {
      final roots = _rootsOf(c.receiver, aliases);
      if (_changesWithin(node.body, roots)) {
        found ??= 'a collection changed while it is walked';
      }
    }
    super.visitForStatement(node);
  }

  /// Whether [body] changes in place what [roots] name, itself or through
  /// the members it calls.
  bool _changesWithin(TreeNode? body, Set<Object> roots) {
    if (body == null || !roots.any(changed.contains)) return false;
    final v = _InPlaceChanges();
    body.accept(v);
    final reached = {
      ...v.roots,
      for (final m in v.calls) ..._reachedChanges(m),
    };
    return roots.any(reached.contains);
  }
}
