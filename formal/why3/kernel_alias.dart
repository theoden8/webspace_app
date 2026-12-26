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
    case StaticGet(:final target) when target is Field && !_inAsync(v):
      if (!target.isFinal && !target.name.isPrivate) return null;
      root = target;
    case InstanceGet(receiver: ThisExpression(), :final interfaceTarget)
        when interfaceTarget is Field &&
            interfaceTarget.enclosingClass == cls &&
            !_inAsync(v):
      if (!interfaceTarget.isFinal && !interfaceTarget.name.isPrivate) return null;
      root = interfaceTarget;
    default:
      return null;
  }
  return _assignedIn(lib).contains(root) ? null : init;
}

/// Whether [v] is a local of an async body, where a field may name another
/// collection after an await than before.
bool _inAsync(VariableDeclaration v) {
  for (TreeNode? n = v.parent; n != null; n = n.parent) {
    if (n is FunctionNode) return n.asyncMarker != AsyncMarker.Sync;
  }
  return false;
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
    // A local of a wider type holds its value as that type: not a name for it.
    if (init == null || type(v.type) != type(typeOf(init))) return null;
    final p = place(init);
    if (p == null) return null;
    return names[v] = p;
  }
}

/// `(m[k] ??= <empty>).add(x)` or `(m[k] ??= {})[i] = x`: the map whose
/// entry for the key the change makes or grows, and the key, or null.
({Expression map, Expression key})? _entryAdd(InstanceInvocation e) {
  final arity = switch (e.name.text) { 'add' => 1, '[]=' => 2, _ => 0 };
  if (arity == 0 || e.arguments.positional.length != arity || e.receiver is! Let) {
    return null;
  }
  final named = <VariableDeclaration, Expression>{};
  Expression resolve(Expression x) => switch (x) {
        VariableGet(:final variable) when named.containsKey(variable) =>
          resolve(named[variable]!),
        _ => x,
      };
  bool same(Expression a, Expression b) =>
      (a is VariableGet && b is VariableGet && a.variable == b.variable) ||
      switch ((resolve(a), resolve(b))) {
        (VariableGet(variable: final x), VariableGet(variable: final y)) => x == y,
        (InstanceGet(receiver: ThisExpression(), interfaceTarget: final x),
            InstanceGet(receiver: ThisExpression(), interfaceTarget: final y)) =>
          x == y,
        (StaticGet(target: final x), StaticGet(target: final y)) => x == y,
        (IntLiteral(value: final x), IntLiteral(value: final y)) => x == y,
        (StringLiteral(value: final x), StringLiteral(value: final y)) => x == y,
        _ => false,
      };
  var r = e.receiver;
  while (r is Let) {
    final v = r.variable;
    final init = v.initializer;
    if (init is InstanceInvocation &&
        init.name.text == '[]' &&
        r.body is ConditionalExpression) {
      final c = r.body as ConditionalExpression;
      if (c.condition case EqualsNull(expression: VariableGet(variable: final t))
          when t == v &&
              c.otherwise is VariableGet &&
              (c.otherwise as VariableGet).variable == v) {
        if (c.then case Let(variable: final made, body: Let(variable: final put, body: VariableGet(variable: final back)))
            when back == made &&
                _isEmptyCollection(made.initializer) &&
                put.initializer is InstanceInvocation) {
          final set = put.initializer as InstanceInvocation;
          final given = set.arguments.positional.lastOrNull;
          if (set.name.text == '[]=' &&
              same(set.receiver, init.receiver) &&
              same(set.arguments.positional[0], init.arguments.positional[0]) &&
              given is VariableGet &&
              given.variable == made) {
            return (map: resolve(init.receiver), key: resolve(init.arguments.positional[0]));
          }
        }
      }
      return null;
    }
    if (init == null) return null;
    named[v] = init;
    r = r.body;
  }
  return null;
}

/// An empty list, set or map literal, as Kernel writes one.
bool _isEmptyCollection(Expression? e) =>
    _isEmptyList(e) ||
    (e is SetLiteral && e.expressions.isEmpty) ||
    (e is MapLiteral && e.entries.isEmpty) ||
    switch (e) {
      BlockExpression(
        body: Block(statements: [VariableDeclaration(initializer: ConstructorInvocation(:final target, :final arguments)) && final v]),
        value: VariableGet(:final variable)
      ) =>
        variable == v &&
            arguments.positional.isEmpty &&
            arguments.named.isEmpty &&
            const {'_Set', 'LinkedHashSet', '_GrowableList', '_Map', 'LinkedHashMap'}
                .contains(target.enclosingClass.name),
      _ => false,
    };

/// What a change in place through [e] reaches.
Set<Object> _changedRoots(Expression e) =>
    {?_changedRoot(e), ..._rootsOf(e, const <VariableDeclaration, Set<Object>>{})};

/// What an await may change: anything.
const Object _awaited = #awaited;

/// The calls that change their receiver in place.
const _inPlace = {
  ..._Changes._mutators,
  'write', 'writeln', 'writeCharCode', 'writeAll',
};

/// The calls of a collection that answer a new one, not a view of it.
const _fresh = {
  'toList', 'toSet', 'sublist', '+', 'toString', 'join', 'toBytes',
};

bool _sdk(Member m) => m.enclosingLibrary.importUri.isScheme('dart');

/// What can be changed in place: an SDK class that is not a value
/// (a string, a number, a bool, a type, null).
/// Whether [p] changes its parameter [v] in place where no other name it
/// reads could be the same collection: no other parameter, nothing read of an
/// object, and nothing it calls changes anything in place. The change is then
/// the method's own copy's, as far as what the method reads goes; its caller
/// gives it no collection it reads again (`_AliasHazard`), and code not seen
/// is refused with it in `procedure`.
bool _changedAlone(Procedure p, VariableDeclaration v) {
  final fn = p.function;
  if ([...fn.positionalParameters, ...fn.namedParameters].any((o) => o != v && _changeable(o.type))) return false;
  var alone = true;
  p.function.body?.accept(_Visit((n) {
    switch (n) {
      case InstanceGet(:final interfaceTarget) when _changeable(interfaceTarget.getterType):
        alone = false;
      case StaticGet(:final target) when _changeable(target.getterType):
        alone = false;
      case InstanceInvocation(:final interfaceTarget) when !_sdk(interfaceTarget) && _reachedChanges(interfaceTarget).isNotEmpty:
        alone = false;
      case StaticInvocation(:final target) when !_sdk(target) && _reachedChanges(target).isNotEmpty:
        alone = false;
      case FunctionInvocation() || ThisExpression():
        alone = false;
    }
  }));
  return alone;
}

