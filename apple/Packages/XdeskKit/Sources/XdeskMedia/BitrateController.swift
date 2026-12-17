import Foundation
import XdeskWire

/// ABR kiểu AIMD, logic thuần (người gọi truyền `nowMs`, không đọc đồng hồ).
/// Giảm ×0.8 khi mất gói > 2% hoặc RTT vượt đường nền > 30%; tăng +12% sau 1.5 s ổn định.
/// Sàn 2 Mb/s, trần 50 Mb/s (LAN); trần 15 Mb/s khi RTT > 20 ms (Tailscale/4G), 6 Mb/s khi RTT > 80 ms (relay).
public struct BitrateController: Sendable {
    public struct Limits: Sendable, Equatable {
        public var minKbps = 2_000
        public var maxKbps = 50_000
        public var lossThresholdPermille = 20
        public var rttIncreaseRatio = 1.3
        /// Chênh RTT tuyệt đối tối thiểu để coi là tắc nghẽn (RTT LAN ~1 ms dao động nhiều theo tỉ lệ).
        public var rttMinDeltaMs = 5
        public var decreaseFactor = 0.8
        public var increaseFactor = 1.12
        public var stableMs = 1_500
        /// RTT vượt ngưỡng này (ms) thì áp trần `highRttMaxKbps` (đường dài như Tailscale qua 4G).
        public var highRttThresholdMs = 20
        public var highRttMaxKbps = 15_000
        /// RTT vượt ngưỡng này: gần như chắc đi qua relay (Tailscale DERP) với băng thông hạn chế; đẩy cao hơn chỉ gây nghẽn,
        /// mất gói, xin keyframe liên tục → hình nhoè và chớp.
        public var relayRttThresholdMs = 80
        public var relayMaxKbps = 6_000
        public init() {}
    }

    public var limits: Limits
    public private(set) var kbps: Int
    private var baselineRttMs: Double?
    /// Lần giảm/tăng gần nhất (hoặc báo cáo đầu tiên) — mốc cho cửa sổ ổn định.
    private var lastEventMs: Int?

    public init(initialKbps: Int, limits: Limits = Limits()) {
        self.limits = limits
        self.kbps = min(max(initialKbps, limits.minKbps), limits.maxKbps)
    }

    /// Ước lượng bitrate khởi đầu phù hợp theo độ phân giải, FPS và codec (HEVC tiết kiệm ~22–30% so với H.264 ở cùng độ nét chữ).
    public static func recommendedInitialKbps(width: Int, height: Int, fps: Int, codec: VideoCodec) -> Int {
        let pixelsPerSec = Double(max(1, width)) * Double(max(1, height)) * Double(max(1, fps))
        let refPixelsPerSec = 1920.0 * 1080.0 * 60.0
        let ratio = pixelsPerSec / refPixelsPerSec
        let baseH264 = 12_000.0 * pow(ratio, 0.78)
        let codecFactor = codec == .hevc ? 0.78 : 1.0
        let raw = Int((baseH264 * codecFactor).rounded())
        return min(max(raw, 4_000), 40_000)
    }

    /// Đặt lại bitrate mục tiêu (vd. khi bắt đầu stream hoặc đổi độ phân giải/FPS/codec) và mở cửa sổ ổn định mới.
    public mutating func reset(toKbps targetKbps: Int, maxKbps: Int? = nil) {
        if let maxKbps { limits.maxKbps = max(limits.minKbps, maxKbps) }
        kbps = min(max(targetKbps, limits.minKbps), limits.maxKbps)
        lastEventMs = nil
    }

    /// Nạp một báo cáo mạng (`net.report`); trả bitrate mới nếu đổi.
    public mutating func update(lossPermille: Int, rttMs: Int, nowMs: Int) -> Int? {
        let previous = kbps
        let ceiling = ceilingKbps(rttMs: rttMs)
        if kbps > ceiling {
            kbps = ceiling
            lastEventMs = nowMs
            return kbps
        }
        if isCongested(lossPermille: lossPermille, rttMs: rttMs) {
            lastEventMs = nowMs
            kbps = max(limits.minKbps, Int(Double(kbps) * limits.decreaseFactor))
        } else {
            trackBaseline(Double(rttMs))
            guard let last = lastEventMs else { lastEventMs = nowMs; return nil }
            guard nowMs - last >= limits.stableMs else { return nil }
            lastEventMs = nowMs
            kbps = min(ceiling, max(kbps + 1, Int(Double(kbps) * limits.increaseFactor)))
        }
        return kbps == previous ? nil : kbps
    }

    func ceilingKbps(rttMs: Int) -> Int {
        if rttMs > limits.relayRttThresholdMs { return min(limits.maxKbps, limits.relayMaxKbps) }
        if rttMs > limits.highRttThresholdMs { return min(limits.maxKbps, limits.highRttMaxKbps) }
        return limits.maxKbps
    }

    private func isCongested(lossPermille: Int, rttMs: Int) -> Bool {
        if lossPermille > limits.lossThresholdPermille { return true }
        guard let base = baselineRttMs else { return false }
        let rtt = Double(rttMs)
        return rtt > base * limits.rttIncreaseRatio && rtt - base >= Double(limits.rttMinDeltaMs)
    }

    /// Đường nền = trung bình trượt của RTT khi không tắc nghẽn (không bị kéo lên bởi lúc nghẽn).
    private mutating func trackBaseline(_ rtt: Double) {
        guard let base = baselineRttMs else { baselineRttMs = rtt; return }
        baselineRttMs = rtt < base ? rtt : base * 0.9 + rtt * 0.1
    }
}
