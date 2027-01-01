import SwiftUI

/// How the active material's texture is shown: with hard pixels, or blended.
struct TextureStyle: View {
    @Bindable var doc: PaintDocument

    static let note = "Pixel keeps hard pixels. Smooth blends between them, for painted and realistic textures. Switching doesn\u{2019}t change what you\u{2019}ve painted."

    var body: some View {
        let _ = doc.changes
        Segments("Texture style", selection: Binding(get: { doc.activeMaterialObject.smooth }, set: { doc.setSmooth($0) }),
                 [(false, "Pixel"), (true, "Smooth")])
    }
}
