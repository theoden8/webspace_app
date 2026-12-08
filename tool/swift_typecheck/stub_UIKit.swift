// Stand-in for the UIKit that the iOS side of the shared ios/Runner sources
// imports, so it can be type-checked on a machine with no SDK.
//
// Only what those sources touch, transcribed from the headers named below
// rather than guessed: a stub that got a label wrong would pass exactly the mistake this
// exists to catch. The platform-view code is iOS-only (`#if os(iOS)`) and is
// not compiled here.

@_exported import Foundation

// MARK: - UIApplication.h

open class UIApplication: NSObject {
  // @property(class, nonatomic, readonly) UIApplication *sharedApplication;
  open class var shared: UIApplication { UIApplication() }

  // typedef NSString * UIApplicationOpenExternalURLOptionsKey NS_TYPED_ENUM;
  public struct OpenExternalURLOptionsKey: Hashable, RawRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
  }

  // - (void)openURL:(NSURL *)url
  //         options:(NSDictionary<UIApplicationOpenExternalURLOptionsKey, id> *)options
  // completionHandler:(void (^ __nullable)(BOOL success))completion;
  open func open(
    _ url: URL,
    options: [UIApplication.OpenExternalURLOptionsKey: Any] = [:],
    completionHandler completion: ((Bool) -> Void)? = nil
  ) {}

  // typedef NS_ENUM(NSInteger, UIApplicationState)
  public enum State: Int {
    case active, inactive, background
  }

  // @property(nonatomic, readonly) UIApplicationState applicationState;
  open var applicationState: UIApplication.State { .active }

  // @property(nonatomic, readonly) NSSet<UIScene *> *connectedScenes;
  open var connectedScenes: Set<UIScene> { [] }

  // - (void)requestSceneSessionRefresh:(UISceneSession *)sceneSession;
  open func requestSceneSessionRefresh(_ sceneSession: UISceneSession) {}
}

// MARK: - UIResponder.h, UIScene.h, UISceneSession.h, UISceneOptions.h, UIOpenURLContext.h

open class UIResponder: NSObject {}

// @interface UIScene : UIResponder
open class UIScene: UIResponder {
  // @interface UISceneConnectionOptions : NSObject, UIScene.ConnectionOptions in Swift
  open class ConnectionOptions: NSObject {
    // @property (nonatomic, readonly, copy) NSSet<UIOpenURLContext *> *URLContexts;
    open var urlContexts: Set<UIOpenURLContext> { [] }
  }

  // @property (nonatomic, readonly) UISceneSession *session;
  open var session: UISceneSession { UISceneSession() }

  // UIKIT_EXTERN NSNotificationName const UISceneDidActivateNotification;
  public static let didActivateNotification =
    Notification.Name("UISceneDidActivateNotification")

  // UIKIT_EXTERN NSNotificationName const UISceneWillEnterForegroundNotification;
  public static let willEnterForegroundNotification =
    Notification.Name("UISceneWillEnterForegroundNotification")
}

// MARK: - UIWindowScene.h, UIWindow.h, UIView.h, UIColor.h

// @interface UIWindowScene : UIScene
open class UIWindowScene: UIScene {
  // @property (nonatomic, readonly) NSArray<UIWindow *> *windows;
  open var windows: [UIWindow] { [] }
}

// @interface UIView : UIResponder
open class UIView: UIResponder {
  // typedef NS_OPTIONS(NSUInteger, UIViewAutoresizing)
  public struct AutoresizingMask: OptionSet {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let flexibleWidth = AutoresizingMask(rawValue: 1 << 1)
    public static let flexibleHeight = AutoresizingMask(rawValue: 1 << 4)
  }

  // - (instancetype)initWithFrame:(CGRect)frame;
  public init(frame: CGRect) {}
  // @property(nonatomic) CGRect bounds;
  open var bounds: CGRect = .zero
  // @property(nonatomic) UIViewAutoresizing autoresizingMask;
  open var autoresizingMask: AutoresizingMask = []
  // @property(nullable, nonatomic, copy) UIColor *backgroundColor;
  open var backgroundColor: UIColor?
  // - (void)addSubview:(UIView *)view;
  open func addSubview(_ view: UIView) {}
  // - (void)removeFromSuperview;
  open func removeFromSuperview() {}
}

// @interface UIWindow : UIView
open class UIWindow: UIView {}

// @interface UIColor : NSObject
open class UIColor: NSObject {
  // @property (class, nonatomic, readonly) UIColor *systemBackgroundColor;
  open class var systemBackground: UIColor { UIColor() }
}

// @interface UISceneSession : NSObject <NSSecureCoding>
open class UISceneSession: NSObject {}

// @interface UIOpenURLContext : NSObject
open class UIOpenURLContext: NSObject {
  // @property (nonatomic, readonly, copy) NSURL *URL;
  open var url: URL { URL(fileURLWithPath: "/") }
}

// MARK: - UIImage.h

// @interface UIImage : NSObject <NSSecureCoding>
open class UIImage: NSObject {
  // - (nullable instancetype)initWithContentsOfFile:(NSString *)path;
  public init?(contentsOfFile path: String) { return nil }
  // @property(nonatomic,readonly) CGSize size;
  open var size: CGSize { .zero }
  // - (nullable UIImage *)imageByPreparingThumbnailOfSize:(CGSize)size
  //     NS_SWIFT_NAME(preparingThumbnail(of:)) API_AVAILABLE(ios(15.0));
  open func preparingThumbnail(of size: CGSize) -> UIImage? { nil }
}
