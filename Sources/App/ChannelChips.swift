import SwiftUI

/// One row of channel chips: lit = the layer uses that channel. Tap toggles; long-press
/// sets the channel's blend mode and opacity.
struct ChannelChips: View {
    @ObservedObject var doc: PaintDocument
    let layer: LayerNode
    @State private var editing: Channel?

    private var allowsBlend: Bool { !layer.isAdjustment }

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(PanelFit.chipRows(Array(Channel.allCases)).enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(row) { ch in chip(ch) }
                    // Short last row keeps the same chip width as the full ones.
                    ForEach(0..<(4 - row.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                }
            }
        }
        .popover(item: $editing) { ch in
            ChannelBlendEditor(doc: doc, layer: layer, channel: ch)
                .frame(width: 300)
                .padding()
        }
    }

    private func chip(_ ch: Channel) -> some View {
        let on = layer.enabledChannels.contains(ch)
        let b = layer.blend(for: ch)
        let shape = RoundedRectangle(cornerRadius: 8)
        return VStack(spacing: 2) {
            Text(ch.chipLabel)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(on ? Color.accentColor : Color.clear, in: shape)
                .overlay(shape.stroke(on ? Color.clear : Color.secondary.opacity(0.5), lineWidth: 1))
                .foregroundStyle(on ? Color.white : Color.secondary)
            Text(b.isDefault || !allowsBlend ? " " : "\(b.mode.shortLabel) \(Int((b.opacity * 100).rounded()))")
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { doc.setLayerChannel(ch, !on) }
        .onLongPressGesture(minimumDuration: 0.4) {
            if allowsBlend { editing = ch }
        }
        .accessibilityLabel("\(ch.label), \(on ? "on" : "off")")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Blend mode and opacity for one channel of the selected layer.
private struct ChannelBlendEditor: View {
    @ObservedObject var doc: PaintDocument
    let layer: LayerNode
    let channel: Channel

    private var current: ChannelBlend { doc.activeMaterialObject.activeLayer?.blend(for: channel) ?? .normal }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(channel.label).font(.headline)
            HStack {
                Text("Blend")
                Spacer()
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
                    Text(current.mode.label)
                }
            }
            HStack {
                Text("Opacity")
                Spacer()
                Text("\(Int((current.opacity * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(current.opacity) },
                                  set: { v in
                                      var b = current
                                      b.opacity = Float(v)
                                      doc.setChannelBlend(channel, b)
                                  }),
                   in: 0...1,
                   onEditingChanged: { editing in if editing { doc.beginLayerPropertyEdit() } })
            Button("Apply to all channels") {
                doc.beginLayerPropertyEdit()
                doc.setChannelBlend(nil, current)
            }
        }
    }
}
