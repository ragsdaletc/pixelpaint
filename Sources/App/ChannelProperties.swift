import SwiftUI

struct ChannelProperties: View {
    @Bindable var doc: PaintDocument
    let layer: LayerNode

    var body: some View {
        let _ = doc.changes
        VStack(spacing: 4) {
            ForEach(Channel.allCases) { channel in
                Divider()
                ChannelControls(doc: doc, layer: layer, channel: channel)
            }
        }
    }
}

private struct ChannelControls: View {
    @Bindable var doc: PaintDocument
    let layer: LayerNode
    let channel: Channel

    private var enabled: Bool { layer.enabledChannels.contains(channel) }
    private var current: ChannelBlend { doc.activeMaterialObject.activeLayer?.blend(for: channel) ?? .normal }

    var body: some View {
        let _ = doc.changes
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    doc.setLayerChannel(channel, !enabled)
                } label: {
                    HStack(spacing: 6) {
                        Icon(enabled ? "choiceon" : "choiceoff")
                            .foregroundStyle(enabled ? Theme.accent : Theme.dim)
                        Text(channel.label).font(.section)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(enabled ? "On" : "Off")
                Spacer(minLength: 0)
                if !layer.isAdjustment { blendMenu.disabled(!enabled) }
                else if channel == .normal { Text("No effect").font(.note).foregroundStyle(Theme.dim) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            if !layer.isAdjustment {
                Bar(percent: "Opacity", Binding(get: { Double(current.opacity) }, set: { value in
                    var blend = current
                    blend.opacity = Float(value)
                    doc.setChannelBlend(channel, blend)
                }), onStart: { doc.beginLayerPropertyEdit() })
                .disabled(!enabled)
            }
        }
    }

    /// Any blend mode lays a normal on the ones below, unless it takes their place.
    private var mode: BlendMode {
        channel == .normal && !BlendMode.forNormals.contains(current.mode) ? .normal : current.mode
    }

    @ViewBuilder private func choices(_ modes: [BlendMode]) -> some View {
        ForEach(modes.filter { $0 != .passthrough || layer.isGroup }) { one in
            Button {
                doc.beginLayerPropertyEdit()
                var b = current
                b.mode = one
                doc.setChannelBlend(channel, b)
            } label: {
                if one == mode { Label(one.label(on: channel), icon: "check") } else { Text(one.label(on: channel)) }
            }
        }
    }

    private var blendMenu: some View {
        Menu {
            if channel == .normal {
                choices(BlendMode.forNormals)
            } else {
                ForEach(BlendMode.groups, id: \.title) { group in
                    Section(group.title) { choices(group.modes) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(mode.label(on: channel)).font(.item)
                Icon("down", size: 16)
            }
            .frame(minHeight: 44)
        }
        .accessibilityLabel("\(channel.label) blend mode")
        .accessibilityValue(mode.label(on: channel))
    }
}
