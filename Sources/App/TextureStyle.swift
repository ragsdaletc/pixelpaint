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

/// How many steps the active material's Height and Normal have.
struct TextureDepth: View {
    @Bindable var doc: PaintDocument

    static let title = "Height and Normal"
    static let note = "16-bit has 65,536 steps instead of 256, so gentle slopes show no bands. These two channels take twice the memory and are exported as 16-bit PNG. Going back to 8-bit rounds them. You can undo that."

    var body: some View {
        let _ = doc.changes
        Segments(Self.title, selection: Binding(get: { doc.activeMaterialObject.deep }, set: { doc.setDeep($0) }),
                 [(false, "8-bit"), (true, "16-bit")])
    }
}