bool _changeable(DartType t) => t is InterfaceType && _changeableClass(t.classNode);

bool _isIteratorClass(Class? c) =>
    c != null && c.name == 'Iterator' && c.enclosingLibrary.importUri.isScheme('dart');

bool _isIterator(DartType t) => t is InterfaceType && _isIteratorClass(t.classNode);

/// Whether objects of [c] can be changed in place, and so what its members
/// answer can be a view of the receiver.
bool _changeableClass(Class? c) {
  if (c == null) return false;
  if (!c.enclosingLibrary.importUri.isScheme('dart')) return false;
  if (c.isEnum) return false;
  // A timer, a subscription, a completer, a file, a pointer: handles whose
  // every read answers any value, so no value of theirs is kept to go
  // stale.
  if (_opaque(c)) return false;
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
      if (interfaceTarget.name.text == 'current' && _isIteratorClass(interfaceTarget.enclosingClass)) {
        return _rootsOf(receiver, aliases);
      }
      return _sdk(interfaceTarget) && _changeableClass(interfaceTarget.enclosingClass)
          ? _rootsOf(receiver, aliases)
          : {};
    case InvocationExpression(:final arguments)
        when _keepsGivenTo(e) != null:
      return {
        for (final a in [...arguments.positional, for (final n in arguments.named) n.value])
          ..._rootsOf(a, aliases),
        if (e case InstanceInvocation(:final receiver)) ..._rootsOf(receiver, aliases),
      };
    case InstanceInvocation(:final name, :final interfaceTarget, :final receiver):
      if (_fresh.contains(name.text) ||
          !_sdk(interfaceTarget) ||
          !_changeableClass(interfaceTarget.enclosingClass)) {
        return {};
      }
      return _rootsOf(receiver, aliases);
    case NullCheck(:final operand) || AsExpression(:final operand):
      return _rootsOf(operand, aliases);
    // A collection holding another is a way to reach it.
    case ListLiteral(:final expressions) || SetLiteral(:final expressions):
      return {for (final x in expressions) ..._rootsOf(x, aliases)};
    case MapLiteral(:final entries):
      return {for (final x in entries) ..._rootsOf(x.value, aliases)};
    case RecordLiteral(:final positional, :final named):
      return {
        for (final x in positional) ..._rootsOf(x, aliases),
        for (final x in named) ..._rootsOf(x.value, aliases),
      };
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

/// The app's member [e] calls, where it may keep what it is given ([_keepsGiven]);
/// what it answers may then be what it was given.
TypeEnvironment? _aliasEnv;

Member? _keepsGivenTo(Expression e) {
  final env = _aliasEnv;
  if (env == null) return null;
  final target = switch (e) {
    StaticInvocation(:final target) => target,
    ConstructorInvocation(:final target) => target,
    InstanceInvocation(:final interfaceTarget) => interfaceTarget,
    _ => null,
  };
  if (target == null || _sdk(target) || !_keepsGiven(target, env)) return null;
  return target;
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
  _InPlaceChanges(this.context, {this.member});

  final Member? member;

  final StaticTypeContext? context;
  final Set<Object> roots = {};
  final Set<Member> calls = {};

  /// The type of each collection changed in place, as its code names it,
  /// its type parameters erased: whatever the name it was reached by.
  final List<DartType> changedTypes = [];

  /// The member's own parameters of a generic type it changes in place:
  /// what each changes is what its callers give it.
  final Set<VariableDeclaration> changedGiven = {};

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    if (_inPlace.contains(node.name.text) && _sdk(node.interfaceTarget)) {
      roots.addAll(_changedRoots(node.receiver));
      final at = context;
      final given = _givenParameter(node.receiver, member);
      if (given != null) {
        changedGiven.add(given);
      } else if (!_madeHereAlone(node.receiver, member)) {
        changedTypes.add(at == null ? const DynamicType() : _erased(node.receiver.getStaticType(at)));
      }
    }
    if (!_sdk(node.interfaceTarget)) calls.add(node.interfaceTarget);
    super.visitInstanceInvocation(node);
  }

  @override
  void visitStaticInvocation(StaticInvocation node) {
    if (!_sdk(node.target)) calls.add(node.target);
    if (_isUnawaited(node.target)) roots.add(_awaited);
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

  // A function value's code is not seen, nor is the rest of a future left
  // unawaited: either may change anything.
  @override
  void visitFunctionInvocation(FunctionInvocation node) {
    if (!_givenSeenCode(node)) roots.add(_awaited);
    super.visitFunctionInvocation(node);
  }
}

/// Whether [node] calls a parameter of a local function that only this
/// method's own calls reach, each giving it a function written here: what it
/// runs is code this method's walk already visits where it is written.
bool _givenSeenCode(FunctionInvocation node) {
  if (node.receiver case VariableGet(variable: VariableDeclaration(parent: FunctionNode(parent: final FunctionDeclaration local)) && final variable)) {
    final at = local.function.positionalParameters.indexOf(variable);
    final scope = local.parent;
    if (at < 0 || scope == null) return false;
    var seen = true;
    scope.accept(_Visit((n) {
      switch (n) {
        case VariableSet(variable: final set) when set == variable:
          seen = false;
        case VariableGet(:final variable) when variable == local.variable:
          seen = false;
        case LocalFunctionInvocation(:final variable, :final arguments) when variable == local.variable:
          if (arguments.positional.length <= at || arguments.positional[at] is! FunctionExpression) seen = false;
      }
    }));
    return seen;
  }
  return false;
}

final _directChanges = Expando<_InPlaceChanges>();
final _libraryChanges = Expando<Set<Object>>();

_InPlaceChanges _changesOf(Member m) {
  final known = _directChanges[m];
  if (known != null) return known;
  final env = _aliasEnv;
  final v = _InPlaceChanges(env == null ? null : StaticTypeContext(m, env), member: m);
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
    // A call runs whichever class's member the object has, and a method with
    // no body is code not seen: the app's own interfaces are implemented by
    // code outside what is compiled here, while a package's classes below
    // it are all compiled. A getter is taken to change nothing, as the
    // translation reads one.
    if (next is Procedure && !next.isGetter && next.function.body == null && !_sdk(next) &&
        (_appOwn(next) || next.enclosingClass == null || _overrides(next.enclosingClass!, next.name).isEmpty)) {
      out.add(_awaited);
    }
    if (next.enclosingClass case final c? when next.isInstanceMember && !_sdk(next)) {
      todo.addAll(_overrides(c, next.name));
    }
    final c = _changesOf(next);
    out.addAll(c.roots);
    todo.addAll(c.calls);
  }
  return out;
}

