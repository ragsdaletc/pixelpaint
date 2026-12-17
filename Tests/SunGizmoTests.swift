import XCTest
import Foundation
import simd
@testable import PixelPaint

final class SunGizmoTests: XCTestCase {
    private func assertClose(_ a: SIMD3<Float>, _ b: SIMD3<Float>, accuracy: Float = 1e-4,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(a.z, b.z, accuracy: accuracy, file: file, line: line)
    }

    func testCenterPointsAtViewer() {
        assertClose(SunGizmo.cameraDirection(discPoint: .zero, radius: 30), SIMD3<Float>(0, 0, 1))
    }

    func testRightEdge() {
        assertClose(SunGizmo.cameraDirection(discPoint: CGPoint(x: 30, y: 0), radius: 30), SIMD3<Float>(1, 0, 0))
    }

    func testUpIsNegativeScreenY() {
        assertClose(SunGizmo.cameraDirection(discPoint: CGPoint(x: 0, y: -30), radius: 30), SIMD3<Float>(0, 1, 0))
    }

    func testOutsideClampsToRim() {
        assertClose(SunGizmo.cameraDirection(discPoint: CGPoint(x: 60, y: 0), radius: 30), SIMD3<Float>(1, 0, 0))
    }

    func testDiscRoundTrip() {
        let r: CGFloat = 25
        for i in 0..<10 {
            let a = Double(i) * 0.6
            let d = Double(i) * 2.2
            let p = CGPoint(x: CGFloat(cos(a) * d), y: CGFloat(sin(a) * d))
            let back = SunGizmo.discPoint(cameraDirection: SunGizmo.cameraDirection(discPoint: p, radius: r), radius: r)
            XCTAssertEqual(back.x, p.x, accuracy: 0.5)
            XCTAssertEqual(back.y, p.y, accuracy: 0.5)
        }
    }

    func testBehindModelShowsOnRim() {
        let p = SunGizmo.discPoint(cameraDirection: simd_normalize(SIMD3<Float>(0.3, 0.4, -0.8)), radius: 20)
        XCTAssertEqual(Double(hypot(p.x, p.y)), 20, accuracy: 0.01)
    }

    func testWorldCameraRoundTrip() {
        let f = simd_normalize(SIMD3<Float>(-0.3, -0.5, -0.8))
        let r = simd_normalize(simd_cross(f, SIMD3<Float>(0, 1, 0)))
        let u = simd_cross(r, f)
        let cam = CameraBasis(eye: SIMD3<Float>(1, 2, 3), right: r, up: u, forward: f)
        let d = simd_normalize(SIMD3<Float>(0.2, -0.6, 0.7))
        assertClose(SunGizmo.toCamera(SunGizmo.toWorld(d, camera: cam), camera: cam), d)
        // Toward the viewer is back along the view direction.
        assertClose(SunGizmo.toWorld(SIMD3<Float>(0, 0, 1), camera: cam), -f)
    }

    func testProjectSavesLight() throws {
        let doc = PaintDocument()
        let light = simd_normalize(SIMD3<Float>(-0.5, 0.2, 0.9))
        doc.lightDirection = light
        let saved = ProjectFile.snapshot(doc).manifest.lightDir
        XCTAssertEqual(saved?.count, 3)
        assertClose(SunGizmo.direction(saved: saved), light)
    }

    func testOldProjectGetsDefaultLight() throws {
        let doc = PaintDocument()
        var manifest = ProjectFile.snapshot(doc).manifest
        manifest.lightDir = [1, 0, 0]
        let data = try JSONEncoder().encode(manifest)
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj.removeValue(forKey: "lightDir")
        let old = try JSONSerialization.data(withJSONObject: obj)
        let back = try JSONDecoder().decode(ProjectFile.Manifest.self, from: old)
        XCTAssertNil(back.lightDir)
        assertClose(SunGizmo.direction(saved: back.lightDir), SunGizmo.defaultDirection)
        assertClose(SunGizmo.direction(saved: [0, 0, 0]), SunGizmo.defaultDirection)
    }

    func testNewDocumentUsesDefaultLight() {
        assertClose(PaintDocument().lightDirection, SunGizmo.defaultDirection)
    }
}

final class SunArrowTests: XCTestCase {
    /// Camera looking down -z with +x right and +y up (camera space = world space).
    private let cam = CameraBasis(eye: SIMD3<Float>(0, 0, 5), right: SIMD3<Float>(1, 0, 0),
                                  up: SIMD3<Float>(0, 1, 0), forward: SIMD3<Float>(0, 0, -1))

    func testLightFromBottomLeftPointsUpRight() {
        let light = simd_normalize(SIMD3<Float>(-1, -1, 0)) // toward the light: bottom-left
        let a = SunGizmo.arrow(light: light, camera: cam, radius: 20)
        XCTAssertGreaterThan(a.head.x, 10)
        XCTAssertLessThan(a.head.y, -10) // screen y down: up
        XCTAssertEqual(a.tail.x, -a.head.x, accuracy: 0.001)
        XCTAssertFalse(a.endOn)
    }

    func testEndOnWhenLightIsBehindTheViewer() {
        let a = SunGizmo.arrow(light: SIMD3<Float>(0, 0, 1), camera: cam, radius: 20)
        XCTAssertTrue(a.endOn)
        XCTAssertFalse(a.towardViewer) // light behind the camera travels away from it
    }

    func testDragRightTurnsNearEndRight() {
        // Light straight behind the model (travels toward the viewer); a quarter turn right.
        let light = SIMD3<Float>(0, 0, -1)
        let quarter = CGFloat(Float.pi / 2 / SunGizmo.radiansPerPoint)
        let out = SunGizmo.rotated(light, drag: CGSize(width: quarter, height: 0), camera: cam)
        XCTAssertEqual(out.x, -1, accuracy: 0.001) // light now from the left: arrow points right
        XCTAssertEqual(simd_length(out), 1, accuracy: 0.001)
    }

    func testDragDownTurnsNearEndDown() {
        let light = SIMD3<Float>(0, 0, -1)
        let quarter = CGFloat(Float.pi / 2 / SunGizmo.radiansPerPoint)
        let out = SunGizmo.rotated(light, drag: CGSize(width: 0, height: quarter), camera: cam)
        XCTAssertEqual(out.y, 1, accuracy: 0.001) // light now from above: arrow points down
    }

    func testSmallDragIsSmallTurn() {
        let light = SunGizmo.defaultDirection
        let out = SunGizmo.rotated(light, drag: CGSize(width: 1, height: 0), camera: cam)
        XCTAssertGreaterThan(simd_dot(out, light), 0.99)
    }
}
