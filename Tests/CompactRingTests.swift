import UIKit
import Combine
import XCTest
@testable import PixelPaint

final class CompactRingTests: XCTestCase {
    func testModesAndCustomSlots() {
        XCTAssertEqual(RingSet.model.map(\.title),["Object","Vertex","Edge","Face"])
        XCTAssertEqual(RingSet.uv.map(\.title),["Island","Vertex","Edge","Face"])
        XCTAssertEqual(Set(RingSet.allCases.map(\.key)).count,8)
        for page in RingSet.allCases {
            let items = page.defaults
            XCTAssertEqual(Set(items).count,8)
            XCTAssertEqual(page.decode("bad"),items)
            XCTAssertTrue(items.allSatisfy(page.choices.contains))
            let swap = page.decode(page.replacing(items,at:0,with:items[7]))
            XCTAssertEqual(swap[7],items[0])
            XCTAssertEqual(swap[0],items[7])
            let nested = page.decode(page.replacing(items,at:0,with:.selection))
            XCTAssertEqual(nested.first,.selection)
            XCTAssertTrue((1...8).contains(page.children(.selection).count))
        }
        XCTAssertEqual(RingSet.object.children(.add).count,8)
        XCTAssertEqual(RingSet.uvFace.children(.project).count,4)
    }

    func testDragRingsAndDeadZone() {
        let layout = RadialLayout(center:.zero,count:8,bounds:CGRect(x:0,y:0,width:480,height:340),radius:102,slot:46)
        XCTAssertEqual(layout.ringHit(layout.center,dual:true),.none)
        for (i,p) in layout.slotCenters.enumerated() {
            XCTAssertEqual(layout.ringHit(p,dual:true),.outer(i))
        }
        for (i,p) in RadialLayout(center:layout.center,count:4,bounds:.zero,radius:54).slotCenters.enumerated() {
            XCTAssertEqual(layout.ringHit(p,dual:true),.mode(i))
        }
        XCTAssertEqual(layout.ringHit(.zero,dual:true),.none)
    }

    func testCategoryOrderAlwaysPreservesNodeAccess() {
        let result = WheelSlice.ordered("math,math,unknown,adjust")
        XCTAssertEqual(Array(result.prefix(2)),[.math,.adjust])
        XCTAssertEqual(result.count,5)
        XCTAssertEqual(Set(result),Set(WheelSlice.allCases))
    }
}

extension CompactRingTests {
    func testHoldForwardsOneReleaseAndResetsOnCancel() {
        let input = RingInput()
        var releases = 0, cancels = 0, opens = 0
        let token = input.events.sink { event in
            switch event {
            case .finish: releases += 1
            case .cancel: cancels += 1
            case .move: break
            }
        }
        for phase in [UIGestureRecognizer.State.began,.changed,.ended,.ended,.began,.cancelled,.ended] {
            input.hold(phase,point:.zero) { opens += 1 }
        }
        XCTAssertEqual(opens,2)
        XCTAssertEqual(releases,1)
        XCTAssertEqual(cancels,1)
        XCTAssertNil(input.start)
        token.cancel()
    }
}

extension CompactRingTests {
    func testSecondSqueezeOnlyDismisses() {
        let input = RingInput()
        var open = false, opens = 0, closes = 0, releases = 0
        let token = input.events.sink { event in
            if case .finish = event { releases += 1 }
        }
        func begin() {
            input.beginSqueeze(at:.zero,isOpen:open,open:{ _ in
                opens += 1
                open = true
            },dismiss:{
                closes += 1
                open = false
                input.reset()
            })
        }
        begin()
        input.endSqueeze(at:.zero)
        XCTAssertTrue(open)
        begin()
        input.endSqueeze(at:CGPoint(x:102,y:0))
        XCTAssertFalse(open)
        XCTAssertEqual(opens,1)
        XCTAssertEqual(closes,1)
        XCTAssertEqual(releases,1)
        token.cancel()
    }

    func testSelectionShortcutReplacesOnlyDefaultSelectAll() {
        for page in RingSet.allCases {
            XCTAssertFalse(page.defaults.contains(.all))
            XCTAssertTrue(page.children(.selection).contains(.all))
            if page == .edge || page == .uvVertex { continue }
            XCTAssertEqual(page.defaults.last,.selection)
            let custom = page.replacing(page.defaults,at:7,with:.all)
            XCTAssertEqual(page.decode(custom).last,.all)
        }
    }
}
