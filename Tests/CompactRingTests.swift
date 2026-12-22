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
        XCTAssertEqual(layout.ringHit(layout.center,modeCount:4),.none)
        for (i,p) in layout.slotCenters.enumerated() {
            XCTAssertEqual(layout.ringHit(p,modeCount:4),.outer(i))
        }
        for (i,p) in RadialLayout(center:layout.center,count:4,bounds:.zero,radius:54).slotCenters.enumerated() {
            XCTAssertEqual(layout.ringHit(p,modeCount:4),.mode(i))
        }
        XCTAssertEqual(layout.ringHit(.zero,modeCount:4),.none)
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

extension CompactRingTests {
    @MainActor func testEditFaceHoverAfterEnteringEditMode() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.select(0)
        edit.switchEditing()
        XCTAssertEqual(edit.mode,.vertex)
        let modes = RingSet.vertex.modes
        let layout = RadialLayout(center:CGPoint(x:10,y:10),count:8,bounds:CGRect(x:0,y:0,width:800,height:600),radius:102,slot:46)
        let offset = CGPoint(x:25,y:60)
        let ring = CompactRing(input:doc.ringInput,layout:layout,offset:offset,
            items:RingSet.vertex.defaults.map { RingButton(title:$0.rawValue,icon:$0.icon,run:{}) },
            modes:modes.map { mode in
                RingButton(title:mode.title,icon:mode.icon) {
                    if let type = MeshMode(rawValue:mode.title) { edit.changeComponents(type) }
                }
            },center:RingButton(title:"Object Mode",icon:"cube",run:{}),dismiss:{})
        let inner = RadialLayout(center:layout.center,count:modes.count,bounds:.zero,radius:54,slot:44)
        let face = inner.slotCenters[try XCTUnwrap(modes.firstIndex(of:.face))]
        let choice = try XCTUnwrap(ring.target(CGPoint(x:face.x+offset.x,y:face.y+offset.y)))
        XCTAssertEqual(choice.title,"Face")
        XCTAssertEqual(edit.mode,.vertex)
        choice.run()
        XCTAssertEqual(edit.mode,.face)
    }

    func testInnerHoverMatchesNearestButtonAroundEveryRing() {
        for page in RingSet.allCases {
            let modes = page.modes
            let outer = RadialLayout(center:.zero,count:page.defaults.count,bounds:.zero,radius:102,slot:46)
            let inner = RadialLayout(center:outer.center,count:modes.count,bounds:.zero,radius:54,slot:44)
            let centers = modes.isEmpty ? outer.slotCenters : inner.slotCenters
            for degree in 0..<360 {
                // Avoid exact half-sector ties (22.5° for eight buttons).
                let angle = (Double(degree)+0.25)*Double.pi/180
                let p = CGPoint(x:54*cos(angle),y:54*sin(angle))
                let nearest = centers.indices.min { a,b in
                    let x = centers[a], y = centers[b]
                    return hypot(p.x-x.x,p.y-x.y) < hypot(p.x-y.x,p.y-y.y)
                }
                guard let nearest else { return XCTFail("Missing wheel buttons") }
                let expected:RadialLayout.RingHit = modes.isEmpty ? .outer(nearest) : .mode(nearest)
                XCTAssertEqual(outer.ringHit(p,modeCount:modes.count),expected)
            }
        }
    }
}
