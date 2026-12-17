import CoreGraphics
import Foundation
import os
import XdeskInput

/// Tiêm bằng `CGEvent` vào `.cghidEventTap` (cần quyền Trợ năng; thiếu quyền thì hệ thống lặng lẽ bỏ sự kiện).
/// Giữ chung một `CGEventSource`, `mouseEventNumber` và `lastPoint` để tính `mouseEventDeltaX/Y` cho chuỗi
/// `mouseDown → mouseDragged → mouseUp` — bắt buộc để kéo thanh chia khung (Electron/AppKit) và mép cửa sổ macOS ổn định.
final class CGEventInjector: EventInjecting, @unchecked Sendable {
    private static let log = Logger(subsystem: "vn.xox.xdesk", category: "event-injector")

    private let lock = NSLock()
    private let eventSource = CGEventSource(stateID: .hidSystemState)
    private var lastPoint: CGPoint?
    private var nextEventNumber: Int64 = 1
    private var activeEventNumber: Int64 = 0

    func mouseMove(to point: CGPoint, held: MouseButton?, flags: CGEventFlags) {
        let (dx, dy, eventNumber): (Int64, Int64, Int64?) = lock.withLock {
            let deltaX = lastPoint.map { Int64((point.x - $0.x).rounded()) } ?? 0
            let deltaY = lastPoint.map { Int64((point.y - $0.y).rounded()) } ?? 0
            lastPoint = point
            return (deltaX, deltaY, held != nil ? activeEventNumber : nil)
        }
        let type: CGEventType
        switch held {
        case .none: type = .mouseMoved
        case .left?: type = .leftMouseDragged
        case .right?: type = .rightMouseDragged
        case .other?: type = .otherMouseDragged
        }
        let event = CGEvent(
            mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point,
            mouseButton: held.map(Self.cgButton) ?? .left
        )
        event?.setIntegerValueField(.mouseEventDeltaX, value: dx)
        event?.setIntegerValueField(.mouseEventDeltaY, value: dy)
        if let eventNumber {
            event?.setIntegerValueField(.mouseEventNumber, value: eventNumber)
            event?.setDoubleValueField(.mouseEventPressure, value: 1.0)
        }
        post(event, flags: flags)
    }

    func mouseButton(_ button: MouseButton, down: Bool, at point: CGPoint, clickCount: Int, flags: CGEventFlags) {
        let eventNumber: Int64 = lock.withLock {
            lastPoint = point
            if down {
                nextEventNumber &+= 1
                activeEventNumber = nextEventNumber
            }
            return activeEventNumber
        }
        let type: CGEventType
        switch button {
        case .left: type = down ? .leftMouseDown : .leftMouseUp
        case .right: type = down ? .rightMouseDown : .rightMouseUp
        case .other: type = down ? .otherMouseDown : .otherMouseUp
        }
        let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: Self.cgButton(button))
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, clickCount)))
        event?.setIntegerValueField(.mouseEventNumber, value: eventNumber)
        event?.setDoubleValueField(.mouseEventPressure, value: down ? 1.0 : 0.0)
        post(event, flags: flags)
    }

    func scroll(dx: Int32, dy: Int32, flags: CGEventFlags) {
        post(CGEvent(scrollWheelEvent2Source: eventSource, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0), flags: flags)
    }

    func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
        post(CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down), flags: flags)
    }

    private func post(_ event: CGEvent?, flags: CGEventFlags) {
        guard let event else {
            Self.log.error("không tạo được CGEvent")
            return
        }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    private static func cgButton(_ button: MouseButton) -> CGMouseButton {
        switch button {
        case .left: .left
        case .right: .right
        case .other: .center
        }
    }
}

extension InputModifiers {
    var cgEventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.shift) { flags.insert(.maskShift) }
        if contains(.control) { flags.insert(.maskControl) }
        if contains(.option) { flags.insert(.maskAlternate) }
        if contains(.command) { flags.insert(.maskCommand) }
        if contains(.capsLock) { flags.insert(.maskAlphaShift) }
        if contains(.function) { flags.insert(.maskSecondaryFn) }
        return flags
    }
}
