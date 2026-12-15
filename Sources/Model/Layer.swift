import Foundation

/// Texture channels a layer can hold. Color channels store RGB; scalar channels store
/// their value in R=G=B. Alpha is always coverage. Normals are generated from height.
enum Channel: String, CaseIterable, Identifiable, Hashable, Codable {
    case baseColor, roughness, metallic, opacity, height, emissive, ao
    var id: Self { self }

    var label: String {
        switch self {
        case .baseColor: return "Base color"
        case .roughness: return "Roughness"
        case .metallic: return "Metallic"
        case .opacity: return "Opacity"
        case .height: return "Height"
        case .emissive: return "Emissive"
        case .ao: return "AO"
        }
    }

    var isColor: Bool { self == .baseColor || self == .emissive }

    /// Value of a material where nothing is painted.
    var defaultFill: SIMD4<Float> {
        switch self {
        case .baseColor: return SIMD4(0.55, 0.55, 0.55, 1)
        case .roughness: return SIMD4(repeating: 0.8)
        case .metallic: return SIMD4(repeating: 0)
        case .opacity: return SIMD4(repeating: 1)
        case .height: return SIMD4(repeating: 0.5)
        case .emissive: return SIMD4(0, 0, 0, 1)
        case .ao: return SIMD4(repeating: 1)
        }
    }
}

/// Raw values are passed to the compositing shader.
enum BlendMode: Int, CaseIterable, Identifiable, Hashable {
    case normal = 0, multiply, add, overlay, replace
    var id: Self { self }
    var label: String {
        switch self {
        case .normal: return "Normal"
        case .multiply: return "Multiply"
        case .add: return "Add"
        case .overlay: return "Overlay"
        case .replace: return "Replace"
        }
    }
}

/// A paint layer or a group. Value type, so the whole tree can be snapshotted for undo;
/// the pixel images inside are shared references.
struct LayerNode: Identifiable {
    let id: UUID
    var name: String
    var isGroup: Bool
    var children: [LayerNode] = []
    var images: [Channel: PixelImage] = [:]
    var mask: PixelImage?
    var visible = true
    var opacity: Float = 1
    var blend: BlendMode = .normal
    var lockAlpha = false
    var enabledChannels: Set<Channel> = Set(Channel.allCases)
    var isExpanded = true

    static func paint(name: String, width: Int, height: Int) -> LayerNode {
        LayerNode(id: UUID(), name: name, isGroup: false,
                  images: [.baseColor: PixelImage(width: width, height: height)])
    }

    static func group(name: String, children: [LayerNode]) -> LayerNode {
        LayerNode(id: UUID(), name: name, isGroup: true, children: children)
    }

    /// Deep copy with new ids and copied pixels.
    func duplicated(nameSuffix: String = " copy") -> LayerNode {
        var c = LayerNode(id: UUID(), name: name + nameSuffix, isGroup: isGroup)
        c.children = children.map { $0.duplicated(nameSuffix: "") }
        c.images = images.mapValues { $0.copy() }
        c.mask = mask?.copy()
        c.visible = visible
        c.opacity = opacity
        c.blend = blend
        c.lockAlpha = lockAlpha
        c.enabledChannels = enabledChannels
        c.isExpanded = isExpanded
        return c
    }

    func resized(width: Int, height: Int) -> LayerNode {
        var c = self
        c.children = children.map { $0.resized(width: width, height: height) }
        c.images = images.mapValues { $0.resizedNearest(width: width, height: height) }
        c.mask = mask?.resizedNearest(width: width, height: height)
        return c
    }
}

struct LayerRowItem: Identifiable {
    let node: LayerNode
    let depth: Int
    var id: UUID { node.id }
}

/// Tree helpers. Index 0 is the TOP of the stack.
extension Array where Element == LayerNode {
    func find(_ id: UUID) -> LayerNode? {
        for n in self {
            if n.id == id { return n }
            if let f = n.children.find(id) { return f }
        }
        return nil
    }

    @discardableResult
    mutating func update(_ id: UUID, _ body: (inout LayerNode) -> Void) -> Bool {
        for i in indices {
            if self[i].id == id {
                body(&self[i])
                return true
            }
            if self[i].children.update(id, body) { return true }
        }
        return false
    }

    @discardableResult
    mutating func removeNode(_ id: UUID) -> LayerNode? {
        if let i = firstIndex(where: { $0.id == id }) {
            return remove(at: i)
        }
        for i in indices {
            if let r = self[i].children.removeNode(id) { return r }
        }
        return nil
    }

    func location(of id: UUID, parent: UUID? = nil) -> (parent: UUID?, index: Int)? {
        for (i, n) in enumerated() {
            if n.id == id { return (parent, i) }
            if let l = n.children.location(of: id, parent: n.id) { return l }
        }
        return nil
    }

    func siblings(parent: UUID?) -> [LayerNode] {
        guard let p = parent else { return self }
        return find(p)?.children ?? []
    }

    mutating func insertNode(_ node: LayerNode, parent: UUID?, at index: Int) {
        if let p = parent {
            update(p) { g in
                g.children.insert(node, at: Swift.min(Swift.max(index, 0), g.children.count))
            }
        } else {
            insert(node, at: Swift.min(Swift.max(index, 0), count))
        }
    }

    /// Moves a node up one step. Entering an expanded group above puts it at the group's
    /// bottom; moving past the top of its group takes it out, just above the group.
    mutating func moveUp(_ id: UUID) {
        guard let loc = location(of: id) else { return }
        let sibs = siblings(parent: loc.parent)
        if loc.index > 0 {
            let above = sibs[loc.index - 1]
            guard let node = removeNode(id) else { return }
            if above.isGroup && above.isExpanded {
                update(above.id) { g in g.children.append(node) }
            } else {
                insertNode(node, parent: loc.parent, at: loc.index - 1)
            }
        } else if let p = loc.parent {
            guard let node = removeNode(id), let ploc = location(of: p) else { return }
            insertNode(node, parent: ploc.parent, at: ploc.index)
        }
    }

    mutating func moveDown(_ id: UUID) {
        guard let loc = location(of: id) else { return }
        let sibs = siblings(parent: loc.parent)
        if loc.index < sibs.count - 1 {
            let below = sibs[loc.index + 1]
            guard let node = removeNode(id) else { return }
            if below.isGroup && below.isExpanded {
                update(below.id) { g in g.children.insert(node, at: 0) }
            } else {
                insertNode(node, parent: loc.parent, at: loc.index + 1)
            }
        } else if let p = loc.parent {
            guard let node = removeNode(id), let ploc = location(of: p) else { return }
            insertNode(node, parent: ploc.parent, at: ploc.index + 1)
        }
    }

    /// True if the node and all of its parent groups are visible.
    func isEffectivelyVisible(_ id: UUID) -> Bool {
        for n in self {
            if n.id == id { return n.visible }
            if n.children.find(id) != nil {
                return n.visible && n.children.isEffectivelyVisible(id)
            }
        }
        return false
    }

    func flattened(depth: Int = 0) -> [LayerRowItem] {
        var out: [LayerRowItem] = []
        for n in self {
            out.append(LayerRowItem(node: n, depth: depth))
            if n.isGroup && n.isExpanded {
                out += n.children.flattened(depth: depth + 1)
            }
        }
        return out
    }

    func resized(width: Int, height: Int) -> [LayerNode] {
        map { $0.resized(width: width, height: height) }
    }

    /// True if any layer in the tree has pixels for this channel.
    func usesChannel(_ channel: Channel) -> Bool {
        contains { $0.images[channel] != nil || $0.children.usesChannel(channel) }
    }
}
