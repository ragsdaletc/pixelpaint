import MetalKit
import UIKit

/// M0 test view: shows a 32x32 texture with nearest filtering.
/// Apple Pencil paints pixels; fingers are ignored (reserved for the camera later).
final class CanvasMTKView: MTKView {
    var onStatus: ((String) -> Void)?

    private var renderer: Renderer!
    private var canvas = PixelCanvas(width: 32, height: 32)
    private var lastTexel: (Int, Int)?
    private let paintColor: (UInt8, UInt8, UInt8, UInt8) = (139, 46, 46, 255)

    /// Fraction of the shorter screen side the canvas fills.
    static let canvasFraction: CGFloat = 0.9

    override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1)
        isMultipleTouchEnabled = true
        enableSetNeedsDisplay = true
        isPaused = true
        renderer = Renderer(view: self, canvas: canvas)
        delegate = renderer
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: Touch input

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        lastTexel = nil
        handle(touches, event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        handle(touches, event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        lastTexel = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        lastTexel = nil
    }

    private func handle(_ touches: Set<UITouch>, _ event: UIEvent?) {
        for touch in touches {
            guard touch.type == .pencil else {
                onStatus?("Finger: ignored (reserved for camera)")
                continue
            }
            let samples = event?.coalescedTouches(for: touch) ?? [touch]
            var pressure: CGFloat = 0
            for sample in samples {
                if sample.maximumPossibleForce > 0 {
                    pressure = sample.force / sample.maximumPossibleForce
                }
                guard let texel = texel(at: sample.location(in: self)) else {
                    lastTexel = nil
                    continue
                }
                canvas.drawLine(from: lastTexel ?? texel, to: texel, color: paintColor)
                lastTexel = texel
            }
            renderer.upload(canvas)
            setNeedsDisplay()
            let t = lastTexel.map { "(\($0.0), \($0.1))" } ?? "-"
            onStatus?(String(format: "Pencil  pressure %.2f  altitude %.2f  texel %@",
                             pressure, touch.altitudeAngle, t))
        }
    }

    /// Maps a point in the view to a texel, matching the square drawn by the renderer.
    private func texel(at p: CGPoint) -> (Int, Int)? {
        let side = min(bounds.width, bounds.height) * Self.canvasFraction
        let origin = CGPoint(x: bounds.midX - side / 2, y: bounds.midY - side / 2)
        let u = (p.x - origin.x) / side
        let v = (p.y - origin.y) / side
        guard u >= 0, v >= 0, u < 1, v < 1 else { return nil }
        return (Int(u * CGFloat(canvas.width)), Int(v * CGFloat(canvas.height)))
    }
}
