import PhotosUI
import SwiftUI

/// The reference picture, floating over Model, UV and Paint.
struct ReferenceOverlay: View {
    @Bindable var doc: PaintDocument

    var body: some View {
        GeometryReader { geo in
            if doc.referenceShown && !doc.referenceBehind { ReferenceCard(doc: doc, room: geo.size).modifier(Arrive(scale: 0.96)) }
        }
        .allowsHitTesting(doc.referenceShown && !doc.referenceBehind)
    }
}

/// Brings the reference picture back from behind the model. It sits beside the 3D view's display menu.
struct ReferenceChip: View {
    @Bindable var doc: PaintDocument

    var body: some View {
        if doc.referenceBehind {
            Button { doc.putReferenceBehind(false) } label: {
                Text("Reference").font(.item).lineLimit(1).fixedSize().foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).frame(height: 36).chipStyle()
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Put the reference picture back in its window")
        }
    }
}

struct ReferenceCard: View {
    @Bindable var doc: PaintDocument
    let room: CGSize

    static let bar: CGFloat = 44
    @State private var picking = false
    @State private var fading = false
    @State private var choosing = false
    @State private var photo: PhotosPickerItem?
    /// Where the card or its size was when the drag began.
    @State private var start: ReferencePicture.Place?
    @State private var picked: RGB8?

