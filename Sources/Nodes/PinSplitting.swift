import Foundation
import simd

/// A graph ready for the evaluator: split pins rewritten into hidden split/combine nodes,
/// groups flattened. `owner` maps each hidden node to the node whose pin it stands for;
/// `outputAlias` maps each group output pin to the flattened socket it carries.
struct EvaluationGraph {
    let graph: NodeGraph
    let owner: [UUID: UUID]
    var outputAlias: [OutputRef: OutputRef] = [:]
    /// The hidden split node standing for each split output (owner's flat id, pin name).
    /// Inside groups it is the flattened hidden id, not one derived from the owner's flat id.
    var splitOutputs: [OutputRef: UUID] = [:]
}

extension UUID {
    /// A deterministic id derived from `base`: FNV-1a 64-bit of the salt, XORed into both
    /// 8-byte halves of the base.
    static func derived(from base: UUID, salt: String) -> UUID {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in salt.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        var u = base.uuid
        withUnsafeMutableBytes(of: &u) { buf in
            for i in 0..<8 {
                let byte = UInt8(truncatingIfNeeded: h >> UInt64(8 * i))
                buf[i] ^= byte
                buf[i + 8] ^= byte
            }
        }
        return UUID(uuid: u)
    }
}

extension NodeGraph {
    private static func pinKey(_ pin: String, isInput: Bool) -> String {
        (isInput ? "in:" : "out:") + pin
    }

    /// Splits a vector or color pin into component pins. Links on the whole pin are removed;
    /// on an input the whole typed-in value (or default) becomes per-component values.
    /// No-op on value pins, unknown pins and pins already split.
    mutating func splitPin(_ node: UUID, _ pin: String, isInput: Bool) {
        guard let i = nodes.firstIndex(where: { $0.id == node }) else { return }
        let spec = nodes[i].spec
        guard let socket = (isInput ? spec.inputs : spec.outputs).first(where: { $0.name == pin }) else { return }
        let comps = NodeSockets.components(socket.type)
        let key = Self.pinKey(pin, isInput: isInput)
        guard !comps.isEmpty, !nodes[i].split.contains(key) else { return }
        if isInput {
            links.removeAll { $0.to == node && $0.toSocket == pin }
            let whole = nodes[i].inputDefault(pin)
            for (k, c) in comps.enumerated() {
                nodes[i].inputValues[NodeSockets.componentSocket(pin, c)] = .float(whole[k])
            }
            nodes[i].inputValues[pin] = nil
        } else {
            links.removeAll { $0.from == node && $0.fromSocket == pin }
        }
        nodes[i].split.insert(key)
    }

    /// Joins a split pin again. Component links are removed; on an input the component values
    /// fold back into the whole typed-in value.
    mutating func combinePin(_ node: UUID, _ pin: String, isInput: Bool) {
        guard let i = nodes.firstIndex(where: { $0.id == node }) else { return }
        let key = Self.pinKey(pin, isInput: isInput)
        guard nodes[i].split.contains(key) else { return }
        nodes[i].split.remove(key)
        func isComponent(_ socket: String) -> Bool { NodeSockets.parent(of: socket)?.pin == pin }
        if isInput {
            links.removeAll { $0.to == node && isComponent($0.toSocket) }
        } else {
            links.removeAll { $0.from == node && isComponent($0.fromSocket) }
        }
        guard isInput else { return }
        let spec = nodes[i].spec
        guard let socket = spec.inputs.first(where: { $0.name == pin }) else { return }
        let comps = NodeSockets.components(socket.type)
        var whole = SIMD4<Float>(0, 0, 0, 1)
        for (k, c) in comps.enumerated() {
            let name = NodeSockets.componentSocket(pin, c)
            whole[k] = nodes[i].inputDefault(name).x
            nodes[i].inputValues[name] = nil
        }
        switch socket.type {
        case .color: nodes[i].inputValues[pin] = .color(whole)
        case .vector: nodes[i].inputValues[pin] = .vector(SIMD3<Float>(whole.x, whole.y, whole.z))
        case .value: break
        }
    }

