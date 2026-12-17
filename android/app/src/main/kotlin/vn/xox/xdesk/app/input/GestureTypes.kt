package vn.xox.xdesk.app.input

enum class TouchPhase { BEGAN, MOVED, ENDED, CANCELLED }

/** Một mẫu chạm: toạ độ chuẩn hoá 0…1 trên khung video, thời gian đơn điệu (ms). */
data class TouchSample(val id: Int, val x: Float, val y: Float, val phase: TouchPhase, val timeMs: Long)

/** `surfaceWidth/Height`: kích thước màn hình host theo điểm; đổi delta chuẩn hoá → pixel và đo ngưỡng di chuyển. */
data class GestureConfig(
    val surfaceWidth: Float,
    val surfaceHeight: Float,
    val longPressMs: Long = 350,
    val doubleTapMs: Long = 300,
    val twoFingerTapMs: Long = 300,
    /** Di chuyển dưới ngưỡng này (điểm host) vẫn tính là chạm. */
    val slop: Float = 8f,
    /** Ngưỡng chạm theo dp trên màn hình điện thoại: ngón tay rung ~10 dp là bình thường. */
    val viewSlop: Float = 10f,
    /**
     * Số điểm host ứng với một dp màn hình (theo cỡ video đang hiện, kể cả zoom); 0 = chưa biết. Màn Mac lớn hiện trên
     * điện thoại nhỏ thì 8 điểm host chỉ còn ~3 dp dưới ngón: chạm dễ bị hiểu thành vuốt.
     */
    val hostPointsPerViewPoint: Float = 0f,
    /** Chạm 2 lần = mở bàn phím: cú chạm đầu đã click đặt con trỏ gõ, cú thứ hai không gửi gì mà báo UI mở bàn phím. */
    val doubleTapOpensKeyboard: Boolean = false,
    /** Giữ một ngón đủ [longPressMs] rồi nhả (không kéo) = click phải; tắt thì nhả ra là click trái. */
    val longPressRightClick: Boolean = true,
    /** Cuộn tự nhiên: nội dung đi theo ngón tay; tắt thì đảo chiều. */
    val naturalScroll: Boolean = true,
)

/** Ngưỡng thực dùng (điểm host): lớn hơn trong hai ngưỡng. */
internal val GestureConfig.effectiveSlop: Float get() = maxOf(slop, viewSlop * hostPointsPerViewPoint)

/** Ngưỡng bắt đầu kéo sau khi đã nhấn giữ (Held): nhỏ hơn [effectiveSlop] để bám kéo thanh chia khung / mép cửa sổ mượt mà. */
internal val GestureConfig.dragSlop: Float get() = maxOf(2f, effectiveSlop * 0.25f)