    var body: some View {
        let place = doc.reference?.place ?? ReferencePicture.Place()
        let size = Self.size(place, ratio: doc.reference?.ratio ?? 0.6, in: room)
        let middle = Self.middle(place, size: size, in: room)
        VStack(spacing: 0) {
            header(place)
            content(size).frame(width: size.width, height: size.height)
        }
        .frame(width: size.width)
        .background { if !place.pinned { Color.clear.panelStyle() } }
        .shadow(radius: place.pinned ? 0 : 10)
        .position(x: middle.x, y: middle.y)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            item.loadTransferable(type: Data.self) { result in
                DispatchQueue.main.async {
                    if case .success(let data?) = result { doc.setReference(data) }
                    photo = nil
                }
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) { doc.setReference(data) } else { doc.errorMessage = "That image couldn't be read." }
        }
    }

    // MARK: Place on screen

    static func size(_ place: ReferencePicture.Place, ratio: CGFloat, in room: CGSize) -> CGSize {
        let tallest = max(80, room.height - bar - 16)
        let width = max(60, min(place.width, room.width - 16, tallest / max(ratio, 0.01)))
        return CGSize(width: width, height: width * ratio)
    }

    /// The card's middle, kept on screen.
    static func middle(_ place: ReferencePicture.Place, size: CGSize, in room: CGSize) -> CGPoint {
        let half = CGSize(width: size.width / 2, height: (size.height + bar) / 2)
        func keep(_ v: CGFloat, _ half: CGFloat, _ whole: CGFloat) -> CGFloat { min(max(v, half + 4), max(half + 4, whole - half - 4)) }
        return CGPoint(x: keep(place.x * room.width, half.width, room.width), y: keep(place.y * room.height, half.height, room.height))
    }

    /// The place after dragging by `by`, starting from what was shown rather than from beyond the edge.
    static func moved(_ place: ReferencePicture.Place, by: CGSize, size: CGSize, in room: CGSize) -> ReferencePicture.Place {
        var out = place
        let from = middle(place, size: size, in: room)
        out.x = (from.x + by.width) / max(1, room.width)
        out.y = (from.y + by.height) / max(1, room.height)
        let kept = middle(out, size: size, in: room)
        out.x = kept.x / max(1, room.width)
        out.y = kept.y / max(1, room.height)
        return out
    }

    /// The place after pulling the lower right corner, with the upper left one staying put.
    static func pulled(_ place: ReferencePicture.Place, by: CGSize, ratio: CGFloat, in room: CGSize) -> ReferencePicture.Place {
        let old = size(place, ratio: ratio, in: room)
        let from = middle(place, size: old, in: room)
        var out = place
        let limits = ReferencePicture.widths
        out.width = min(max(old.width + (by.width + by.height / max(ratio, 0.01)) / 2, limits.lowerBound), limits.upperBound)
        let new = size(out, ratio: ratio, in: room)
        out.x = (from.x + (new.width - old.width) / 2) / max(1, room.width)
        out.y = (from.y + (new.height - old.height) / 2) / max(1, room.height)
        return out
    }

    // MARK: Parts

    @ViewBuilder
    private func header(_ place: ReferencePicture.Place) -> some View {
        HStack(spacing: 0) {
            if place.pinned {
                Spacer(minLength: 0)
                button("unpin", "Unpin the reference picture") { change { $0.pinned = false } }
                    .chipStyle().padding(.trailing, 4)
            } else {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { putBehind() }
                    .gesture(move)
                    .accessibilityElement()
                    .accessibilityLabel("Reference picture. Drag to move, double-tap to put it behind the model.")
                    .accessibilityAction { putBehind() }
                if doc.reference != nil {
                    if let picked { Stepped(.small).fill(ColorPanel.color(picked)).frame(width: 22, height: 22).padding(.trailing, 4) }
                    button("sliders", "Picture settings") { fading = true }
                        .popover(isPresented: $fading) { settings }
                    button("pin", "Pin the picture in place") {
                        picking = false
                        change { $0.pinned = true }
                        doc.flash("Pinned. Touches go through the picture to the canvas.")
                    }
                }
                button("close", "Hide the reference picture") { doc.referenceShown = false }
            }
        }
        .frame(height: Self.bar)
    }

    private func button(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Icon(icon).frame(width: 40, height: Self.bar).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(Theme.ink).accessibilityLabel(label)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Bar(percent: "Opacity", Binding(get: { doc.reference?.place.opacity ?? 1 },
                                                set: { v in change { $0.opacity = v } }), from: 0.1)
                ToggleIcon(on: picking, systemImage: "picker", label: "Pick a color from the picture") {
                    picking.toggle()
                    fading = false
                    if picking { doc.flash("Touch the picture to pick a color.") }
                }
            }
            PhotosPicker(selection: $photo, matching: .images) { Label("Replace from Photos", icon: "photo") }.frame(height: 44)
            Button("Replace from Files", icon: "folder") {
                fading = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { choosing = true }
            }.frame(height: 44)
            Button("Remove", icon: "trash", role: .destructive) {
                fading = false
                doc.reference = nil
                doc.referenceShown = false
                doc.markEdited()
            }.frame(height: 44)
        }
        .font(.item).padding(16).frame(width: 280).popoverStyle()
    }

    @ViewBuilder
    private func content(_ size: CGSize) -> some View {
        if let picture = doc.reference {
            let pinned = picture.place.pinned
            let rect = picture.look.rect(in: size)
            Image(uiImage: picture.image).resizable()
                .interpolation(rect.width > picture.image.size.width * 2 ? .none : .medium)
                .opacity(picture.place.opacity)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .frame(width: size.width, height: size.height)
                .clipped()
                .allowsHitTesting(false)
                .accessibilityLabel("Reference picture")
                .overlay { if !pinned { touches(size) } }
                .overlay(alignment: .bottomTrailing) { if !pinned { corner } }
        } else {
            VStack(spacing: 6) {
                Text("A picture to work from").font(.item).foregroundStyle(Theme.dim)
                PhotosPicker(selection: $photo, matching: .images) { Label("Photos", icon: "photo").frame(minWidth: 120) }
                Button { choosing = true } label: { Label("Files", icon: "folder").frame(minWidth: 120) }
            }
            .buttonStyle(.panel)
        }
    }

    private var corner: some View {
        Icon("expand", size: 16).rotationEffect(.degrees(90)).foregroundStyle(Theme.ink)
            .frame(width: 28, height: 28).background(Theme.bar.opacity(0.8), in: Stepped(.small))
            .frame(width: 44, height: 44).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { drag in
                    guard let picture = doc.reference else { return }
                    let from = start ?? picture.place
                    start = from
                    doc.reference?.place = Self.pulled(from, by: drag.translation, ratio: picture.ratio, in: room)
                }
                .onEnded { _ in finish() })
            .accessibilityLabel("Resize the reference picture")
    }

    private var move: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { drag in moveWindow(drag.translation) }
            .onEnded { _ in finish() }
    }

    private func moveWindow(_ by: CGSize) {
        guard let picture = doc.reference else { return }
        let from = start ?? picture.place
        start = from
        doc.reference?.place = Self.moved(from, by: by, size: Self.size(from, ratio: picture.ratio, in: room), in: room)
    }

    private func touches(_ size: CGSize) -> some View {
        PictureTouches(picking: picking, move: { moveWindow($0) }, look: { by, scale, p in
            guard let picture = doc.reference else { return }
            doc.reference?.place.look = picture.look.moved(by: by, scale: scale, around: p, in: size)
        }, ended: { finish() }, pick: { p in
            guard let picture = doc.reference else { return }
            let rect = picture.look.rect(in: size)
            guard let color = picture.color((p.x - rect.minX) / rect.width, (p.y - rect.minY) / rect.height) else { return }
            picked = color
            doc.brush.color = color.simd
        }, picked: {
            // A touch beside the picture leaves it ready for another.
            guard let color = picked else { return }
            doc.pickPaletteColor(color)
            picked = nil
            picking = false
        })
    }

    /// What the window shows, behind the model. The window comes back where it was.
    private func putBehind() {
        guard doc.reference != nil else { return }
        picking = false
        doc.putReferenceBehind(true)
        doc.flash("The picture is behind the model. Tap Reference to bring its window back.")
    }

    private func change(_ edit: (inout ReferencePicture.Place) -> Void) {
        guard var place = doc.reference?.place else { return }
        edit(&place)
        doc.reference?.place = place
        doc.markEdited()
    }

    private func finish() {
        start = nil
        doc.markEdited()
    }
}
