import Foundation
import simd

/// The sockets a node shows once split pins are taken into account. A split vector or color
/// pin is replaced in place by one value socket per component, named "<pin>.<component>".
enum NodeSockets {
    /// Component names of a pin type: vector x/y/z, color r/g/b/a; values don't split.
    static func components(_ t: SocketType) -> [String] {
        switch t {
        case .vector: return ["x", "y", "z"]
        case .color: return ["r", "g", "b", "a"]
        case .value: return []
        }
    }

    static func componentSocket(_ pin: String, _ c: String) -> String {
        "\(pin).\(c)"
    }

    /// The pin and component of a component socket ("Vector.x"), or nil for a whole pin.
    static func parent(of socket: String) -> (pin: String, component: String)? {
        guard let dot = socket.firstIndex(of: ".") else { return nil }
        let pin = String(socket[socket.startIndex..<dot])
        let component = String(socket[socket.index(after: dot)...])
        if pin.isEmpty || component.isEmpty { return nil }
        return (pin, component)
    }

    /// True for a Coords input: unconnected means mesh UV, so the unwired components of the split
    /// pin read that component of mesh UV and take no typed-in value. Other non-editable vectors
    /// (Warp Direction) split into editable components with the pin's default per component.
    static func fallsBackToUV(_ s: SocketSpec) -> Bool {
        s.type == .vector && s.name == "Coords"
    }

    /// Inputs in spec order, without those of channels that are off; a split pin is replaced by its components (value sockets,
    /// defaulting like `GraphNode.inputDefault`: 0, alpha 1). Components are editable except
    /// on pins that fall back to mesh UV.
    static func visibleInputs(_ n: GraphNode) -> [SocketSpec] {
        var bare = n
        bare.inputValues = [:]
        var out: [SocketSpec] = []
        for s in n.spec.inputs where s.isVisible(in: n) && !n.hidesInput(s.name) {
            let comps = components(s.type)
            guard !comps.isEmpty, n.split.contains("in:" + s.name) else {
                out.append(s)
                continue
            }
            for c in comps {
                let name = componentSocket(s.name, c)
                out.append(SocketSpec(name, .value, default: bare.inputDefault(name), editable: !fallsBackToUV(s)))
            }
        }
        return out
    }

    /// Outputs in spec order, without those of channels that are off; a split pin is replaced by its component value sockets.
    static func visibleOutputs(_ n: GraphNode) -> [SocketSpec] {
        var out: [SocketSpec] = []
        for s in n.spec.outputs where !n.hidesOutput(s.name) {
            let comps = components(s.type)
            guard !comps.isEmpty, n.split.contains("out:" + s.name) else {
                out.append(s)
                continue
            }
            for c in comps { out.append(SocketSpec(componentSocket(s.name, c), .value)) }
        }
        return out
    }
}
