import XdeskWire

/// Access unit đã phân tích: NAL dữ liệu ở dạng AVCC 4 byte + tham số (nếu có mặt trong AU).
public struct ParsedAccessUnit: Sendable, Equatable {
    public let avcc: [UInt8]
    public let parameterSets: [[UInt8]]
    public let containsKeyframe: Bool
}

/// Phân tích access unit Annex B (từ bộ ghép UDP) thành AVCC + tham số. Logic thuần.
public struct FrameAssembler: Sendable {
    public let codec: VideoCodec

    public init(codec: VideoCodec) { self.codec = codec }

    public func parse(annexB: [UInt8]) throws -> ParsedAccessUnit {
        let ranges = AnnexB.nalUnitRanges(in: annexB)
        guard !ranges.isEmpty else { throw MediaError.malformedNAL("no start code") }
        var sets: [[UInt8]] = []
        var sliceRanges: [Range<Int>] = []
        sliceRanges.reserveCapacity(ranges.count)
        var avccBytes = 0
        var hasKeyframe = false
        for range in ranges {
            let first = annexB[range.lowerBound]
            if isParameterSetByte(first) {
                sets.append(Array(annexB[range]))
            } else {
                sliceRanges.append(range)
                avccBytes += 4 + range.count
                if !hasKeyframe, isKeyframeByte(first) { hasKeyframe = true }
            }
        }
        guard !sliceRanges.isEmpty else { throw MediaError.malformedNAL("no slice NAL") }
        var avcc: [UInt8] = []
        avcc.reserveCapacity(avccBytes)
        for range in sliceRanges {
            let n = UInt32(range.count)
            avcc.append(UInt8(n >> 24))
            avcc.append(UInt8((n >> 16) & 0xFF))
            avcc.append(UInt8((n >> 8) & 0xFF))
            avcc.append(UInt8(n & 0xFF))
            avcc.append(contentsOf: annexB[range])
        }
        return ParsedAccessUnit(avcc: avcc, parameterSets: sets, containsKeyframe: hasKeyframe)
    }

    private func isParameterSetByte(_ first: UInt8) -> Bool {
        switch codec {
        case .h264:
            let t = first & 0x1F
            return t == 7 || t == 8
        case .hevc:
            let t = (first >> 1) & 0x3F
            return t == 32 || t == 33 || t == 34
        }
    }

    private func isKeyframeByte(_ first: UInt8) -> Bool {
        switch codec {
        case .h264: return (first & 0x1F) == 5
        case .hevc: return (16...21).contains((first >> 1) & 0x3F)
        }
    }
}
