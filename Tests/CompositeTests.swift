import XCTest
@testable import PixelPaint

final class CompositeTests: XCTestCase {
    /// A layer with 1×1 opaque gray images for the given channels.
    private func paint(_ values: [Channel: UInt8], blend: [Channel: ChannelBlend] = [:],
                       opacity: Float = 1) -> LayerNode {
        var n = LayerNode(id: UUID(), name: "L", isGroup: false)
        for (ch, v) in values {
            n.images[ch] = PixelImage(width: 1, height: 1, fill: SIMD4(v, v, v, 255))
        }
        n.channelBlend = blend
        n.opacity = opacity
        return n
    }

    func testPerChannelModes() {
        let top = paint([.baseColor: 128, .height: 191],
                        blend: [.baseColor: ChannelBlend(mode: .multiply), .height: ChannelBlend(mode: .signedAdd)])
        let bottom = paint([.baseColor: 128, .height: 128])
        XCTAssertEqual(Compositor.cpuSample([top, bottom], .baseColor, 0, 0).x, 0.25, accuracy: 0.01)
        XCTAssertEqual(Compositor.cpuSample([top, bottom], .height, 0, 0).x, 1.0, accuracy: 0.01)
    }

    func testChannelOpacityMultipliesLayerOpacity() {
        let top = paint([.baseColor: 255], blend: [.baseColor: ChannelBlend(mode: .normal, opacity: 0.5)], opacity: 0.5)
        XCTAssertEqual(Compositor.cpuSample([top, paint([.baseColor: 0])], .baseColor, 0, 0).x, 0.25, accuracy: 0.01)
    }

    func testPassthroughGroupEqualsUngrouped() {
        let mul = paint([.baseColor: 128], blend: [.baseColor: ChannelBlend(mode: .multiply)])
        var g = LayerNode.group(name: "G", children: [mul])
        g.channelBlend = [.baseColor: ChannelBlend(mode: .passthrough)]
        let base = paint([.baseColor: 200])
        let a = Compositor.cpuSample([g, base], .baseColor, 0, 0)
        let b = Compositor.cpuSample([mul, base], .baseColor, 0, 0)
        XCTAssertEqual(a.x, b.x, accuracy: 1e-4)
        XCTAssertEqual(a.w, b.w, accuracy: 1e-4)
    }

    func testIsolatedGroupDiffersFromPassthrough() {
        // Multiply inside an isolated group has nothing below it inside the group, so it acts
        // like Normal against the group's empty backdrop.
        let mul = paint([.baseColor: 128], blend: [.baseColor: ChannelBlend(mode: .multiply)])
        let g = LayerNode.group(name: "G", children: [mul])
        let base = paint([.baseColor: 200])
        XCTAssertEqual(Compositor.cpuSample([g, base], .baseColor, 0, 0).x, 128.0 / 255, accuracy: 0.01)
    }

    func testGroupDarkChipSkipsGroup() {
        var g = LayerNode.group(name: "G", children: [paint([.roughness: 255])])
        g.enabledChannels.remove(.roughness)
        XCTAssertEqual(Compositor.cpuSample([g, paint([.roughness: 0])], .roughness, 0, 0).x, 0, accuracy: 0.01)
    }
}