/// Whether [m] is the app's own, or code not in a package; a package's
/// classes are compiled whole, the app's interfaces are not.
bool _appOwn(Member m) {
  final u = m.enclosingLibrary.importUri;
  return !u.isScheme('package') || u.pathSegments.first == 'webspace';
}

/// The members named [name] of the classes below [c], at any depth.
List<Member> _overrides(Class c, Name name) => [
      for (final k in _below(c)) ...[
        ...k.members.where((m) => m.isInstanceMember && m.name == name),
        ..._overrides(k, name),
      ],
    ];

/// The parameter of [m] of a type naming a type parameter that [receiver]
/// reads, through the front end's own lets.
VariableDeclaration? _givenParameter(Expression receiver, Member? m) {
  final f = m?.function;
  if (f == null) return null;
  var e = receiver;
  for (;;) {
    switch (e) {
      case NullCheck(:final operand) || AsExpression(:final operand):
        e = operand;
      case VariableGet(variable: VariableDeclaration(isFinal: true, name: null, initializer: final init?)):
        e = init;
      case VariableGet(variable: final v)
          when (f.positionalParameters.contains(v) || f.namedParameters.contains(v)) && _namesTypeParameter(v.type):
        return v;
      default:
        return null;
    }
  }
}

bool _namesTypeParameter(DartType t) => switch (t) {
      TypeParameterType() || StructuralParameterType() || IntersectionType() => true,
      InterfaceType(:final typeArguments) => typeArguments.any(_namesTypeParameter),
      _ => false,
    };

/// The types of the collections [lib]'s code changes in place, by
/// whatever name: a parameter of a generic type by what each of the app's
/// calls gives it, a tear-off of its member by the parameter's type.
List<DartType> _changedThrough(Library lib) => _throughTypes[lib] ??= () {
      final given = _changedGivenIn(lib);
      final c = lib.enclosingComponent;
      if (given.isEmpty || c == null) return _changedTypesIn(lib);
      final members = [
        for (final l in c.libraries)
          if (!l.importUri.isScheme('dart')) ...[...l.members, for (final k in l.classes) ...k.members],
      ];
      // A call that gives such a parameter one of its own member's makes
      // that one given too, until no call adds one.
      for (var size = -1; size != given.length;) {
        size = given.length;
        for (final m in members) {
          _givenAt(m, given);
        }
      }
      return [..._changedTypesIn(lib), for (final m in members) ..._givenAt(m, given)];
    }();
final _throughTypes = Expando<List<DartType>>();

Set<VariableDeclaration> _changedGivenIn(Library lib) => {
      for (final m in [...lib.members, for (final c in lib.classes) ...c.members])
        ..._changesOf(m).changedGiven,
    };

/// What [m]'s calls give to the parameters in [given], by type.
List<DartType> _givenAt(Member m, Set<VariableDeclaration> given) {
  final env = _aliasEnv;
  if (env == null) return const [DynamicType()];
  final at = StaticTypeContext(m, env);
  final out = <DartType>[];
  // What an argument gives: a parameter of [m]'s own of a generic type is
  // given in turn, a collection [m] makes and gives only here is changed
  // by no other name, anything else is changed as its type says.
  void give(Expression e, Member target, VariableDeclaration p) {
    final own = _givenParameter(e, m);
    if (own != null) {
      given.add(own);
    } else if (!_madeToGive(e, m) || (_keepsGiven(target, env) && !_onlyChangedThere(target, p))) {
      out.add(_erased(e.getStaticType(at)));
    }
  }
  void args(Member target, Arguments a) {
    final f = target.function;
    if (f == null) return;
    for (final (i, p) in f.positionalParameters.indexed) {
      if (given.contains(p) && i < a.positional.length) give(a.positional[i], target, p);
    }
    for (final p in f.namedParameters) {
      if (!given.contains(p)) continue;
      for (final n in a.named) {
        if (n.name == p.name) give(n.value, target, p);
      }
    }
  }
  void torn(Member target) {
    final f = target.function;
    for (final p in [...?f?.positionalParameters, ...?f?.namedParameters]) {
      if (given.contains(p)) out.add(const DynamicType());
    }
  }
  m.accept(_Visit((n) {
    switch (n) {
      case StaticInvocation(:final target, :final arguments):
        args(target, arguments);
      case ConstructorInvocation(:final target, :final arguments):
        args(target, arguments);
      case InstanceInvocation(:final interfaceTarget, :final arguments):
        for (final t in [interfaceTarget, if (interfaceTarget.enclosingClass case final k?) ..._overrides(k, interfaceTarget.name)]) {
          args(t, arguments);
        }
      case SuperMethodInvocation(:final interfaceTarget, :final arguments):
        args(interfaceTarget, arguments);
      case StaticTearOff(:final target):
        torn(target);
      case InstanceTearOff(:final interfaceTarget):
        torn(interfaceTarget);
      case ConstructorTearOff(:final target):
        torn(target);
    }
  }));
  if (m case Constructor(:final initializers)) {
    for (final i in initializers) {
      if (i case SuperInitializer(:final target, :final arguments)) args(target, arguments);
      if (i case RedirectingInitializer(:final target, :final arguments)) args(target, arguments);
    }
  }
  return out;
}

/// The types of what any member of [lib] changes in place.
List<DartType> _changedTypesIn(Library lib) => _libraryTypes[lib] ??= [
      for (final m in [...lib.members, for (final c in lib.classes) ...c.members])
        ..._changesOf(m).changedTypes,
    ];
final _libraryTypes = Expando<List<DartType>>();

