import FlutterMacOS
import Foundation

/// The `egress_relay` channel on macOS (network-interface NETIF-003,
/// NETIF-004): the relay in native/egress_relay/, the one the Linux runner
/// serves, reached through egress_relay_c.h. lib/services/egress_relay.dart
/// asks it whether a socket can be scoped to an interface, which interfaces
/// are present, and to start the relay a bound site's store proxies through.
enum EgressRelayPlugin {
  /// Touched only on the main thread, where the channel's handler runs.
  private static var relay: OpaquePointer?

  static func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "org.codeberg.theoden8.webspace/egress_relay",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "probe":
        result(ws_egress_can_bind_device())
      case "links":
        result(links())
      case "start":
        guard let args = call.arguments as? [String: Any],
          let secret = args["secret"] as? String
        else {
          result(
            FlutterError(code: "bad_args", message: "start takes a secret", details: nil))
          return
        }
        result(start(secret: secret))
      case "stop":
        ws_egress_relay_stop(relay)
        relay = nil
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func start(secret: String) -> Any {
    ws_egress_relay_stop(relay)
    relay = nil
    var error = [CChar](repeating: 0, count: 256)
    guard let started = ws_egress_relay_start(secret, &error, error.count) else {
      return FlutterError(
        code: "unbound", message: String(cString: error), details: nil)
    }
    relay = started
    return [
      "host": String(cString: ws_egress_relay_host(started)),
      "port": Int(ws_egress_relay_port(started)),
    ] as [String: Any]
  }

  private final class Collected {
    var links: [[String: Any]] = []
  }

  private static func links() -> [[String: Any]] {
    let collected = Collected()
    withExtendedLifetime(collected) {
      ws_egress_links(
        { context, name, up, loopback, addresses, count in
          guard let context = context, let name = name else { return }
          let into = Unmanaged<Collected>.fromOpaque(context).takeUnretainedValue()
          var listed: [String] = []
          for i in 0..<count {
            if let address = addresses?[i] { listed.append(String(cString: address)) }
          }
          into.links.append([
            "name": String(cString: name),
            "up": up,
            "loopback": loopback,
            "addresses": listed,
          ])
        },
        Unmanaged.passUnretained(collected).toOpaque())
    }
    return collected.links
  }
}
