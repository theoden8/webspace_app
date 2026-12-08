import Flutter
import Foundation
import WidgetKit

/// The `home_widgets` channel (HSW-001): the app's snapshot and icons in,
/// written off the main thread in the order sent, then every widget's
/// timeline reloaded. The Android side is `HomeWidgetChannel.kt`.
final class HomeWidgetsPlugin {
  private static let name = "org.codeberg.theoden8.webspace/home_widgets"
  private let channel: FlutterMethodChannel
  /// One writer, so snapshots land in the order Dart sent them.
  private let writer = DispatchQueue(label: "org.codeberg.theoden8.webspace.home_widgets")

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: Self.name, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "publish" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let args = call.arguments as? [String: Any],
      let text = args["snapshot"] as? String,
      let snapshot = text.data(using: .utf8)
    else {
      result(FlutterError(code: "INVALID_ARGS", message: "snapshot is required", details: nil))
      return
    }
    let icons = ((args["icons"] as? [String: Any]) ?? [:]).compactMapValues {
      ($0 as? FlutterStandardTypedData)?.data
    }
    writer.async {
      let failure: String?
      do {
        try HomeWidgetFiles.write(snapshot: snapshot, icons: icons)
        failure = nil
      } catch {
        // FileManager and Data.write throw CocoaError, the decoder
        // DecodingError; each goes back to Dart as the call's failure.
        failure = "\(error)"
      }
      DispatchQueue.main.async {
        if let failure {
          result(FlutterError(code: "WRITE_FAILED", message: failure, details: nil))
        } else {
          WidgetCenter.shared.reloadAllTimelines()
          result(true)
        }
      }
    }
  }
}
