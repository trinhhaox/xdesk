import XdeskWire

/// Chuyển đổi NAL giữa AVCC (độ dài 1–4 byte đứng trước) và Annex B (start code `00 00 00 01`). Hàm thuần.
public enum AnnexB {
    public static let startCode: [UInt8] = [0, 0, 0, 1]

    /// AVCC → Annex B. Độ dài NAL vượt dữ liệu hoặc bằng 0 → `malformedNAL`.
    public static func fromAVCC(_ avcc: [UInt8], lengthSize: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(avcc.count + 16)
        try appendAVCC(avcc, lengthSize: lengthSize, to: &out)
        return out
    }

    /// Nối trực tiếp AVCC → Annex B vào `out` (tránh cấp phát mảng trung gian trong hot path encode).
    public static func appendAVCC(_ avcc: [UInt8], lengthSize: Int, to out: inout [UInt8]) throws {
        guard (1...4).contains(lengthSize) else { throw MediaError.malformedNAL("length size \(lengthSize)") }
        var i = 0
        while i < avcc.count {
            guard i + lengthSize <= avcc.count else { throw MediaError.malformedNAL("truncated length") }
            var len = 0
            for k in 0..<lengthSize { len = (len << 8) | Int(avcc[i + k]) }
            i += lengthSize
            guard len > 0, i + len <= avcc.count else { throw MediaError.malformedNAL("nal length \(len)") }
            out.append(contentsOf: startCode)
            out.append(contentsOf: avcc[i..<i + len])
            i += len
        }
    }

    /// Tách các NAL (không kèm start code) từ dòng Annex B; chấp nhận start code 3 hoặc 4 byte.
    public static func splitNALUnits(_ data: [UInt8]) -> [[UInt8]] {
        let ranges = nalUnitRanges(in: data)
        var result: [[UInt8]] = []
        result.reserveCapacity(ranges.count)
        for range in ranges {
            result.append(Array(data[range]))
        }
        return result
    }

    /// Trả các khoảng chỉ số payload của từng NAL trong dữ liệu Annex B (không copy dữ liệu).
    static func nalUnitRanges(in data: [UInt8]) -> [Range<Int>] {
        let count = data.count
        guard count >= 3 else { return [] }
        var starts: [(code: Int, payload: Int)] = []
        starts.reserveCapacity(8)
        data.withUnsafeBufferPointer { buf in
            var i = 0
            while i + 3 <= count {
                if buf[i] == 0, buf[i + 1] == 0, buf[i + 2] == 1 {
                    let codeStart = (i > 0 && buf[i - 1] == 0) ? i - 1 : i
                    starts.append((codeStart, i + 3))
                    i += 3
                } else {
                    i += 1
                }
            }
        }
        var ranges: [Range<Int>] = []
        ranges.reserveCapacity(starts.count)
        for idx in 0..<starts.count {
            let payloadStart = starts[idx].payload
            let end = idx + 1 < starts.count ? starts[idx + 1].code : count
            if end > payloadStart { ranges.append(payloadStart..<end) }
        }
        return ranges
    }

    /// NAL → AVCC với độ dài 4 byte.
    public static func toAVCC(_ nals: [[UInt8]]) -> [UInt8] {
        let totalBytes = nals.reduce(0) { $0 + 4 + $1.count }
        var out: [UInt8] = []
        out.reserveCapacity(totalBytes)
        for nal in nals {
            let n = UInt32(nal.count)
            out.append(UInt8(n >> 24))
            out.append(UInt8((n >> 16) & 0xFF))
            out.append(UInt8((n >> 8) & 0xFF))
            out.append(UInt8(n & 0xFF))
            out.append(contentsOf: nal)
        }
        return out
    }

    public static func fromParameterSets(_ sets: [[UInt8]]) -> [UInt8] {
        let total = sets.reduce(0) { $0 + startCode.count + $1.count }
        var out: [UInt8] = []
        out.reserveCapacity(total)
        for set in sets {
            out.append(contentsOf: startCode)
            out.append(contentsOf: set)
        }
        return out
    }

    public static func isParameterSet(_ nal: [UInt8], codec: VideoCodec) -> Bool {
        guard let first = nal.first else { return false }
        switch codec {
        case .h264: return [7, 8].contains(first & 0x1F)
        case .hevc: return [32, 33, 34].contains((first >> 1) & 0x3F)
        }
    }
}