/// Whether [receiver] names a collection [m] makes itself and hands to no
/// other code while it changes: a local made by a literal or a factory of
/// the SDK, never set again, read only as the receiver of the SDK's members
/// that answer no view of it, the collection a loop runs over, or the value
/// of the block a collection literal is lowered to. No other name can reach it, so a change to it is no
/// change to a collection kept anywhere.
bool _madeHereAlone(Expression receiver, Member? m) {
  var e = receiver;
  for (;;) {
    if (e case NullCheck(:final operand) || AsExpression(:final operand)) {
      e = operand;
    } else {
      break;
    }
  }
  if (e is! VariableGet || m == null) return false;
  final v = e.variable;
  if (!_madeHereInit(v.initializer)) return false;
  var alone = true;
  var returned = false;
  // Whether code may run after the member answers: a closure that reads
  // the collection, or a finally block.
  var inClosure = false;
  m.accept(_Visit((n) {
    switch (n) {
      case TryFinally():
        inClosure = true;
      case VariableSet(:final variable) when variable == v:
        alone = false;
      case VariableGet(:final variable) when variable == v:
        if (_inClosureOf(n, m)) inClosure = true;
        final used = switch (n.parent) {
          InstanceInvocation(:final receiver, :final interfaceTarget, :final name) =>
            receiver == n && _sdk(interfaceTarget) && _noView(name.text),
          InstanceGet(:final receiver, :final interfaceTarget, :final name) =>
            receiver == n && _sdk(interfaceTarget) && _noView(name.text),
          ForInStatement(:final iterable) => iterable == n,
          // A collection literal's lowering: changed by the block's own
          // statements, then answered once, so no other name sees a change.
          BlockExpression(:final value, :final body) => value == n && v.parent == body,
          _ => false,
        };
        if (used) break;
        // Else handed on only as the member answers, so long as no change of
        // it follows in what it answers.
        final answered = _returnedIn(n);
        if (answered == null) {
          alone = false;
          break;
        }
        returned = true;
        answered.accept(_Visit((x) {
          if (x case InstanceInvocation(:final name, :final receiver)
              when _inPlace.contains(name.text) && _changedRoot(receiver) == v) {
            alone = false;
          }
        }));
    }
  }));
  return alone && !(returned && inClosure);
}

/// The expression of the return statement [n] is in, outside any closure.
Expression? _returnedIn(TreeNode n) {
  for (TreeNode? p = n.parent; p != null; p = p.parent) {
    if (p is FunctionNode) return null;
    if (p is ReturnStatement) return p.expression;
  }
  return null;
}

bool _inClosureOf(TreeNode n, Member m) {
  for (TreeNode? p = n.parent; p != null && p != m; p = p.parent) {
    if (p is FunctionNode && p.parent is! Member) return true;
  }
  return false;
}

/// Whether the SDK's collection member [name] answers no view of its
/// receiver: a value, an element, or a new collection.
bool _noView(String name) =>
    _inPlace.contains(name) || _fresh.contains(name) || _answersNoView.contains(name);

const _answersNoView = {
  'contains', 'containsKey', 'containsValue', 'length', 'isEmpty', 'isNotEmpty',
  '[]', 'first', 'last', 'single', 'elementAt', 'indexOf', 'lastIndexOf',
  'firstWhere', 'lastWhere', 'singleWhere', 'any', 'every', 'fold', 'reduce',
  'forEach', 'difference', 'intersection', 'union', 'lookup', 'hashCode', '==',
};

/// Whether [callee] hands its parameter [p] to no other code: each read of
/// it, in its closures too, is the receiver of the SDK's members that answer
/// no view of it, or a cascade on it whose value is dropped.
bool _onlyChangedThere(Member callee, VariableDeclaration p) {
  final names = {p};
  var stays = true;
  callee.accept(_Visit((n) {
    if (n case VariableGet(:final variable) when names.contains(variable)) {
      stays = stays &&
          switch (n.parent) {
            InstanceInvocation(:final receiver, :final interfaceTarget, :final name) =>
              receiver == n && _sdk(interfaceTarget) && _noView(name.text),
            InstanceGet(:final receiver, :final interfaceTarget, :final name) =>
              receiver == n && _sdk(interfaceTarget) && _noView(name.text),
            final VariableDeclaration d when d.initializer == n && d.isFinal && d.name == null => names.add(d) || true,
            final BlockExpression b when b.value == n => _dropped(b),
            _ => false,
          };
    }
  }));
  return stays;
}

/// Whether the value of [e] goes nowhere: a statement's, or what a function
/// that answers nothing answers.
bool _dropped(Expression e) {
  TreeNode at = e;
  for (;;) {
    final up = at.parent;
    if ((up is Let && up.body == at) || (up is BlockExpression && up.value == at)) {
      at = up!;
    } else {
      break;
    }
  }
  return switch (at.parent) {
    ExpressionStatement() => true,
    ReturnStatement(parent: FunctionNode(returnType: VoidType())) => true,
    _ => false,
  };
}

/// Whether [e] is a collection [m] makes and reads nowhere else, so a call
/// it is given to that hands it to no other code holds the only name for it.
bool _madeToGive(Expression e, Member m) {
  if (e is! VariableGet) return false;
  final v = e.variable;
  final made = switch (v.initializer) {
    BlockExpression(value: VariableGet(:final variable), :final body) =>
      body.statements.firstOrNull == variable && _madeHereInit(variable.initializer),
    final init => _madeHereInit(init),
  };
  if (!made) return false;
  var reads = 0;
  var set = false;
  m.accept(_Visit((n) {
    if (n case VariableGet(:final variable) when variable == v) reads++;
    if (n case VariableSet(:final variable) when variable == v) set = true;
  }));
  return reads == 1 && !set;
}

bool _madeHereInit(Expression? e) => switch (e) {
      ListLiteral() || SetLiteral() || MapLiteral() => true,
      ConstructorInvocation(:final target) => _sdk(target),
      StaticInvocation(:final target) => _sdk(target) && target.isFactory,
      _ => false,
    };

/// [t] with each type parameter read as any type: two classes' parameters
/// may name one type when they run.
DartType _erased(DartType t) => switch (t) {
      InterfaceType(:final classNode, :final typeArguments, :final declaredNullability) =>
        InterfaceType(classNode, declaredNullability, [for (final a in typeArguments) _erased(a)]),
      TypeParameterType() || StructuralParameterType() || IntersectionType() => const DynamicType(),
      _ => t,
    };

/// Whether a collection of type [held] may be one changed in place where
/// its code names it at [changed].
bool _mayBe(DartType changed, DartType held) {
  final env = _aliasEnv;
  if (env == null) return true;
  final c = _erased(changed.extensionTypeErasure);
  final h = _erased(held.extensionTypeErasure);
  return switch ((c, h)) {
    (NullType() || NeverType() || FunctionType(), _) || (_, NullType() || NeverType() || FunctionType()) => false,
    (InterfaceType(), InterfaceType()) => env.isSubtypeOf(c, h) || env.isSubtypeOf(h, c),
    _ => true,
  };
}

bool _sdkClass(Class c) => c.enclosingLibrary.importUri.isScheme('dart');

bool _iterableClass(Class c) => const {'Iterable', 'List', 'Set', 'Map', 'MapEntry'}.contains(c.name);

/// The classes of the SDK whose objects never change.
const _valueClasses = {'String', 'int', 'double', 'num', 'bool', 'Duration', 'DateTime', 'Uri', 'RegExp', 'Symbol', 'Type', 'BigInt'};

