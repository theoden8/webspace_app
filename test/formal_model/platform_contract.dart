import 'package:webspace/services/activation_step.dart';
import 'package:webspace/services/step_table.dart';

/// The fork calls the model awaits, one row per channel a [PlatformCall]'s
/// `fork` crosses: its methods, what the app makes of the fork's failure
/// (`absorbed`, `reported`, or `refused:` and the failures the steps that
/// await it take), and the platforms the app makes it on. The fork's
/// `verify/` holds each row to its handlers there.
///
/// [forks] maps a call to its channel, [awaiting] is every step a flow can
/// mark, and [steps] every table's step, whose refused arm names a failure.
/// A mapped call no step awaits is a mapping the model cannot vouch for.
String platformContract({
  required Map<PlatformCall, Fork> forks,
  required Iterable<ActivationStep> awaiting,
  required Iterable<Step<Object?, Enum>> steps,
}) {
  final awaited = {for (final s in awaiting) ...s.calls};
  final refusals = <PlatformCall, Set<String>>{};
  for (final step in steps) {
    if (step.refused case Refused(:final refusal)) {
      for (final call in step.name.calls) {
        (refusals[call] ??= {}).add('${refusal.failure}');
      }
    }
  }
  final rows = ['# platform_call\tchannel\tmethods\ton_error\tplatforms'];
  for (final MapEntry(key: call, value: Fork(:crossings, :onError)) in forks.entries) {
    if (!awaited.contains(call)) {
      throw StateError('${call.name} names a fork channel, but no step awaits it');
    }
    final taken = [...?refusals[call]]..sort();
    final onErrorCell = switch (onError) {
      ForkError.absorbed || ForkError.reported when taken.isNotEmpty =>
        throw StateError('${call.name} is ${onError.name}, but a step refuses it with ${taken.join(',')}'),
      ForkError.refused when taken.isEmpty =>
        throw StateError('${call.name} is refused, but no step has a Refused arm for it'),
      ForkError.absorbed || ForkError.reported => onError.name,
      ForkError.refused => 'refused:${taken.join(',')}',
    };
    final seen = <ForkPlatform>{};
    for (final fork in crossings) {
      if (fork.on.any((p) => !seen.add(p))) {
        throw StateError('${call.name} crosses the fork twice on one platform');
      }
      rows.add([
        call.name,
        fork.channel,
        fork.methods.join(','),
        onErrorCell,
        [for (final p in ForkPlatform.values) if (fork.on.contains(p)) p.name].join(','),
      ].join('\t'));
    }
  }
  return '${rows.join('\n')}\n';
}

/// Every call's own mapping, as the enum declares it.
Map<PlatformCall, Fork> get declaredForks => {
  for (final c in PlatformCall.values) c: ?c.fork,
};
