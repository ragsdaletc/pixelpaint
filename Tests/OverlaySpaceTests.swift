import UIKit
import XCTest
@testable import PixelPaint

/// Touch points for SwiftUI overlays are measured in the window's root view.
final class OverlaySpaceTests: XCTestCase {
    func testPointIsInRootViewSpace() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1000, height: 700))
        let root = UIViewController()
        window.rootViewController = root
        // A window installs its root view only once shown.
        window.isHidden = false
        defer { window.isHidden = true }
        root.view.frame = window.bounds
        let child = UIView(frame: CGRect(x: 120, y: 80, width: 300, height: 200))
        root.view.addSubview(child)
        XCTAssertNotNil(child.window)
        XCTAssertTrue(root.view.superview === window)
        let p = child.overlayPoint(CGPoint(x: 10, y: 20))
        XCTAssertEqual(p.x, 130, accuracy: 0.001)
        XCTAssertEqual(p.y, 100, accuracy: 0.001)
        XCTAssertTrue(child.overlaySpace === root.view)
    }

    func testDetachedViewReturnsPointUnchanged() {
        let v = UIView(frame: CGRect(x: 50, y: 50, width: 10, height: 10))
        XCTAssertEqual(v.overlayPoint(CGPoint(x: 3, y: 4)), CGPoint(x: 3, y: 4))
    }
}
