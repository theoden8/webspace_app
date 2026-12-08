// Stand-in for the WidgetKit the Runner's HomeWidgetsPlugin.swift reaches,
// transcribed from WidgetKit's Swift interface: only what that file touches.

// @available(iOS 14.0, *) public struct WidgetCenter
public struct WidgetCenter {
  // public static let shared: WidgetCenter
  public static let shared = WidgetCenter()
  // public func reloadAllTimelines()
  public func reloadAllTimelines() {}
}
