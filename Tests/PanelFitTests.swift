import XCTest
import CoreGraphics
import UIKit
@testable import PixelPaint

final class PanelFitTests: XCTestCase {
    func testFitsWithoutScroll() {
        let r = PanelFit.height(content: 500, available: 800)
        XCTAssertEqual(r.height, 500)
        XCTAssertFalse(r.scrolls)
    }

    func testTallScrolls() {
        let r = PanelFit.height(content: 900, available: 800)
        XCTAssertEqual(r.height, 768)
        XCTAssertTrue(r.scrolls)
    }

    func testTinyMeasurementIsFloored() {
        let r = PanelFit.height(content: 20, available: 800)
        XCTAssertEqual(r.height, 44)
        XCTAssertFalse(r.scrolls)
    }

    func testShortPanelIsNotPadded() {
        let r = PanelFit.height(content: 120, available: 800)
        XCTAssertEqual(r.height, 120)
        XCTAssertFalse(r.scrolls)
    }

    // MARK: Scroll view lookup

    /// root ─┬─ listHost ─ list (UIScrollView, 20,30 300×400) ─ row ─ inner (UIScrollView, 300×44)
    ///       ├─ stray (UIScrollView, 0,0 50×50, searched first)
    ///       └─ bgHost ─ reader (20,30 300×400)
    /// In a real window, as on device. Keep `window`: views don't retain their superviews.
    private func hierarchy() -> (window: UIWindow, reader: UIView, list: UIScrollView, inner: UIScrollView) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        let root = UIView(frame: window.bounds)
        window.addSubview(root)
        let stray = UIScrollView(frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        let listHost = UIView(frame: CGRect(x: 20, y: 30, width: 300, height: 400))
        let list = UIScrollView(frame: listHost.bounds)
        list.contentSize = CGSize(width: 300, height: 900)
        list.contentOffset = CGPoint(x: 0, y: 120) // scrolled: must still match by on-screen frame
        let row = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 44))
        let inner = UIScrollView(frame: row.bounds)
        let bgHost = UIView(frame: CGRect(x: 20, y: 30, width: 300, height: 400))
        let reader = UIView(frame: bgHost.bounds)
        row.addSubview(inner)
        list.addSubview(row)
        listHost.addSubview(list)
        bgHost.addSubview(reader)
        root.addSubview(stray)
        root.addSubview(listHost)
        root.addSubview(bgHost)
        return (window, reader, list, inner)
    }

    func testFinderPicksScrollViewWithReadersFrame() {
        let h = hierarchy()
        XCTAssertNotNil(h.reader.window)
        XCTAssertTrue(PanelScrollFinder.scrollView(matching: h.reader) === h.list)
        withExtendedLifetime(h.window) {}
    }

    func testFinderIgnoresScrollViewsOfOtherFrames() throws {
        let h = hierarchy()
        // Flattened hierarchy: the row's scroll view sits beside the reader at the same origin,
        // and the list is gone. Neither it nor the stray one has the reader's frame.
        let host = try XCTUnwrap(h.list.superview)
        h.list.removeFromSuperview()
        h.inner.removeFromSuperview()
        host.addSubview(h.inner)
        XCTAssertNil(PanelScrollFinder.scrollView(matching: h.reader))
        withExtendedLifetime(h.window) {}
    }

    func testFinderWaitsForAFrame() {
        let h = hierarchy()
        h.reader.frame = .zero
        XCTAssertNil(PanelScrollFinder.scrollView(matching: h.reader))
        h.reader.frame = CGRect(x: 0.5, y: 0, width: 300, height: 400.5) // within 1pt
        XCTAssertTrue(PanelScrollFinder.scrollView(matching: h.reader) === h.list)
        withExtendedLifetime(h.window) {}
    }

    func testFramesMatchTolerance() {
        let a = CGRect(x: 10, y: 10, width: 100, height: 100)
        XCTAssertTrue(PanelScrollFinder.framesMatch(a, a.offsetBy(dx: 1, dy: -1), tolerance: 1))
        XCTAssertFalse(PanelScrollFinder.framesMatch(a, a.insetBy(dx: 0, dy: -2), tolerance: 1))
    }

    func testChipRows() {
        XCTAssertEqual(PanelFit.chipRows(Array(1...7)).map(\.count), [4, 3])
        XCTAssertEqual(PanelFit.chipRows(Array(1...4)).map(\.count), [4])
        XCTAssertTrue(PanelFit.chipRows([Int]()).isEmpty)
    }
}
