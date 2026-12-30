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
    }

    static let widths: ClosedRange<CGFloat> = 140...1200

    let data: Data
    let image: UIImage
    private let pixels: [UInt8]
    private let across: Int
    private let down: Int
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
    func setReference(_ data: Data) {
        guard let ready = ReferencePicture.prepare(data), let picture = ReferencePicture(data: ready, place: reference?.place ?? .init()) else {
            errorMessage = "That image couldn't be read."
            return
        }
        reference = picture
        referenceShown = true
        markEdited()
    }
}
