import Testing
import XdeskWire
@testable import XdeskMedia

@Suite struct BitrateControllerTests {
    @Test func firstCalmReportOnlyStartsStableWindow() {
        var c = BitrateController(initialKbps: 10_000)
        #expect(c.update(lossPermille: 0, rttMs: 2, nowMs: 0) == nil)
        #expect(c.kbps == 10_000)
    }

    @Test func increasesTwelvePercentAfterStableWindow() {
        var c = BitrateController(initialKbps: 10_000)
        _ = c.update(lossPermille: 0, rttMs: 2, nowMs: 0)
        #expect(c.update(lossPermille: 0, rttMs: 2, nowMs: 1_000) == nil)
        #expect(c.update(lossPermille: 0, rttMs: 2, nowMs: 1_500) == 11_200)
        #expect(c.update(lossPermille: 0, rttMs: 2, nowMs: 2_500) == nil)   // cửa sổ mới 1.5 s
        #expect(c.update(lossPermille: 0, rttMs: 2, nowMs: 3_000) == 12_544)
    }

    @Test func lossAboveTwoPercentCutsByTwentyPercent() {
        var c = BitrateController(initialKbps: 10_000)
        #expect(c.update(lossPermille: 20, rttMs: 2, nowMs: 0) == nil)       // đúng 2% chưa vượt ngưỡng
        #expect(c.update(lossPermille: 21, rttMs: 2, nowMs: 500) == 8_000)
        #expect(c.update(lossPermille: 40, rttMs: 2, nowMs: 1_000) == 6_400)
    }

    @Test func rttGrowthOverThirtyPercentCuts() {
        var c = BitrateController(initialKbps: 20_000)
        _ = c.update(lossPermille: 0, rttMs: 10, nowMs: 0)
        #expect(c.update(lossPermille: 0, rttMs: 12, nowMs: 500) == nil)     // +20%: bình thường
        #expect(c.update(lossPermille: 0, rttMs: 16, nowMs: 1_000) == 16_000) // +60% và ≥ 5 ms
    }

    @Test func tinyLanRttJitterIsIgnored() {
        var c = BitrateController(initialKbps: 20_000)
        _ = c.update(lossPermille: 0, rttMs: 1, nowMs: 0)
        #expect(c.update(lossPermille: 0, rttMs: 3, nowMs: 500) == nil)       // +200% nhưng chỉ 2 ms
    }

    @Test func clampsToFloorAndCeiling() {
        var low = BitrateController(initialKbps: 2_100)
        #expect(low.update(lossPermille: 500, rttMs: 2, nowMs: 0) == 2_000)
        #expect(low.update(lossPermille: 500, rttMs: 2, nowMs: 500) == nil)
        #expect(low.kbps == 2_000)

        var high = BitrateController(initialKbps: 49_900)
        _ = high.update(lossPermille: 0, rttMs: 2, nowMs: 0)
        #expect(high.update(lossPermille: 0, rttMs: 2, nowMs: 1_500) == 50_000)
        #expect(high.update(lossPermille: 0, rttMs: 2, nowMs: 3_000) == nil)
        #expect(BitrateController(initialKbps: 1).kbps == 2_000)
        #expect(BitrateController(initialKbps: 999_999).kbps == 50_000)
    }

    @Test func congestionResetsStableWindow() {
        var c = BitrateController(initialKbps: 10_000)
        _ = c.update(lossPermille: 0, rttMs: 2, nowMs: 0)
        _ = c.update(lossPermille: 100, rttMs: 2, nowMs: 1_400)               // giảm → 8000
        #expect(c.update(lossPermille: 0, rttMs: 2, nowMs: 2_000) == nil)     // mới 600 ms từ lần giảm
        #expect(c.update(lossPermille: 0, rttMs: 2, nowMs: 2_900) == 8_960)
    }

    @Test func recommendedInitialBitrateScalesWithResolutionFpsAndCodec() {
        let fhdHevc = BitrateController.recommendedInitialKbps(width: 1920, height: 1080, fps: 60, codec: .hevc)
        let fhdH264 = BitrateController.recommendedInitialKbps(width: 1920, height: 1080, fps: 60, codec: .h264)
        let qhd60Hevc = BitrateController.recommendedInitialKbps(width: 2560, height: 1600, fps: 60, codec: .hevc)
        let qhd120Hevc = BitrateController.recommendedInitialKbps(width: 2560, height: 1600, fps: 120, codec: .hevc)
        #expect(fhdHevc < fhdH264)
        #expect(qhd60Hevc > fhdHevc)
        #expect(qhd120Hevc > qhd60Hevc)
        #expect(qhd120Hevc <= 40_000)
    }
}

@Suite struct BitrateHighRttCeilingTests {
    @Test func highRttClampsDownToFifteenMbps() {
        var c = BitrateController(initialKbps: 30_000)
        #expect(c.update(lossPermille: 0, rttMs: 21, nowMs: 0) == 15_000)
        #expect(c.kbps == 15_000)
    }

    @Test func highRttNeverClimbsAboveCeiling() {
        var c = BitrateController(initialKbps: 14_900)
        _ = c.update(lossPermille: 0, rttMs: 25, nowMs: 0)
        #expect(c.update(lossPermille: 0, rttMs: 25, nowMs: 1_500) == 15_000)
        #expect(c.update(lossPermille: 0, rttMs: 25, nowMs: 3_000) == nil)
        #expect(c.kbps == 15_000)
    }

    @Test func lowRttKeepsLanCeiling() {
        var c = BitrateController(initialKbps: 30_000)
        #expect(c.update(lossPermille: 0, rttMs: 20, nowMs: 0) == nil)       // đúng 20 ms chưa vượt ngưỡng
        #expect(c.update(lossPermille: 0, rttMs: 2, nowMs: 1_500) == 33_600)
    }
}

@Suite struct BitrateRelayCeilingTests {
    @Test func relayRttClampsToRelayCeiling() {
        var c = BitrateController(initialKbps: 10_000)
        #expect(c.update(lossPermille: 0, rttMs: 150, nowMs: 0) == 6_000)
        #expect(c.update(lossPermille: 0, rttMs: 150, nowMs: 1_500) == nil)
        #expect(c.kbps == 6_000)
    }

    @Test func tailscaleDirectKeepsHighRttCeiling() {
        let c = BitrateController(initialKbps: 10_000)
        #expect(c.ceilingKbps(rttMs: 50) == 15_000)
        #expect(c.ceilingKbps(rttMs: 81) == 6_000)
        #expect(c.ceilingKbps(rttMs: 3) == 50_000)
    }
}
