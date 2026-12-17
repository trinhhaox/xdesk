import XdeskWire

/// Chọn bộ diễn giải theo `PointerSettings.mode`: trực tiếp (`GestureInterpreter`) hay trackpad (`TrackpadInterpreter`).
/// Giữ nguyên vị trí con trỏ khi đổi cài đặt giữa chừng bằng cách dựng engine mới với `cursor` cũ.
public struct PointerEngine: Sendable {
    private enum Backend: Sendable {
        case direct(GestureInterpreter)
        case trackpad(TrackpadInterpreter)
    }

    private var backend: Backend

    public init(settings: PointerSettings, surfaceWidth: Float, surfaceHeight: Float, cursor: (x: Float, y: Float)? = nil) {
        switch settings.mode {
        case .direct:
            var config = GestureConfig(surfaceWidth: surfaceWidth, surfaceHeight: surfaceHeight)
            config.longPressRightClick = settings.longPressRightClick
            config.naturalScroll = settings.naturalScroll
            config.doubleTapOpensKeyboard = settings.doubleTapOpensKeyboard
            backend = .direct(GestureInterpreter(config: config))
        case .trackpad:
            var config = TrackpadConfig(surfaceWidth: surfaceWidth, surfaceHeight: surfaceHeight)
            config.speed = settings.speed
            config.longPressRightClick = settings.longPressRightClick
            config.naturalScroll = settings.naturalScroll
            backend = .trackpad(TrackpadInterpreter(config: config, cursor: cursor ?? (0.5, 0.5)))
        }
    }

    /// Vị trí con trỏ cục bộ; nil ở chế độ trực tiếp (không có con trỏ tương đối).
    public var cursor: (x: Float, y: Float)? {
        if case .trackpad(let trackpad) = backend { return trackpad.cursor }
        return nil
    }

    /// Chế độ trực tiếp đang giữ một ngón đủ lâu (UI rung nhẹ báo có thể kéo thả).
    public var isHolding: Bool {
        if case .direct(let gesture) = backend { return gesture.isHolding }
        return false
    }

    /// Vị trí đang giữ/kéo (0…1) ở chế độ trực tiếp để UI hiện vòng tròn chỉ báo bám kéo.
    public var directDragPoint: (x: Float, y: Float)? {
        if case .direct(let gesture) = backend { return gesture.dragPoint }
        return nil
    }

    /// Người dùng vừa chạm 2 lần để gõ: UI mở bàn phím. Đọc xong thì xoá.
    public mutating func takeKeyboardRequest() -> Bool {
        guard case .direct(var gesture) = backend else { return false }
        let requested = gesture.takeKeyboardRequest()
        backend = .direct(gesture)
        return requested
    }

    /// Còn cần gọi `tick` (cuộn quán tính vẫn chạy sau khi nhả ngón).
    public var needsTick: Bool {
        if case .direct(let gesture) = backend { return gesture.needsTick }
        return false
    }

    /// Điểm host ứng với một điểm màn hình (cỡ video đang hiện, kể cả zoom) để ngưỡng chạm tính theo ngón tay.
    public mutating func setHostPointsPerViewPoint(_ scale: Float) {
        guard case .direct(var gesture) = backend else { return }
        gesture.setHostPointsPerViewPoint(scale)
        backend = .direct(gesture)
    }

    public mutating func handle(_ sample: TouchSample) -> [InputEvent] {
        switch backend {
        case .direct(var gesture):
            let events = gesture.handle(sample)
            backend = .direct(gesture)
            return events
        case .trackpad(var trackpad):
            let events = trackpad.handle(sample)
            backend = .trackpad(trackpad)
            return events
        }
    }

    public mutating func tick(nowMs: Int64) -> [InputEvent] {
        switch backend {
        case .direct(var gesture):
            let events = gesture.tick(nowMs: nowMs)
            backend = .direct(gesture)
            return events
        case .trackpad(var trackpad):
            let events = trackpad.tick(nowMs: nowMs)
            backend = .trackpad(trackpad)
            return events
        }
    }
}
