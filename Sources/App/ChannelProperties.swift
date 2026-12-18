import SwiftUI

struct ChannelProperties: View {
    @ObservedObject var doc: PaintDocument
    let layer: LayerNode

    var body: some View {
        VStack(spacing: 4) {
            ForEach(Channel.allCases) { channel in
                Divider()
                ChannelControls(doc: doc, layer: layer, channel: channel)
            }
        }
    }
}

private struct ChannelControls: View {
    @ObservedObject var doc: PaintDocument
    let layer: LayerNode
    let channel: Channel

    private var enabled: Bool { layer.enabledChannels.contains(channel) }
    private var current: ChannelBlend { doc.activeMaterialObject.activeLayer?.blend(for: channel) ?? .normal }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    doc.setLayerChannel(channel, !enabled)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(enabled ? Color.accentColor : Color.secondary)
                        Text(channel.label).font(.subheadline.weight(.medium))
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
                HStack(spacing: 8) {
                    Slider(value: Binding(get: { Double(current.opacity) }, set: { value in
                        var blend = current
                        blend.opacity = Float(value)
                        doc.setChannelBlend(channel, blend)
                    }), in: 0...1, onEditingChanged: { editing in
                        if editing { doc.beginLayerPropertyEdit() }
                    })
                    .accessibilityLabel("\(channel.label) opacity")
                    Text("\(Int((current.opacity * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                        .accessibilityHidden(true)
                }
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
                            if mode == current.mode { Label(mode.label, systemImage: "checkmark") } else { Text(mode.label) }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(current.mode.label).font(.subheadline)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .frame(minHeight: 44)
        }
        .accessibilityLabel("\(channel.label) blend mode")
        .accessibilityValue(current.mode.label)
    }
}
