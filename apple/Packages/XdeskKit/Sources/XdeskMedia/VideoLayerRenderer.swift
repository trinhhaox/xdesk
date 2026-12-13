import AVFoundation
import CoreMedia

/// Vẽ `CMSampleBuffer` lên `AVSampleBufferDisplayLayer` (giải mã phần cứng, hiển thị ngay không chờ PTS).
/// Gắn `layer` vào view; lỗi renderer (vd. sau khi app nền) được flush tự động ở lần enqueue kế tiếp.
@MainActor
public final class VideoLayerRenderer {
    public let layer = AVSampleBufferDisplayLayer()
    /// `AVSampleBufferVideoRenderer` an toàn khi gọi `enqueue`/`flush` từ background queue theo chuẩn AVFoundation.
    nonisolated(unsafe) private let sampleRenderer: AVSampleBufferVideoRenderer
    /// Kích thước điểm ảnh của khung video gần nhất; dùng để biết vùng letterbox. `nil` khi chưa có khung.
    public private(set) var videoSize: CGSize?

    public init() {
        layer.videoGravity = .resizeAspect
        sampleRenderer = layer.sampleBufferRenderer
    }

    /// `true` nếu đã đưa vào hàng đợi; `false` nếu renderer đang lỗi và vừa được flush (khung này bị bỏ,
    /// người gọi nên xin keyframe).
    @discardableResult
    public func enqueue(_ sample: CMSampleBuffer) -> Bool {
        let result = enqueueOffMain(sample)
        if let size = result.size, size != videoSize { videoSize = size }
        return result.enqueued
    }

    /// Enqueue trực tiếp từ background thread (không hop `@MainActor` 60–120 lần/giây).
    public nonisolated func enqueueOffMain(_ sample: CMSampleBuffer) -> (enqueued: Bool, size: CGSize?) {
        if sampleRenderer.status == .failed {
            sampleRenderer.flush()
            return (false, nil)
        }
        let size: CGSize? = CMSampleBufferGetFormatDescription(sample).map { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format)
            return CGSize(width: Int(dims.width), height: Int(dims.height))
        }
        sampleRenderer.enqueue(sample)
        return (true, size)
    }

    public func updateVideoSize(_ size: CGSize) {
        if videoSize != size { videoSize = size }
    }

    public func flush() {
        sampleRenderer.flush()
        videoSize = nil
    }
}
