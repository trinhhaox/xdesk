import Testing
import XdeskWire
@testable import Xdesk

@Suite struct XdeskIOSTests {
    @Test func workModesCoverAllFiveModesWithAccurateMetadata() {
        #expect(WorkMode.allCases.count == 5)
        #expect(WorkMode.mirror.isVideoMode && WorkMode.mirror.screenMode == .mirror)
        #expect(WorkMode.extend.isVideoMode && WorkMode.extend.screenMode == .extend)
        for control in [WorkMode.trackpad, .keyboard, .numpadMedia] {
            #expect(control.isControlMode)
            #expect(!control.isVideoMode)
            #expect(control.screenMode == nil)
        }
    }

    @Test func tailscaleHostDetectionMatchesCgnatUlaAndMagicDns() {
        #expect(TailscaleSupport.isTailscaleHost("100.64.0.1"))
        #expect(TailscaleSupport.isTailscaleHost("100.76.38.107:47800"))
        #expect(TailscaleSupport.isTailscaleHost("fd7a:115c:a1e0::1"))
        #expect(TailscaleSupport.isTailscaleHost("macbook.tail1234.ts.net"))
        #expect(!TailscaleSupport.isTailscaleHost("192.168.1.5"))
        #expect(!TailscaleSupport.isTailscaleHost("100.63.255.255"))
        #expect(!TailscaleSupport.isTailscaleHost("100.128.0.1"))
    }

    @Test func streamQualityPresetRespectsHardwareRefreshRateCap() {
        #expect(StreamQualityPreset.saver30.effectiveFps(maxDeviceFps: 120) == 30)
        #expect(StreamQualityPreset.standard60.effectiveFps(maxDeviceFps: 120) == 60)
        #expect(StreamQualityPreset.high120.effectiveFps(maxDeviceFps: 120) == 120)
        #expect(StreamQualityPreset.high120.effectiveFps(maxDeviceFps: 60) == 60)
        #expect(StreamQualityPreset.saver30.effectiveFps(maxDeviceFps: 24) == 30)
    }

    @Test func screenMetricsStoresExplicitMaxFps() {
        let metrics = ScreenMetrics(size: .init(width: 430, height: 932), scale: 3, maxFps: 120)
        #expect(metrics.maxFps == 120)
    }

    @Test @MainActor func backgroundOrCallFailureDefersReconnectInsteadOfEndingSession() {
        // App chạy nền (suspended == true): không đá về danh sách host
        #expect(StreamViewModel.failureAction(isPairing: false, suspended: true, isSceneActive: false, isTransient: true, hasTarget: true) == .deferUntilActive)
        // Cuộc gọi đến (.inactive, chưa vào background): giữ phiên chờ quay về .active
        #expect(StreamViewModel.failureAction(isPairing: false, suspended: false, isSceneActive: false, isTransient: true, hasTarget: true) == .deferUntilActive)
        // Đang active bình thường bị rớt mạng tạm thời → tự kết nối lại
        #expect(StreamViewModel.failureAction(isPairing: false, suspended: false, isSceneActive: true, isTransient: true, hasTarget: true) == .autoReconnect)
        // Đang active lỗi không thể phục hồi (vd. bị thu hồi) → kết thúc phiên
        #expect(StreamViewModel.failureAction(isPairing: false, suspended: false, isSceneActive: true, isTransient: false, hasTarget: true) == .finish)
        // Đang ghép đôi → luôn kết thúc khi lỗi
        #expect(StreamViewModel.failureAction(isPairing: true, suspended: true, isSceneActive: false, isTransient: true, hasTarget: true) == .finish)
    }
}
