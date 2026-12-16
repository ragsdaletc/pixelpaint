import XCTest
@testable import PixelPaint

final class ThumbnailTests: XCTestCase {
    private let red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255]

    func testDownsampleNearestKeepsHardPixels() {
        var px: [UInt8] = []
        for _ in 0..<4 { px += red + red + blue + blue }
        let out = LayerThumbnail.downsample(px, w: 4, h: 4, to: 2)
        XCTAssertEqual(out, red + blue + red + blue)
    }

    func testDownsampleUpscalesSmallImages() {
        let px = red + blue + blue + red
        let out = LayerThumbnail.downsample(px, w: 2, h: 2, to: 4)
        XCTAssertEqual(Array(out[0..<16]), red + red + blue + blue)
        XCTAssertEqual(Array(out[48..<64]), blue + blue + red + red)
    }

    func testRevisionIncrements() {
        let p = PixelImage(width: 2, height: 2)
        let r = p.revision
        p.markDirty(0, 0)
        XCTAssertEqual(p.revision, r + 1)
    }

    func testThumbnailChannelForLitIsBaseColor() {
        XCTAssertEqual(ViewMode.lit.thumbnailChannel, .baseColor)
        XCTAssertEqual(ViewMode.normal.thumbnailChannel, .baseColor)
        XCTAssertEqual(ViewMode.height.thumbnailChannel, .height)
    }
}
