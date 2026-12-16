import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Moves the app to [state] as the platform does, through the lifecycle
/// channel, so the framework passes through the states between: a direct
/// `handleAppLifecycleStateChanged(paused)` from `resumed` skips them and
/// fails every `AppLifecycleListener`'s order assert.
void moveLifecycle(AppLifecycleState state) {
  ServicesBinding.instance.channelBuffers.push(
    SystemChannels.lifecycle.name,
    SystemChannels.lifecycle.codec.encodeMessage(state.toString()),
    (_) {},
  );
}