    /// The graph the evaluator runs: each split output P on N gets a hidden Split vector /
    /// Split color node (id derived from N with salt "out:P") reading N.P, and component links
    /// leave from its outputs; each split input gets a hidden Combine vector / Combine color
    /// node (salt "in:P") feeding N.P, holding the component typed-in values. In the result no
    /// pin is split and every link names a spec socket (stale links are dropped).
    /// A split Coords pin (`NodeSockets.fallsBackToUV`) also gets a hidden UV node (salt
    /// "uv:in:P") and Split vector (salt "uvsplit:in:P") feeding its unwired components.
    /// Then each group is flattened (`spliceGroups`): no `.group`, `.groupInputs` or
    /// `.groupOutputs` node is left at this level, and the root's images are kept.
    func expandedForEvaluation() -> EvaluationGraph {
        var g = self
        var owner: [UUID: UUID] = [:]
        var splits: [OutputRef: UUID] = [:]
        for (ni, n) in nodes.enumerated() where !n.split.isEmpty {
            let spec = n.spec
            for out in spec.outputs where n.split.contains("out:" + out.name) {
                let comps = NodeSockets.components(out.type)
                guard !comps.isEmpty else { continue }
                let kind: NodeKind = out.type == .vector ? .splitVector : .splitColor
                let hspec = kind.spec
                let hid = UUID.derived(from: n.id, salt: "out:" + out.name)
                g.nodes.append(GraphNode(id: hid, kind: kind, position: n.position, params: [:], exposed: []))
                owner[hid] = n.id
                splits[OutputRef(node: n.id, socket: out.name)] = hid
                g.links.removeAll { $0.from == n.id && $0.fromSocket == out.name }
                for li in g.links.indices where g.links[li].from == n.id {
                    guard let p = NodeSockets.parent(of: g.links[li].fromSocket), p.pin == out.name,
                          let ci = comps.firstIndex(of: p.component) else { continue }
                    g.links[li].from = hid
                    g.links[li].fromSocket = hspec.outputs[ci].name
                }
                g.links.append(NodeLink(from: n.id, fromSocket: out.name, to: hid, toSocket: hspec.inputs[0].name))
            }
            for input in spec.inputs where n.split.contains("in:" + input.name) {
                let comps = NodeSockets.components(input.type)
                guard !comps.isEmpty else { continue }
                // With nothing wired into its parts, an Image node still shows its picture.
                if n.kind == .image, input.name == "Color", !isWired(n.id, input.name) { continue }
                let kind: NodeKind = input.type == .vector ? .combineVector : .combineColor
                let hspec = kind.spec
                let hid = UUID.derived(from: n.id, salt: "in:" + input.name)
                var hidden = GraphNode(id: hid, kind: kind, position: n.position, params: [:], exposed: [])
                for (ci, c) in comps.enumerated() {
                    let comp = NodeSockets.componentSocket(input.name, c)
                    if let v = n.inputValues[comp] {
                        hidden.inputValues[hspec.inputs[ci].name] = v
                    } else if !NodeSockets.fallsBackToUV(input) {
                        // Unset component: the pin's neutral value (Warp Direction: 0.5), not zero.
                        hidden.inputValues[hspec.inputs[ci].name] = .float(n.inputDefault(comp).x)
                    }
                }
                g.nodes.append(hidden)
                owner[hid] = n.id
                g.links.removeAll { $0.to == n.id && $0.toSocket == input.name }
                for li in g.links.indices where g.links[li].to == n.id {
                    guard let p = NodeSockets.parent(of: g.links[li].toSocket), p.pin == input.name,
                          let ci = comps.firstIndex(of: p.component) else { continue }
                    g.links[li].to = hid
                    g.links[li].toSocket = hspec.inputs[ci].name
                }
                g.links.append(NodeLink(from: hid, fromSocket: hspec.outputs[0].name, to: n.id, toSocket: input.name))
                if NodeSockets.fallsBackToUV(input) {
                    let unwired = hspec.inputs.indices.filter { ci in
                        !g.links.contains { $0.to == hid && $0.toSocket == hspec.inputs[ci].name }
                    }
                    if !unwired.isEmpty {
                        let uvID = UUID.derived(from: n.id, salt: "uv:in:" + input.name)
                        let uvSplitID = UUID.derived(from: n.id, salt: "uvsplit:in:" + input.name)
                        let sspec = NodeKind.splitVector.spec
                        g.nodes.append(GraphNode(id: uvID, kind: .uv, position: n.position, params: [:], exposed: []))
                        g.nodes.append(GraphNode(id: uvSplitID, kind: .splitVector, position: n.position,
                                                 params: [:], exposed: []))
                        owner[uvID] = n.id
                        owner[uvSplitID] = n.id
                        g.links.append(NodeLink(from: uvID, fromSocket: "Vector", to: uvSplitID,
                                                toSocket: sspec.inputs[0].name))
                        for ci in unwired where ci < sspec.outputs.count {
                            g.links.append(NodeLink(from: uvSplitID, fromSocket: sspec.outputs[ci].name,
                                                    to: hid, toSocket: hspec.inputs[ci].name))
                        }
                    }
                }
            }
            g.nodes[ni].split = []
        }
        // Stage 2: groups (inside-out) become their inner nodes under flattened ids.
        var alias: [OutputRef: OutputRef] = [:]
        NodeGraph.spliceGroups(&g, owner: &owner, alias: &alias, splits: &splits)
        // Drop links whose ends or sockets don't exist (e.g. component links on unsplit pins).
        // Group inputs / outputs (left in a subgraph's own expansion) take sockets from their pins.
        var specs: [NodeKind: NodeSpec] = [:]
        var nodeSpecs: [UUID: NodeSpec] = [:]
        for n in g.nodes where nodeSpecs[n.id] == nil {
            switch n.kind {
            case .group, .groupInputs, .groupOutputs, .hlsl, .anchorInput:
                nodeSpecs[n.id] = n.spec
            default:
                if let s = specs[n.kind] {
                    nodeSpecs[n.id] = s
                } else {
                    let s = n.kind.spec
                    specs[n.kind] = s
                    nodeSpecs[n.id] = s
                }
            }
        }
        g.links.removeAll { l in
            guard let src = nodeSpecs[l.from], let dst = nodeSpecs[l.to] else { return true }
            return !src.outputs.contains { $0.name == l.fromSocket } || !dst.inputs.contains { $0.name == l.toSocket }
        }
        return EvaluationGraph(graph: g, owner: owner, outputAlias: alias, splitOutputs: splits)
    }
}
