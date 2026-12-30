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

    private var blendMenu: some View {
        Menu {
            ForEach(BlendMode.groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.modes.filter { $0 != .passthrough || layer.isGroup }) { mode in
                        Button {
                            doc.beginLayerPropertyEdit()
                            var b = current
                            b.mode = mode
                            doc.setChannelBlend(channel, b)
                        } label: {
                            if mode == current.mode { Label(mode.label, icon: "check") } else { Text(mode.label) }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(current.mode.label).font(.item)
                Icon("down", size: 16)
            }
            .frame(minHeight: 44)
        }
        .accessibilityLabel("\(channel.label) blend mode")
        .accessibilityValue(current.mode.label)
    }
}
