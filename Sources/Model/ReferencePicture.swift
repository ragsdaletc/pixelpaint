import Metal
import UIKit

/// A picture to look at while working. It floats over the canvas and is saved with the project.
struct ReferencePicture {
    /// How it's saved with a project: a picture file and where it floats.
    struct Record: Codable, Equatable {
        var blob = 0
        var place = Place()
        var shown = true
    }

    struct Place: Codable, Equatable {
        /// The middle, as a part of the screen's width and height.
        var x: CGFloat = 0.3
        var y: CGFloat = 0.45
        /// In points.
        var width: CGFloat = 320
        var opacity = 1.0
        /// Stays where it is and lets touches through to the canvas.
        var pinned = false
        /// Nil shows the whole picture.
        var look: Look?
        /// Fills the 3D view behind the model instead of floating in its window.
        var behind: Bool?
    }

    /// Which part of the picture its window shows.
    struct Look: Codable, Equatable {
        /// 1 fits the picture to its window. Below that there's empty space around it.
        var zoom: CGFloat = 1
        /// The point of the picture in the middle of the window, from 0 to 1. Any point can be there, corners too.
        var x: CGFloat = 0.5
        var y: CGFloat = 0.5

        static let zooms: ClosedRange<CGFloat> = 0.6...24

        var kept: Look {
            func inside(_ v: CGFloat, _ r: ClosedRange<CGFloat>, _ or: CGFloat) -> CGFloat { v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : or }
            return Look(zoom: inside(zoom, Self.zooms, 1), x: inside(x, 0...1, 0.5), y: inside(y, 0...1, 0.5))
        }

        /// The whole picture's place in a window with the picture's shape.
        func rect(in window: CGSize) -> CGRect {
            let w = window.width * zoom, h = window.height * zoom
            return CGRect(x: window.width / 2 - x * w, y: window.height / 2 - y * h, width: w, height: h)
        }

        /// After two fingers moved by `by` and spread by `scale` around a point of the window.
        func moved(by: CGSize, scale: CGFloat, around p: CGPoint, in window: CGSize) -> Look {
            guard window.width > 0, window.height > 0 else { return self }
            let old = rect(in: window)
            var out = self
            out.zoom = min(max(zoom * scale, Self.zooms.lowerBound), Self.zooms.upperBound)
            // What was under the fingers stays under them.
            let under = CGPoint(x: (p.x - old.minX) / old.width, y: (p.y - old.minY) / old.height)
            out.x = under.x - (p.x + by.width - window.width / 2) / (window.width * out.zoom)
            out.y = under.y - (p.y + by.height - window.height / 2) / (window.height * out.zoom)
            return out.kept
        }

        /// The whole picture's place behind the model. What the window showed fits inside the view, unstretched.
        func backdrop(in view: CGSize, ratio: CGFloat) -> CGRect {
            let width = min(view.width, view.height / max(ratio, 0.01)), height = width * ratio
            return rect(in: CGSize(width: width, height: height)).offsetBy(dx: (view.width - width) / 2, dy: (view.height - height) / 2)
        }
    }

    static let widths: ClosedRange<CGFloat> = 140...1200

    let data: Data
    let image: UIImage
    private let pixels: [UInt8]
    private let across: Int
    private let down: Int
    private final class Upload { var texture: MTLTexture? }
    private let upload = Upload()
    var place = Place()

    /// `data` as `prepare` made it.
    init?(data: Data, place: Place = Place()) {
        guard let image = UIImage(data: data), let read = PixelImage.decodeRGBA(data) else { return nil }
        self.data = data
        self.image = image
        pixels = read.bytes
        across = read.width
        down = read.height
        self.place = place
        self.place.width = min(max(place.width, Self.widths.lowerBound), Self.widths.upperBound)
        self.place.opacity = min(max(place.opacity, 0.1), 1)
        self.place.look = place.look?.kept
    }

    var look: Look { place.look ?? Look() }

    /// The picture for the 3D view, made the first time it's needed.
    func texture() -> MTLTexture? {
        if let made = upload.texture { return made }
        let gpu = GPU.shared
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: across, height: down, mipmapped: true)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let texture = gpu.device.makeTexture(descriptor: desc) else { return nil }
        pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(0, 0, across, down), mipmapLevel: 0, withBytes: base, bytesPerRow: across * 4)
        }
        if texture.mipmapLevelCount > 1, let commands = gpu.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            commands.commit()
        }
        upload.texture = texture
        return texture
    }

    /// Height for each point of width.
    var ratio: CGFloat { CGFloat(down) / CGFloat(across) }

    /// The color at a point of the picture, both from 0 to 1. Nil where it's see-through.
    func color(_ x: CGFloat, _ y: CGFloat) -> RGB8? {
        guard (0...1).contains(x), (0...1).contains(y) else { return nil }
        let i = (min(down - 1, Int(y * CGFloat(down))) * across + min(across - 1, Int(x * CGFloat(across)))) * 4
        guard pixels[i + 3] > 0 else { return nil }
        return RGB8(pixels[i], pixels[i + 1], pixels[i + 2])
    }

    /// Turns a photo upright and makes it no larger than a project needs. Small pictures keep their exact pixels.
    static func prepare(_ data: Data, longest: CGFloat = 2048) -> Data? {
        guard let source = UIImage(data: data), source.size.width > 0, source.size.height > 0 else { return nil }
        let size = CGSize(width: source.size.width * source.scale, height: source.size.height * source.scale)
        let shrink = min(1, longest / max(size.width, size.height))
        if shrink == 1, source.imageOrientation == .up, data.count < 4_000_000 { return data }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let fit = CGSize(width: max(1, (size.width * shrink).rounded()), height: max(1, (size.height * shrink).rounded()))
        let drawn = UIGraphicsImageRenderer(size: fit, format: format).image { _ in source.draw(in: CGRect(origin: .zero, size: fit)) }
        guard let png = drawn.pngData() else { return nil }
        return png.count < 4_000_000 ? png : drawn.jpegData(compressionQuality: 0.9)
    }
}

extension PaintDocument {
    /// The picture is behind the model rather than in its window.
    var referenceBehind: Bool { referenceShown && reference?.place.behind == true }

    func putReferenceBehind(_ on: Bool) {
        guard reference != nil else { return }
        reference?.place.behind = on ? true : nil
        markEdited()
        requestRedraw()
    }

    func setReference(_ data: Data) {
        // Another picture starts out whole, in the same window.
        var place = reference?.place ?? ReferencePicture.Place()
        place.look = nil
        guard let ready = ReferencePicture.prepare(data), let picture = ReferencePicture(data: ready, place: place) else {
            errorMessage = "That image couldn't be read."
            return
        }
        reference = picture
        referenceShown = true
        markEdited()
    }
}