/// The types of the collections running [m] may change in place, through
/// the app's members it calls too; code not seen may change any.
List<DartType> _reachedTypes(Member m) => _reachedTypesOf[m] ??= () {
  final seen = <Member>{};
  final out = <DartType>[];
  final todo = [m];
  while (todo.isNotEmpty) {
    final next = todo.removeLast();
    if (!seen.add(next)) continue;
    if (next is Procedure && !next.isGetter && next.function.body == null && !_sdk(next) &&
        (_appOwn(next) || next.enclosingClass == null || _overrides(next.enclosingClass!, next.name).isEmpty)) {
      out.add(const DynamicType());
    }
    if (next.enclosingClass case final c? when next.isInstanceMember && !_sdk(next)) {
      todo.addAll(_overrides(c, next.name));
    }
    final c = _changesOf(next);
    out.addAll(c.changedTypes);
    // What a generic parameter changes is whatever its callers give it.
    if (c.changedGiven.isNotEmpty || c.roots.contains(_awaited)) out.add(const DynamicType());
    todo.addAll(c.calls);
  }
  return out;
}();
final _reachedTypesOf = Expando<List<DartType>>();

/// Whether a change in place to a collection named at type [changed] may
/// change a value of type [kind]: the collection itself, or one it holds.
/// A lazy iterable may be a view of any collection, and typed data a view
/// of the same bytes at another type; an object of the app's own classes
/// may hold anything.
bool _touches(DartType changed, DartType kind) {
  final c = _erased(changed.extensionTypeErasure);
  final k = _erased(kind.extensionTypeErasure);
  bool typed(Class x) => x.enclosingLibrary.importUri.toString() == 'dart:typed_data';
  return switch ((c, k)) {
    (_, NullType() || NeverType() || VoidType() || FunctionType()) => false,
    (_, RecordType(:final positional, :final named)) =>
      positional.any((t) => _touches(c, t)) || named.any((n) => _touches(c, n.type)),
    (_, InterfaceType(:final classNode, :final typeArguments)) when classNode.isEnum ||
        _valueClasses.contains(classNode.name) && _sdkClass(classNode) =>
      typeArguments.any((t) => _touches(c, t)),
    (InterfaceType(classNode: final cc), InterfaceType(classNode: final kc, :final typeArguments))
        when _sdkClass(kc) && (_changeable(k) || _iterableClass(kc)) =>
      (typed(kc) && typed(cc)) ||
          (kc.name == 'Iterable' && _changeable(c)) ||
          _mayBe(c, k) ||
          typeArguments.any((t) => _touches(c, t)),
    _ => true,
  };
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
  /// Each change, and whether it is made on a name itself rather than on
  /// what the name holds.
  final List<(int, Object, bool, Expression?)> changes = [];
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

  void _change(Object r, {bool direct = false, Expression? receiver}) =>
      _closures > 0 ? inClosures.add(r) : changes.add((_n, r, direct, receiver));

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
      final direct = node.receiver is VariableGet;
      for (final r in _changedRoots(node.receiver)) {
        _change(r, direct: direct, receiver: node.receiver);
      }
    }
    if (!_sdk(node.interfaceTarget)) _call(node.interfaceTarget);
    super.visitInstanceInvocation(node);
  }

  @override
  void visitStaticInvocation(StaticInvocation node) {
    if (!_sdk(node.target)) _call(node.target);
    super.visitStaticInvocation(node);
    // What the future does after its first await runs later, as any code.
    if (_isUnawaited(node.target)) _change(_awaited);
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
  void visitAwaitExpression(AwaitExpression node) {
    super.visitAwaitExpression(node);
    // Any code may run before an await answers.
    _change(_awaited);
  }

  @override
  void visitFunctionInvocation(FunctionInvocation node) {
    super.visitFunctionInvocation(node);
    // A function value is code the method cannot see.
    if (!_givenSeenCode(node)) _change(_awaited);
  }

  final List<(int, VariableDeclaration)> reads = [];
  final Set<VariableDeclaration> readInClosures = {};

  @override
  void visitVariableGet(VariableGet node) {
    _closures > 0 ? readInClosures.add(node.variable) : reads.add((_n, node.variable));
    super.visitVariableGet(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // A closure an eager SDK call runs before it returns is code in place.
    final inline = switch (node.parent?.parent) {
      InstanceInvocation(:final name, :final interfaceTarget) =>
        _sdk(interfaceTarget) && _eager.contains(name.text),
      _ => false,
    };
    if (!inline) _closures++;
    super.visitFunctionExpression(node);
    if (!inline) _closures--;
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    // A local function only called by name runs where it is called.
    if (_calledOnly(node)) {
      _local[node.variable] = node;
      at[node] = _n;
      end[node] = _n;
      return;
    }
    _closures++;
    super.visitFunctionDeclaration(node);
    _closures--;
  }

  final Map<VariableDeclaration, FunctionDeclaration> _local = {};
  final Set<FunctionDeclaration> _inlining = {};
  final Set<FunctionDeclaration> _asClosure = {};

  @override
  void visitLocalFunctionInvocation(LocalFunctionInvocation node) {
    at[node] = _n++;
    node.visitChildren(this);
    if (_local[node.variable] case final f?) {
      // Local functions that call each other run at any point of each
      // other's runs, as closures do.
      if (_inlining.add(f)) {
        f.function.accept(this);
        _inlining.remove(f);
      } else if (_asClosure.add(f)) {
        _closures++;
        f.function.accept(this);
        _closures--;
      }
    }
    end[node] = _n;
  }
}

/// Whether [f] is named only where it is called, never from its own body:
/// what it runs then runs at each of its calls, and nowhere else.
bool _calledOnly(FunctionDeclaration f) {
  final scope = f.parent;
  if (scope == null) return false;
  var only = true;
  scope.accept(_Visit((n) {
    if (n is VariableGet && n.variable == f.variable) only = false;
  }));
  f.function.accept(_Visit((n) {
    if (n is LocalFunctionInvocation && n.variable == f.variable) only = false;
  }));
  return only;
}

/// The SDK calls that run a closure they are given before they return,
/// and keep none of it.
const _eager = {
  'forEach', 'any', 'every', 'fold', 'reduce', 'firstWhere', 'lastWhere',
  'singleWhere', 'indexWhere', 'lastIndexWhere', 'removeWhere', 'retainWhere',
  'putIfAbsent', 'update', 'updateAll', 'sort',
};

/// The SDK calls that keep what they are given in their receiver.
const _stores = {'[]=', 'add', 'insert', 'addAll', 'putIfAbsent', 'update', 'addEntries'};

/// Whether an SDK store [name] keeps [a] itself: `addAll` keeps only the
/// elements, which can be changed in place only where they are
/// collections.
bool _keepsItself(String name, Expression a, DartType t) {
  if (name != 'addAll' && name != 'addEntries') return true;
  return t is InterfaceType &&
      t.typeArguments.any(_changeable);
}

final _keeps = Expando<bool>();

/// Whether [callee] may keep a collection it is given beyond the call: it
/// stores one of its parameters, or a local naming one, in a field, a
/// collection, a record or what it returns, hands it to a callee that keeps
/// it, or reads it in a closure. A member with no body, or one reached
/// again while it is asked, keeps it.
bool _keepsGiven(Member callee, TypeEnvironment env) {
  if (_sdk(callee)) return false;
  final known = _keeps[callee];
  if (known != null) return known;
  _keeps[callee] = true;
  final f = callee.function;
  if (f == null || (f.body == null && callee is! Constructor)) return true;
  final k = _Keeps({...f.positionalParameters, ...f.namedParameters},
      StaticTypeContext(callee, env), env);
  callee.accept(k);
  return _keeps[callee] = k.keeps;
}

/// See [_keepsGiven].
class _Keeps extends RecursiveVisitor {
  _Keeps(this.names, this.ctx, this.env);

  final Set<VariableDeclaration> names;
  final StaticTypeContext ctx;
  final TypeEnvironment env;
  bool keeps = false;
  int _closures = 0;

  bool _names(Expression e) =>
      _changeable(e.getStaticType(ctx)) &&
      _rootsOf(e, const <VariableDeclaration, Set<Object>>{}).any(names.contains);

  void _kept(Expression? e) {
    if (e != null && _names(e)) keeps = true;
  }

  void _args(Arguments a, Member target) {
    if (!_keepsGiven(target, env)) return;
    [...a.positional, for (final n in a.named) n.value].forEach(_kept);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (node.initializer case final e? when _names(e)) names.add(node);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitVariableSet(VariableSet node) {
    if (_names(node.value)) names.add(node.variable);
    super.visitVariableSet(node);
  }

  @override
  void visitVariableGet(VariableGet node) {
    if (_closures > 0 && names.contains(node.variable)) keeps = true;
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

  @override
  void visitReturnStatement(ReturnStatement node) {
    _kept(node.expression);
    super.visitReturnStatement(node);
  }

  @override
  void visitYieldStatement(YieldStatement node) {
    _kept(node.expression);
    super.visitYieldStatement(node);
  }

  @override
  void visitInstanceSet(InstanceSet node) {
    _kept(node.value);
    super.visitInstanceSet(node);
  }

  @override
  void visitStaticSet(StaticSet node) {
    _kept(node.value);
    super.visitStaticSet(node);
  }

  @override
  void visitFieldInitializer(FieldInitializer node) {
    _kept(node.value);
    super.visitFieldInitializer(node);
  }

  @override
  void visitSuperInitializer(SuperInitializer node) {
    _args(node.arguments, node.target);
    super.visitSuperInitializer(node);
  }

  @override
  void visitRedirectingInitializer(RedirectingInitializer node) {
    _args(node.arguments, node.target);
    super.visitRedirectingInitializer(node);
  }

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    if (!_sdk(node.interfaceTarget)) {
      _args(node.arguments, node.interfaceTarget);
    } else if (_stores.contains(node.name.text)) {
      for (final a in node.arguments.positional) {
        if (_keepsItself(node.name.text, a, a.getStaticType(ctx))) _kept(a);
      }
    }
    super.visitInstanceInvocation(node);
  }

  @override
  void visitStaticInvocation(StaticInvocation node) {
    _args(node.arguments, node.target);
    super.visitStaticInvocation(node);
  }

  @override
  void visitConstructorInvocation(ConstructorInvocation node) {
    if (_sdk(node.target) && node.target.enclosingClass.name.startsWith('Unmodifiable')) {
      node.arguments.positional.forEach(_kept);
    } else {
      _args(node.arguments, node.target);
    }
    super.visitConstructorInvocation(node);
  }

  @override
  void visitListLiteral(ListLiteral node) {
    node.expressions.forEach(_kept);
    super.visitListLiteral(node);
  }

  @override
  void visitSetLiteral(SetLiteral node) {
    node.expressions.forEach(_kept);
    super.visitSetLiteral(node);
  }

  @override
  void visitMapLiteral(MapLiteral node) {
    for (final e in node.entries) {
      _kept(e.value);
    }
    super.visitMapLiteral(node);
  }

  @override
  void visitRecordLiteral(RecordLiteral node) {
    node.positional.forEach(_kept);
    for (final e in node.named) {
      _kept(e.value);
    }
    super.visitRecordLiteral(node);
  }
}

/// The first alias of [m]'s that the translation would not show, or null.
class _AliasHazard extends RecursiveVisitor {
  _AliasHazard(this.member, this.env)
      : _ctx = StaticTypeContext(member, env),
        changed = _reachedChanges(member),
        library = _changedInLibrary(member.enclosingLibrary);

  /// Why [m]'s code cannot be translated as values, or null.
  static String? of(Member m, TypeEnvironment env) {
    _aliasEnv = env;
    final h = _AliasHazard(m, env);
    final f = m.function;
    if (f == null) return null;
    // A method whose answer may be its object would alias its argument.
    if (m is Procedure && !m.isStatic && f.body != null && _answersThis(f.body!)) {
      return 'its own object answered';
    }
    m.accept(h.order);
    m.accept(h);
    for (final (v, at) in h.bound) {
      if (h._changedAfter(v, at) && !h._aloneAfter(v, at)) {
        return 'a collection named twice while it changes in place';
      }
    }
    for (final (roots, at, throughFields, kind) in h.kept) {
      if (h._readAfter(roots, at, throughFields: throughFields, kind: kind)) {
        return 'a collection kept by another and read again';
      }
    }
    return h.found;
  }

  final _Order order = _Order();

  /// Each alias bound, and where.
  final List<(VariableDeclaration, TreeNode)> bound = [];

  /// The other names of what a declaration binds, as it binds it; a name
  /// that takes it later is checked where it does.
  final Map<VariableDeclaration, Set<VariableDeclaration>> _holdersAt = {};

  /// Each store that made a local hold a collection, and what it holds.
  final Map<VariableDeclaration, List<(TreeNode, Set<Object>)>> _storesInto = {};

  static bool _encloses(TreeNode outer, TreeNode inner) {
    for (TreeNode? n = inner.parent; n != null; n = n.parent) {
      if (n == outer) return true;
    }
    return false;
  }

  /// Whether what [v] names may change in place while [v] still names it:
  /// [v] itself anywhere, its roots after [at] within [v]'s scope, or
  /// either from a closure.
  bool _changedAfter(VariableDeclaration v, TreeNode at) {
    if (changed.contains(v)) return true;
    final roots = aliases[v] ?? const {};
    bool hits(Object r) =>
        r == _awaited || r == v || roots.contains(r) || (aliases[r]?.any(roots.contains) ?? false);
    if (order.inClosures.any(hits)) return true;
    final scope = v.parent;
    // The value's own code runs before [v] names it.
    final from = switch (at) {
      VariableDeclaration(:final initializer?) => order.end[initializer],
      VariableSet(:final value) => order.end[value],
      _ => order.at[at],
    };
    final to = scope == null ? null : order.end[scope];
    if (from == null || to == null) return true;
    // A change made on a holder itself leaves what it holds as it was.
    bool hitsDirect(Object r) =>
        r == v || roots.contains(r) ||
        (aliases[r]?.any((x) => !(heldBy[r]?.contains(x) ?? false) && roots.contains(x)) ?? false);
    for (final (o, r, direct, _) in order.changes) {
      if (o > from && o < to && (direct ? hitsDirect(r) : hits(r))) return true;
    }
    for (final (o, m) in order.calls) {
      if (o > from && o < to && _reachedChanges(m).any(hits)) return true;
    }
    return false;
  }

  final Member member;
  final TypeEnvironment env;
  final StaticTypeContext _ctx;
  DartType typeOf(Expression e) => e.getStaticType(_ctx);
  final Set<Object> changed;
  final Set<Object> library;
  final Map<VariableDeclaration, Set<Object>> aliases = {};

  /// What a name reaches only because it holds it, never as itself.
  final Map<VariableDeclaration, Set<Object>> heldBy = {};
  String? found;

  // An iterator names what it walks, as its current element does.
  Set<Object> _named(Expression e, DartType t) =>
      _changeable(t) || _isIterator(t) ? _rootsOf(e, aliases) : const {};

  void _bind(VariableDeclaration v, Expression e, {required TreeNode at}) {
    final roots = _named(e, v.type);
    if (roots.isEmpty) return;
    // Another name of a holder holds what it holds, no more.
    final held = switch (e) {
      VariableGet(:final variable) => heldBy[variable] ?? const <Object>{},
      _ => const <Object>{},
    };
    final had = aliases[v] ?? const <Object>{};
    final itself = {...had.difference(heldBy[v] ?? const {}), ...roots.difference(held)};
    aliases[v] = {...had, ...roots};
    heldBy[v] = aliases[v]!.difference(itself);
    if (_sameAs(v, member.enclosingLibrary, member.enclosingClass) != null) return;
    // A for loop's iterator; the loop is checked as a walk.
    if (v.name?.startsWith(':sync-for-iterator') ?? false) return;
    // A map's value changed through its own name, written back at its key.
    if (at == v && bucketOf(v) != null) return;
    // A holder whose store takes the value [v]'s whole scope is part of
    // takes it once [v] is gone, as the translation does.
    bool storedAfter(VariableDeclaration u) =>
        (heldBy[u] ?? const {}).containsAll(aliases[u]!.intersection(roots)) &&
        (_storesInto[u] ?? const []).every((st) => !st.$2.any(roots.contains) || _encloses(st.$1, v));
    _holdersAt[v] = {
      for (final MapEntry(:key, :value) in aliases.entries)
        if (key != v && value.any(roots.contains) && !storedAfter(key)) key,
    };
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

  /// What this method's code hands to a place that keeps it beyond the
  /// call (a field, a collection, a record, a callee that keeps what it is
  /// given), and where: each a local or parameter read nowhere after.
  final List<(Set<Object>, TreeNode, bool, DartType)> kept = [];

  void _keep(Expression e, TreeNode at, {Library? keeper, bool throughFields = true}) {
    final roots = _named(e, typeOf(e));
    if (roots.isEmpty) return;
    // A field's collection shared with another holder: a copy shows it
    // while neither changes it in place.
    // A change in place in either library to a collection of a type the
    // field's could be, by whatever name it reaches it.
    final changed = [..._changedThrough(member.enclosingLibrary), if (keeper != null) ..._changedThrough(keeper)];
    bool shared(Field r) => changed.any((t) => _mayBe(t, r.type));
    if (roots.any((r) => r is Field && shared(r))) {
      found ??= 'a collection of a field kept by another';
      return;
    }
    kept.add((roots, at, throughFields, typeOf(e)));
  }

  /// Whether a collection [kept] at [at] may change in place after it,
  /// anywhere, while it is read again by the name it was kept from: after
  /// [at] in its scope, in a loop around [at], or in a closure.
  bool _readAfter(Set<Object> roots, TreeNode at, {required bool throughFields, required DartType kind}) {
    final after = order.end[at];
    if (after == null) return true;
    // What reaches the kept collection: its own names, or the holder's
    // field it is now in.
    bool hits(Object r) =>
        r == _awaited || (throughFields && r is Field) || roots.contains(r) || (aliases[r]?.any(roots.contains) ?? false);
    // A change made on a holder itself leaves what it holds as it was.
    bool hitsDirect(Object r) =>
        roots.contains(r) ||
        (aliases[r]?.any((x) => !(heldBy[r]?.contains(x) ?? false) && roots.contains(x)) ?? false);
    final from = _inLoop(at, null) ? -1 : after;
    final changes = order.inClosures.any(hits) ||
        order.changes.any((c) =>
            c.$1 >= from &&
            (c.$3 ? hitsDirect(c.$2) : hits(c.$2)) &&
            (c.$4 == null || _touches(typeOf(c.$4!), kind))) ||
        order.calls.any((c) =>
            c.$1 >= from && _reachedChanges(c.$2).any(hits) && _reachedTypes(c.$2).any((t) => _touches(t, kind)));
    if (!changes) return false;
    for (final r in roots) {
      if (r is! VariableDeclaration) continue;
      final scope = r.parent;
      final to = scope == null ? null : order.end[scope];
      if (to == null || order.readInClosures.contains(r)) return true;
      for (final (o, v) in order.reads) {
        if (v == r && o >= after && o < to) return true;
      }
      if (_inLoop(at, scope)) return true;
    }
    return false;
  }

  /// Whether a loop between [at] and [scope] runs [at] again.
  /// Whether [v], bound at [at] to collections only this body's own locals
  /// name, is the one name of them read from there on: a change through it
  /// then shows only where [v] is read, as the translation keeps it.
  bool _aloneAfter(VariableDeclaration v, TreeNode at) {
    if (at != v || order.readInClosures.contains(v)) return false;
    final init = v.initializer;
    final from = init == null ? null : order.end[init];
    final roots = aliases[v] ?? const <Object>{};
    if (from == null || roots.isEmpty) return false;
    for (final r in roots) {
      if (r is! VariableDeclaration || r.parent is FunctionNode) return false;
      if (order.readInClosures.contains(r) || _inLoop(at, r.parent)) return false;
    }
    final holders = _holdersAt[v] ?? const <VariableDeclaration>{};
    bool names(VariableDeclaration u) => u != v && (roots.contains(u) || holders.contains(u));
    if (order.readInClosures.any(names)) return false;
    return !order.reads.any((read) => read.$1 >= from && names(read.$2));
  }

  bool _inLoop(TreeNode at, TreeNode? scope) {
    for (TreeNode? n = at.parent; n != null && n != scope; n = n.parent) {
      if (n is ForStatement || n is ForInStatement || n is WhileStatement || n is DoStatement) {
        return true;
      }
    }
    return false;
  }

  @override
  void visitInstanceSet(InstanceSet node) {
    _keep(node.value, node);
    super.visitInstanceSet(node);
  }

  @override
  void visitStaticSet(StaticSet node) {
    _keep(node.value, node);
    super.visitStaticSet(node);
  }

  @override
  void visitFieldInitializer(FieldInitializer node) {
    _keep(node.value, node);
    super.visitFieldInitializer(node);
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
    super.visitReturnStatement(node);
  }

  void _given(Arguments args, Member callee, TreeNode at) {
    final f = callee.function;
    final params = f == null ? const <VariableDeclaration>{} : {...f.positionalParameters, ...f.namedParameters};
    final given = [...args.positional, for (final n in args.named) n.value];
    if (_reachedChanges(callee).any(params.contains) &&
        given.any((a) => _named(a, typeOf(a)).isNotEmpty)) {
      found ??= 'a collection given to a callee that changes it in place';
    }
    if (_keepsGiven(callee, env)) {
      for (final a in given) {
        _keep(a, at, keeper: callee.enclosingLibrary);
      }
    }
  }

  @override
  void visitInstanceInvocation(InstanceInvocation node) {
    // An entry made and added to is translated as a change of the map.
    if (_entryAdd(node) case final entry?) {
      for (final a in node.arguments.positional) {
        _keep(a, node);
      }
      entry.key.accept(this);
      node.arguments.accept(this);
      return;
    }
    if (!_sdk(node.interfaceTarget)) {
      _given(node.arguments, node.interfaceTarget, node);
    } else if (_stores.contains(node.name.text)) {
      for (final a in node.arguments.positional) {
        if (!_keepsItself(node.name.text, a, typeOf(a))) continue;
        final holder = _changedRoot(node.receiver);
        // Held by a local, it is reached only through that local, which
        // is followed as a collection in its own right.
        _keep(a, node, throughFields: holder is! VariableDeclaration);
        // The receiver, and every other name of it, now reaches what it
        // holds.
        if (holder is VariableDeclaration) {
          final now = _named(a, typeOf(a));
          final names = {
            holder,
            for (final x in aliases[holder] ?? const <Object>{})
              if (x is VariableDeclaration && !(heldBy[holder]?.contains(x) ?? false)) x,
          };
          for (final n in names) {
            (_storesInto[n] ??= []).add((node, now));
            final had = aliases[n] ?? const {};
            (heldBy[n] ??= {}).addAll(now.difference(had));
            aliases[n] = {...had, ...now};
          }
        }
      }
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
    if (!_sdk(node.target)) _given(node.arguments, node.target, node);
    super.visitStaticInvocation(node);
  }

  @override
  void visitConstructorInvocation(ConstructorInvocation node) {
    if (!_sdk(node.target)) {
      _given(node.arguments, node.target, node);
    } else if (node.target.enclosingClass.name.startsWith('Unmodifiable')) {
      node.arguments.positional.forEach((a) => _keep(a, node));
    }
    super.visitConstructorInvocation(node);
  }

  @override
  void visitSuperInitializer(SuperInitializer node) {
    _given(node.arguments, node.target, node);
    super.visitSuperInitializer(node);
  }

  @override
  void visitRedirectingInitializer(RedirectingInitializer node) {
    _given(node.arguments, node.target, node);
    super.visitRedirectingInitializer(node);
  }

  @override
  void visitListLiteral(ListLiteral node) {
    node.expressions.forEach((e) => _keep(e, node));
    super.visitListLiteral(node);
  }

  @override
  void visitSetLiteral(SetLiteral node) {
    node.expressions.forEach((e) => _keep(e, node));
    super.visitSetLiteral(node);
  }

  @override
  void visitMapLiteral(MapLiteral node) {
    for (final e in node.entries) {
      _keep(e.value, node);
    }
    super.visitMapLiteral(node);
  }

  @override
  void visitRecordLiteral(RecordLiteral node) {
    node.positional.forEach((e) => _keep(e, node));
    for (final e in node.named) {
      _keep(e.value, node);
    }
    super.visitRecordLiteral(node);
  }

  @override
  void visitForInStatement(ForInStatement node) {
    if (_changesWithin(node.body, _rootsOf(node.iterable, aliases))) {
      found ??= 'a collection changed while it is walked';
    }
    // Each element is the collection's own, not a copy.
    _bind(node.variable, node.iterable, at: node.variable);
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
    final v = _InPlaceChanges(null);
    body.accept(v);
    final reached = {
      ...v.roots,
      for (final m in v.calls) ..._reachedChanges(m),
    };
    return roots.any(reached.contains);
  }
}

/// Whether a return in [body], outside any closure, may answer `this`.
bool _answersThis(Statement body) {
  bool yields(Expression? e) => switch (e) {
        ThisExpression() => true,
        ConditionalExpression(:final then, :final otherwise) => yields(then) || yields(otherwise),
        Let(:final body) => yields(body),
        BlockExpression(:final value) => yields(value),
        AsExpression(:final operand) || NullCheck(:final operand) => yields(operand),
        _ => false,
      };
  final returns = _ReturnsAll();
  body.accept(returns);
  return returns.found.any((r) => yields(r.expression));
}

class _ReturnsAll extends RecursiveVisitor {
  final List<ReturnStatement> found = [];
  @override
  void visitReturnStatement(ReturnStatement node) {
    found.add(node);
    super.visitReturnStatement(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}
  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {}
}
