import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // flutter_local_notifications requires the app to install itself as the
    // UNUserNotificationCenter delegate: without it a reminder tapped while
    // the app is warm never reaches the Dart handler and foreground
    // reminders are not presented (round 35 panel, shard 7). FlutterAppDelegate
    // already implements the delegate protocol.
    UNUserNotificationCenter.current().delegate = self
    excludeFromBackup()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Keeps the vault out of iCloud and computer backups.
  ///
  /// The database, captures and drafts are local-only; Android opts out of
  /// platform backup in its manifest, so Apple matches it here (r105 panel).
  private func excludeFromBackup() {
    let manager = FileManager.default
    for directory in [
      FileManager.SearchPathDirectory.libraryDirectory,
      FileManager.SearchPathDirectory.documentDirectory,
    ] {
      guard let url = manager.urls(for: directory, in: .userDomainMask).first
      else { continue }
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      var mutable = url
      try? mutable.setResourceValues(values)
    }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
