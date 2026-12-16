import XCTest
@testable import PixelPaint

final class ProjectMigrationTests: XCTestCase {
    private func rec(blend: Int?, channelBlend: [String: ChannelBlend]?) -> ProjectFile.LayerRec {
        ProjectFile.LayerRec(id: UUID(), name: "L", isGroup: false, children: [], images: [:], mask: nil,
                             visible: true, opacity: 1, blend: blend, channelBlend: channelBlend, lockAlpha: false,
                             enabledChannels: Channel.allCases.map(\.rawValue), isExpanded: true,
                             fill: nil, adjustment: nil)
    }

    func testLegacyReplaceAppliesToAllChannels() {
        let r = ProjectFile.resolveBlend(rec(blend: 4, channelBlend: nil), fileVersion: 1)
        XCTAssertEqual(Set(r.keys), Set(Channel.allCases))
        XCTAssertTrue(r.values.allSatisfy { $0.mode == .replace && $0.opacity == 1 })
    }

    func testLegacyNormalProducesNoEntries() {
        XCTAssertTrue(ProjectFile.resolveBlend(rec(blend: 0, channelBlend: nil), fileVersion: 1).isEmpty)
    }

    func testLegacyBlendUnknownBecomesNormal() {
        XCTAssertTrue(ProjectFile.resolveBlend(rec(blend: 99, channelBlend: nil), fileVersion: 1).isEmpty)
    }

    func testV2RoundTrip() throws {
        let original = rec(blend: nil, channelBlend: ["roughness": ChannelBlend(mode: .multiply, opacity: 0.6)])
        let data = try JSONEncoder().encode(original)
        let back = try JSONDecoder().decode(ProjectFile.LayerRec.self, from: data)
        let r = ProjectFile.resolveBlend(back, fileVersion: 2)
        XCTAssertEqual(r, [.roughness: ChannelBlend(mode: .multiply, opacity: 0.6)])
    }

    func testV2IgnoresUnknownChannelNames() {
        let r = ProjectFile.resolveBlend(rec(blend: nil, channelBlend: ["glow": ChannelBlend(mode: .add)]), fileVersion: 2)
        XCTAssertTrue(r.isEmpty)
    }

    func testV1RecordDecodesWithoutChannelBlendKey() throws {
        let json = #"{"id":"\#(UUID().uuidString)","name":"L","isGroup":false,"children":[],"images":{},"visible":true,"opacity":1,"blend":1,"lockAlpha":false,"enabledChannels":["baseColor"],"isExpanded":true}"#
        let r = try JSONDecoder().decode(ProjectFile.LayerRec.self, from: Data(json.utf8))
        XCTAssertEqual(ProjectFile.resolveBlend(r, fileVersion: 1)[.baseColor]?.mode, .multiply)
    }
}
