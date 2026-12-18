import SwiftUI
import UniformTypeIdentifiers

struct SourceControls: View {
    @ObservedObject var doc: PaintDocument
    let layer: LayerNode
    @State private var importing = false
    @State private var target: Channel?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Texture sources").font(.headline)
            ForEach(Channel.allCases) { ch in
                if layer.isFill || layer.sources[ch] != nil {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(ch.label)
                            if let image = layer.sources[ch] {
                                Text("\(image.width) × \(image.height)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let source = layer.sources[ch] {
                            if let img = LayerThumbnail.image(source, keyPrefix: "source-\(layer.id)-\(ch.rawValue)") {
                                Image(uiImage: img).interpolation(.none).resizable().frame(width: 32, height: 32)
                            }
                            Menu {
                                Button("Replace image") { target = ch; importing = true }
                                if layer.isFill {
                                    if layer.overrides[ch] == nil {
                                        Button("Use independent mapping") {
                                            doc.setMapping(layer.mapping, layer: layer.id, channel: ch)
                                        }
                                    } else {
                                        Button("Use shared mapping") { doc.linkSource(ch, layer: layer.id) }
                                    }
                                    Button("Remove image", role: .destructive) {
                                        doc.assignSource(nil, channel: ch, layer: layer.id)
                                    }
                                }
                            } label: {
                                Image(systemName: layer.overrides[ch] == nil ? "link" : "slider.horizontal.3")
                                    .frame(width: 38, height: 36)
                            }.accessibilityLabel("Edit \(ch.label) source")
                        } else {
                            Button("Add image") { target = ch; importing = true }.font(.callout)
                        }
                    }
                    if layer.overrides[ch] != nil {
                        TextureMappingControls(doc: doc, layer: layer, channel: ch)
                    }
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            guard let ch = target else { return }
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                guard let decoded = PixelImage.decodeRGBA(data) else {
                    failure = "Choose an image up to 8192 pixels on each side."
                    return
                }
                doc.assignSource(PaintDocument.sourceImage(decoded, channel: ch), channel: ch, layer: layer.id)
            } catch {
                if (error as NSError).code != NSUserCancelledError { failure = error.localizedDescription }
            }
        }
        .alert("Image unavailable", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }
}
