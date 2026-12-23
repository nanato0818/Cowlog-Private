import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private var push: FlutterMethodChannel?
  private var token: String?
  private var waiters: [FlutterResult] = []
  private var opened: [String:String]?
  private var lastOpened: String?

  private func finish(_ value: String?) {
    let callbacks = waiters
    waiters.removeAll()
    callbacks.forEach { $0(value) }
  }

  override func application(_ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    token = deviceToken.map { String(format: "%02x", $0) }.joined()
    finish(token)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(_ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error) {
    finish(nil)
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }

  func capture(_ response: UNNotificationResponse) {
    let info = response.notification.request.content.userInfo
    guard let id = info["event_id"] as? String, id != lastOpened else { return }
    lastOpened = id
    opened = ["event_id": id, "cow_id": info["cow_id"] as? String ?? "",
              "comment": response.notification.request.content.body]
    push?.invokeMethod("opened", arguments: nil)
  }

  override func userNotificationCenter(_ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
    capture(response)
    completionHandler()
  }

  override func userNotificationCenter(_ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .sound])
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CowlogNativeTabs") else {
      return
    }
    let messenger = registrar.messenger()
    push = FlutterMethodChannel(name: "cowlog/push", binaryMessenger: messenger)
    push?.setMethodCallHandler { [weak self] call, result in
      guard let self else { return }
      let center = UNUserNotificationCenter.current()
      switch call.method {
      case "environment":
        // Development-signed release builds also use the sandbox.
        let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        let raw = profile.flatMap { try? Data(contentsOf: $0) }
        let text = raw.flatMap { String(data: $0, encoding: .isoLatin1) }
        let sandbox = text?.range(of: #"<key>aps-environment</key>\s*<string>development</string>"#, options: .regularExpression) != nil
        result(sandbox ? "development" : "production")
      case "status":
        center.getNotificationSettings { settings in
          DispatchQueue.main.async { result(settings.authorizationStatus.rawValue) }
        }
      case "authorize":
        center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
          DispatchQueue.main.async { result(allowed) }
        }
      case "unregister":
        self.token = nil
        self.opened = nil
        self.finish(nil)
        UIApplication.shared.unregisterForRemoteNotifications()
        center.removeAllDeliveredNotifications()
        result(nil)
      case "register":
        if let token = self.token { result(token); return }
        self.waiters.append(result)
        UIApplication.shared.registerForRemoteNotifications()
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
          if self.token == nil { self.finish(nil) }
        }
      case "settings":
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        result(nil)
      case "takeOpened":
        result(self.opened)
        self.opened = nil
      default: result(FlutterMethodNotImplemented)
      }
    }
    FlutterMethodChannel(name: CowlogTabFactory.viewType, binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "isSupported" else {
          result(FlutterMethodNotImplemented)
          return
        }
        if #available(iOS 26.0, *) {
          result(UIDevice.current.userInterfaceIdiom == .phone)
        } else {
          result(false)
        }
      }
    registrar.register(CowlogTabFactory(messenger: messenger), withId: CowlogTabFactory.viewType)
  }
}

private final class CowlogTabFactory: NSObject, FlutterPlatformViewFactory {
  static let viewType = "cowlog/native-tabs"
  let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?
  ) -> FlutterPlatformView {
    let settings = args as? [String: Any] ?? [:]
    let channel = FlutterMethodChannel(
      name: "\(Self.viewType)/\(viewId)", binaryMessenger: messenger)
    return CowlogTabView(frame: frame, settings: settings, channel: channel)
  }
}

private final class CowlogTabView: NSObject, FlutterPlatformView {
  private let surface: CowlogTabSurface

  init(frame: CGRect, settings: [String: Any], channel: FlutterMethodChannel) {
    surface = CowlogTabSurface(frame: frame, settings: settings, channel: channel)
  }

  func view() -> UIView { surface }
}

private final class CowlogTabSurface: UIView, UITabBarControllerDelegate {
  private let tabs = UITabBarController()
  private var mapAccent = UIColor.systemRed
  private var lightAccent = UIColor.systemRed

  private func updateTint() {
    let onWhite = tabs.selectedIndex == 1 || tabs.selectedIndex == 3
    tabs.tabBar.tintColor = onWhite ? lightAccent : mapAccent
  }
  private let channel: FlutterMethodChannel

  init(frame: CGRect, settings: [String: Any], channel: FlutterMethodChannel) {
    self.channel = channel
    super.init(frame: frame)

    let labels = settings["labels"] as? [String] ?? []
    let accent = settings["accent"] as? UInt32 ?? 0
    func color(_ rgb: UInt32) -> UIColor {
      UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
              green: CGFloat((rgb >> 8) & 255) / 255,
              blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    mapAccent = color(accent)
    lightAccent = color(settings["lightAccent"] as? UInt32 ?? accent)
    let cowAsset = FlutterDartProject.lookupKey(forAsset: "assets/images/cow_tab.png")
    let cowImage = UIImage(named: cowAsset)?.cgImage.map {
      UIImage(cgImage: $0, scale: CGFloat($0.width) / 26, orientation: .up)
        .withRenderingMode(.alwaysTemplate)
    }
    let icons = [
      UIImage(systemName: "house.fill"), cowImage,
      UIImage(systemName: "leaf"), UIImage(systemName: "gearshape"),
    ]
    tabs.viewControllers = zip(labels, icons).enumerated().map { index, entry in
      let screen = UIViewController()
      screen.view.backgroundColor = .clear
      let icon = entry.1
      let item = UITabBarItem(title: entry.0, image: icon, tag: index)
      // Let UIKit apply the same glass tint to both the glyph and title on white.
      let onWhite = index == 1 || index == 3
      item.selectedImage = onWhite
        ? icon?.withRenderingMode(.alwaysTemplate)
        : icon?.withTintColor(mapAccent, renderingMode: .alwaysOriginal)
      item.setTitleTextAttributes([.foregroundColor: onWhite ? lightAccent : mapAccent], for: .selected)
      screen.tabBarItem = item
      return screen
    }
    tabs.selectedIndex = settings["selectedIndex"] as? Int ?? 0
    tabs.delegate = self
    updateTint()
    tabs.view.backgroundColor = .clear
  }

  required init?(coder: NSCoder) { nil }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      if tabs.parent != nil {
        tabs.willMove(toParent: nil)
        tabs.view.removeFromSuperview()
        tabs.removeFromParent()
      }
      return
    }
    guard tabs.parent == nil else { return }
    var responder: UIResponder? = next
    while let current = responder {
      if let parent = current as? UIViewController {
        parent.addChild(tabs)
        tabs.view.frame = bounds
        tabs.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(tabs.view)
        tabs.didMove(toParent: parent)
        return
      }
      responder = current.next
    }
  }

  func tabBarController(
    _ tabBarController: UITabBarController, didSelect viewController: UIViewController
  ) {
    updateTint()
    channel.invokeMethod("select", arguments: viewController.tabBarItem.tag)
  }
}
