import Metal
import QuartzCore
import SwiftUI

/// How long drawing takes, for the readout in the View menu. Costs nothing while it's off.
enum Timing {
    static let key = "view.timing"
    static var on = UserDefaults.standard.bool(forKey: key)

    struct Row: Identifiable, Equatable {
        let name: String
        let count: Int
        let average: Double
        let worst: Double
        var id: String { name }
    }

    private static let lock = NSLock()
    private static var samples: [String: [Double]] = [:]

    static func add(_ name: String, _ seconds: Double) {
        guard on else { return }
        lock.lock()
        samples[name, default: []].append(seconds)
        lock.unlock()
    }

    /// Adds the time the graphics chip spends on these commands. Call before `commit`.
    static func watch(_ name: String, _ commands: MTLCommandBuffer) {
        guard on else { return }
        commands.addCompletedHandler { add(name, max(0, $0.gpuEndTime - $0.gpuStartTime)) }
    }

    /// What was measured since the last call.
    static func take() -> [Row] {
        lock.lock()
        let taken = samples
        samples = [:]
        lock.unlock()
        return taken.compactMap { name, all in
            guard let worst = all.max() else { return nil }
            return Row(name: name, count: all.count, average: all.reduce(0, +) / Double(all.count), worst: worst)
        }.sorted { $0.name < $1.name }
    }
}

/// The last second, in milliseconds.
struct TimingReadout: View {
    let doc: PaintDocument
    @AppStorage(Timing.key) private var shown = false
    @State private var rows: [Timing.Row] = []
    @State private var changes = 0
    @State private var lastChanges = 0
    @State private var clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        if shown {
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 2) {
                GridRow {
                    Text("Last second").gridColumnAlignment(.leading)
                    Text("Times")
                    Text("Average")
                    Text("Slowest")
                }.foregroundStyle(Theme.dim)
                ForEach(rows) { row in
                    GridRow {
                        Text(row.name)
                        Text("\(row.count)")
                        Text(String(format: "%.1f ms", row.average * 1000))
                        Text(String(format: "%.1f ms", row.worst * 1000))
                    }
                }
                GridRow {
                    Text("Panel updates")
                    Text("\(lastChanges)")
                }
            }
            .font(.note.monospacedDigit()).foregroundStyle(Theme.ink)
            .padding(10).panelStyle()
            .padding(.bottom, 72)
            .allowsHitTesting(false)
            .onReceive(doc.objectWillChange) { _ in changes += 1 }
            .onReceive(clock) { _ in
                rows = Timing.take()
                lastChanges = changes
                changes = 0
            }
        }
    }
}
