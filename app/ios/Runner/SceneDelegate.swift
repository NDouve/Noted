// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {

}

/// Covers the app with an opaque view while it resigns active, as long as an
/// encrypted box is unlocked (Dart's `setCaptureExcluded` arms it), so the app
/// switcher's snapshot never shows its content (design B2). The cover is added
/// synchronously when the scene resigns active, before the system takes the
/// snapshot, and removed when the scene is active again.
enum PrivacyCover {
  /// Set by the `noted/window` channel while any encrypted box is unlocked.
  static var armed = false

  private static var covers: [UIView] = []
  private static var observers: [NSObjectProtocol] = []

  /// Starts listening for the scene and app activation changes (once).
  static func install() {
    guard observers.isEmpty else { return }
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: nil) { _ in show() },
      center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { _ in show() },
      center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: nil) { _ in hide() },
      center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in hide() },
    ]
  }

  static func show() {
    guard armed, covers.isEmpty else { return }
    for scene in UIApplication.shared.connectedScenes {
      guard let windowScene = scene as? UIWindowScene else { continue }
      for window in windowScene.windows where !window.isHidden {
        let cover = UIView(frame: window.bounds)
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = .systemBackground
        window.addSubview(cover)
        covers.append(cover)
      }
    }
  }

  static func hide() {
    for cover in covers {
      cover.removeFromSuperview()
    }
    covers.removeAll()
  }
}
