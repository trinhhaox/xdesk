import XdeskWire

/// Bộ đệm chống rung cho audio phía viewer (thuần logic, không phụ thuộc AVFoundation nên test được).
/// Mẫu s16 xen kẽ L,R. Bắt đầu phát khi đủ `targetMs`; thiếu → phát im lặng và đệm lại; dư quá `overflowMs` → bỏ phần cũ
/// về `targetMs` (ưu tiên trễ thấp hơn lip-sync tuyệt đối). Khoảng trống số thứ tự được lấp bằng im lặng.
public struct AudioJitterBuffer: Sendable {
    public static let targetMs = 40
    public static let overflowMs = 100
    /// Khoảng trống lớn hơn ngần này gói coi như dòng bị ngắt: bỏ đệm và bắt đầu lại.
    static let maxConcealedPackets = 50
    private static let channels = AudioPayload.channels
    private static let framesPerMs = AudioPayload.sampleRate / 1000

    public struct Counters: Sendable, Equatable {
        public var packetsAccepted = 0
        public var lateOrDuplicate = 0
        public var concealedFrames = 0
        public var underruns = 0
        public var overflowTrims = 0
        public var resets = 0
    }

    private static let initialCapacity = AudioPayload.sampleRate * AudioPayload.channels / 4 // 250 ms

    public private(set) var counters = Counters()
    private var samples: [Int16] = [Int16](repeating: 0, count: initialCapacity)
    private var head = 0
    private var count = 0
    private var started = false
    private var lastSequence: UInt32?
    private var lastPacketFrames = AudioPayload.pcmFramesPerPacket

    public init() {}

    /// Số mẫu/kênh đang chờ phát.
    public var bufferedFrames: Int { count / Self.channels }
    public var depthMs: Int { bufferedFrames / Self.framesPerMs }

    /// Nhận một gói đã giải mã. Gói cũ/trùng bị bỏ.
    public mutating func push(sequence: UInt32, pcm: [Int16]) {
        guard !pcm.isEmpty, pcm.count % Self.channels == 0 else { return }
        if let last = lastSequence {
            let gap = Int(Int32(bitPattern: sequence &- last)) - 1
            if gap < 0 { counters.lateOrDuplicate += 1; return }
            if gap > Self.maxConcealedPackets { reset() } else if gap > 0 { conceal(packets: gap) }
        }
        lastSequence = sequence
        lastPacketFrames = pcm.count / Self.channels
        append(pcm)
        counters.packetsAccepted += 1
        trimIfOverflowing()
    }

    /// Lấy đúng `frames` mẫu/kênh cho thiết bị phát; thiếu thì bù im lặng.
    public mutating func pull(frames: Int) -> [Int16] {
        let want = frames * Self.channels
        var out = [Int16](repeating: 0, count: want)
        if !started {
            guard bufferedFrames >= Self.targetMs * Self.framesPerMs else { return out }
            started = true
        }
        let available = min(want, count)
        let cap = samples.count
        for i in 0..<available {
            out[i] = samples[(head + i) % cap]
        }
        head = (head + available) % cap
        count -= available
        if available < want {
            started = false
            counters.underruns += 1
        }
        return out
    }

    /// Ghi thẳng `frames` mẫu/kênh sang 2 buffer Float (L/R) của CoreAudio — hoàn toàn không cấp phát bộ nhớ (zero-allocation).
    public mutating func pullDeinterleaved(
        frames: Int,
        intoLeft left: UnsafeMutablePointer<Float>,
        intoRight right: UnsafeMutablePointer<Float>,
        muted: Bool
    ) {
        let want = frames * Self.channels
        if !started {
            guard bufferedFrames >= Self.targetMs * Self.framesPerMs else {
                for i in 0..<frames { left[i] = 0; right[i] = 0 }
                return
            }
            started = true
        }
        let available = min(want, count)
        let availableFrames = available / Self.channels
        let cap = samples.count
        if muted {
            for i in 0..<frames { left[i] = 0; right[i] = 0 }
        } else {
            let scale: Float = 1 / Float(Int16.max)
            for i in 0..<availableFrames {
                let idx = (head + 2 * i) % cap
                let nextIdx = (idx + 1) % cap
                left[i] = Float(samples[idx]) * scale
                right[i] = Float(samples[nextIdx]) * scale
            }
            if availableFrames < frames {
                for i in availableFrames..<frames { left[i] = 0; right[i] = 0 }
            }
        }
        head = (head + available) % cap
        count -= available
        if available < want {
            started = false
            counters.underruns += 1
        }
    }

    public mutating func reset() {
        head = 0
        count = 0
        started = false
        lastSequence = nil
        counters.resets += 1
    }

    private mutating func conceal(packets: Int) {
        let frames = packets * lastPacketFrames
        appendZeros(frames * Self.channels)
        counters.concealedFrames += frames
    }

    private mutating func append(_ pcm: [Int16]) {
        let n = pcm.count
        if count + n > samples.count { grow(needed: count + n) }
        let cap = samples.count
        let tail = (head + count) % cap
        let firstPart = min(n, cap - tail)
        for i in 0..<firstPart { samples[tail + i] = pcm[i] }
        let rest = n - firstPart
        if rest > 0 {
            for i in 0..<rest { samples[i] = pcm[firstPart + i] }
        }
        count += n
    }

    private mutating func appendZeros(_ n: Int) {
        if count + n > samples.count { grow(needed: count + n) }
        let cap = samples.count
        let tail = (head + count) % cap
        let firstPart = min(n, cap - tail)
        for i in 0..<firstPart { samples[tail + i] = 0 }
        let rest = n - firstPart
        if rest > 0 {
            for i in 0..<rest { samples[i] = 0 }
        }
        count += n
    }

    private mutating func grow(needed: Int) {
        let newCap = max(needed, samples.count * 2)
        var bigger = [Int16](repeating: 0, count: newCap)
        let cap = samples.count
        for i in 0..<count { bigger[i] = samples[(head + i) % cap] }
        samples = bigger
        head = 0
    }

    private mutating func trimIfOverflowing() {
        guard depthMs > Self.overflowMs else { return }
        let keep = Self.targetMs * Self.framesPerMs * Self.channels
        let drop = count - keep
        head = (head + drop) % samples.count
        count = keep
        counters.overflowTrims += 1
    }
}
