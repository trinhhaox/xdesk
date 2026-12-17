import Observation
import UIKit
import XdeskClipboard
import XdeskCrypto
import XdeskTransport
import XdeskViewer
import XdeskWire

/// Trạng thái cả app: danh sách host (Bonjour), phiên xem, vòng đời nền/foreground và đổi cấu hình khi xoay máy.
@MainActor
@Observable
final class StreamViewModel {
    private(set) var hosts: [DiscoveredHost] = []
    private(set) var localNetworkDenied = false
    var errorMessage: String?
    /// `true` từ lúc bấm kết nối tới khi người dùng thoát hoặc kết nối hỏng → màn hình stream thay danh sách host.
    var inStream = false
    /// Chế độ làm việc mặc định khi kết nối (lưu trong UserDefaults).
    var defaultWorkMode: WorkMode = WorkMode.fromStorage(
        UserDefaults.standard.string(forKey: "xdesk.workMode"),
        fallback: ScreenMode(rawValue: UserDefaults.standard.string(forKey: "xdesk.screenMode") ?? "") ?? .mirror
    ) {
        didSet {
            UserDefaults.standard.set(defaultWorkMode.rawValue, forKey: "xdesk.workMode")
            if let sm = defaultWorkMode.screenMode, screenMode != sm {
                screenMode = sm
            }
        }
    }
    /// Chế độ làm việc hiện tại của phiên (đổi ngay trong lúc kết nối).
    var activeWorkMode: WorkMode = WorkMode.fromStorage(
        UserDefaults.standard.string(forKey: "xdesk.workMode"),
        fallback: ScreenMode(rawValue: UserDefaults.standard.string(forKey: "xdesk.screenMode") ?? "") ?? .mirror
    )
    /// Chiếu màn hình Mac (mặc định) hay Màn hình phụ; nhớ giữa các lần mở app.
    var screenMode: ScreenMode = ScreenMode(rawValue: UserDefaults.standard.string(forKey: "xdesk.screenMode") ?? "") ?? .mirror {
        didSet {
            UserDefaults.standard.set(screenMode.rawValue, forKey: "xdesk.screenMode")
            displayOptionsChanged()
        }
    }
    /// Kiểu vừa khung của Bản sao (Giống màn hình Mac / Vừa với điện thoại / Tối ưu thao tác); nhớ giữa các lần mở app.
    var mirrorFit: MirrorFit = MirrorFit(rawValue: UserDefaults.standard.string(forKey: "xdesk.mirrorFit") ?? "") ?? .fitDevice {
        didSet {
            UserDefaults.standard.set(mirrorFit.rawValue, forKey: "xdesk.mirrorFit")
            displayOptionsChanged()
        }
    }
    /// Bộ mã hoá video (.hevc mặc định tiết kiệm 40% băng thông, .h264 tương thích rộng).
    var videoCodec: VideoCodec = VideoCodec(rawValue: UserDefaults.standard.string(forKey: "xdesk.videoCodec") ?? "") ?? .hevc {
        didSet {
            UserDefaults.standard.set(videoCodec.rawValue, forKey: "xdesk.videoCodec")
            displayOptionsChanged()
        }
    }
    /// Tốc độ khung hình mục tiêu (mặc định 60 fps).
    var qualityPreset: StreamQualityPreset = StreamQualityPreset(rawValue: UserDefaults.standard.string(forKey: "xdesk.qualityPreset") ?? "") ?? .standard60 {
        didSet {
            UserDefaults.standard.set(qualityPreset.rawValue, forKey: "xdesk.qualityPreset")
            displayOptionsChanged()
        }
    }
    /// ID màn hình Mac đang chọn khi Mac có ≥ 2 màn hình vật lý (nil = màn hình mặc định).
    var selectedDisplayId: UInt32? = nil {
        didSet {
            if oldValue != selectedDisplayId { displayOptionsChanged() }
        }
    }
    /// Hiện con trỏ chuột Mac trong luồng video (ẩn khi ở chế độ Chạm trực tiếp).
    var showCursor: Bool = PointerSettingsStore().settings.mode != .direct {
        didSet {
            if oldValue != showCursor { displayOptionsChanged() }
        }
    }
    let session: ViewerSession
    /// Bàn phím Mac ảo sống theo phiên (Caps Lock không mất khi đổi tab/chế độ).
    let macKeyboard = MacKeyboardModel()
    /// Danh tính + host đã ghép của iPhone/iPad; nil khi không mở được Keychain/file (xem `securityError`).
    let security: DeviceSecurityStores?
    let securityError: String?
    let trust: ViewerTrust?
    /// Trạng thái ghép đôi của từng host Bonjour (theo `DiscoveredHost.id`); rỗng khi chạy không mã hoá.
    var hostStates: [String: ViewerTrust.HostState] = [:]
    /// Các host đã ghép (cho màn Cài đặt bảo mật).
    var knownHosts: [PairedDevice] = []
    /// Mã 6 số đang hiển thị để so với màn hình Mac, kèm nút "Khớp"/"Không khớp" (nil = không đang so mã).
    var sasPrompt: SasPrompt?
    /// Đang ghép đôi (QR hoặc mã 6 số): màn hình stream hiện "Đang chờ Mac xác nhận…".
    var isPairing = false
    /// Mac đã ghép vừa từ chối kết nối (thường do đã thu hồi): danh sách hỏi có ghép đôi lại không.
    var refusedHost: RefusedHost?
    var manualHosts: [ManualHost] = []
    var manualHostError: String?
    /// Kết quả lần bấm "Gửi clipboard sang Mac" gần nhất (toast).
    var clipboardNotice: String?
    @ObservationIgnored let manualStore: Result<ManualHostStore, any Error>

    struct RefusedHost: Identifiable {
        let target: ViewerTarget
        let hostId: String
        var id: String { hostId }
    }

    @ObservationIgnored private var browseTask: Task<Void, Never>?
    @ObservationIgnored var usbListener: UsbListener?
    /// Đích của lần kết nối gần nhất; giữ sau khi lỗi để "Thử lại" / "Ghép đôi" trên thẻ lỗi.
    @ObservationIgnored private(set) var target: ViewerTarget?
    /// Tên hiển thị của đích gần nhất ("Đang kết nối tới …", thẻ lỗi).
    private(set) var connectingName: String?
    /// Lần thử tự động kết nối lại (0 = bình thường, 1...3 = đang tự kết nối lại).
    var reconnectAttempt = 0
    /// Cấu hình màn hình đang dùng; cho lớp nhập liệu biết kích thước màn hình host theo điểm.
    var currentConfig: DisplayConfig?
    @ObservationIgnored private var isRestarting = false
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var isSceneActive = true
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private lazy var orientation = OrientationObserver { [weak self] _ in self?.screenSettled() }

    init() {
        manualStore = Result { try ManualHostStore.openDefault() }
        // iOS chỉ đọc UIPasteboard khi người dùng bấm nút (tránh banner "đã dán từ"), không tự theo dõi.
        let clipboard = ClipboardConfig(pasteboard: SystemPasteboard(), autoWatch: false)
        let audio = AudioConfig()
        do {
            let stores = try DeviceSecurityStores.openDefault()
            let trust = ViewerTrust(identity: stores.identity, knownHosts: stores.knownHosts)
            security = stores
            securityError = nil
            self.trust = trust
            session = ViewerSession(security: AppSecurity.current, deviceName: UIDevice.current.name, trust: trust, clipboard: clipboard, audio: audio, unlockSigner: SecureEnclaveUnlockSigner())
        } catch {
            security = nil
            trust = nil
            securityError = error.localizedDescription
            // Không có kho danh tính (lỗi Keychain) thì không có khoá tĩnh để gắn vào chữ ký và cũng không ghép đôi/kết nối mã hoá được,
            // nên cố ý không đưa signer vào: phiên này không đưa `unlockAttestation` và host không bao giờ gõ mật khẩu cho nó.
            session = ViewerSession(security: AppSecurity.current, deviceName: UIDevice.current.name, clipboard: clipboard, audio: audio)
        }
    }

    // MARK: Bonjour

    func startBrowsing() {
        guard browseTask == nil else { return }
        browseTask = Task { [weak self] in
            for await update in BonjourBrowser().updates() {
                switch update {
                case .hosts(let list):
                    self?.hosts = list
                    self?.localNetworkDenied = false
                    await self?.refreshTrust()
                case .localNetworkDenied: self?.localNetworkDenied = true
                }
            }
        }
    }

    func stopBrowsing() {
        browseTask?.cancel()
        browseTask = nil
    }

    // MARK: Kết nối

    /// Kết nối tới host đã ghép (IK). Host chưa ghép → `pairingRequired`.
    func connect(to target: ViewerTarget) async {
        await begin(target) { await self.session.connect(to: target, config: $0) }
    }

    func begin(_ target: ViewerTarget, _ first: (DisplayConfig) async -> Void) async {
        guard !inStream, let metrics = ScreenMetrics.current(), let config = plan(metrics) else {
            if !inStream { errorMessage = "Không đọc được kích thước màn hình." }
            return
        }
        self.target = target
        connectingName = displayName(of: target)
        errorMessage = nil
        inStream = true
        currentConfig = config
        await first(config)
        // Người dùng bấm Huỷ khi đang kết nối: nếu phiên vẫn kịp thành công thì đóng lại, không để stream chạy ngầm.
        guard inStream else {
            if session.state != .idle { await session.disconnect() }
            return
        }
        await refreshTrust()
        await recordManualConnection()
        self.target = session.connectedTarget ?? target
        if let hostId = session.refusedHostId { refusedHost = RefusedHost(target: target, hostId: hostId) }
        failIfNeeded()
    }

    /// Chuẩn bị chế độ làm việc trước khi kết nối (dùng mặc định hoặc ép chế độ cụ thể).
    func prepareForConnect(mode: WorkMode? = nil) {
        let targetMode = mode ?? defaultWorkMode
        activeWorkMode = targetMode
        if let neededScreen = targetMode.screenMode, screenMode != neededScreen {
            screenMode = neededScreen
        }
    }

    /// Đổi giữa 5 chế độ làm việc ngay khi đang kết nối Mac.
    func switchWorkMode(to next: WorkMode) {
        guard activeWorkMode != next else { return }
        let wasControl = activeWorkMode.isControlMode
        activeWorkMode = next
        if wasControl != next.isControlMode {
            let paused = next.isControlMode
            Task { await session.setVideoPaused(paused) }
        }
        if let neededScreen = next.screenMode, screenMode != neededScreen {
            screenMode = neededScreen
        }
        // Vào/ra chế độ điều khiển đổi `display.config` (màn hình thật ↔ màn hình theo điện thoại).
        if wasControl != next.isControlMode { displayOptionsChanged() }
    }

    /// Thoát về danh sách host, gửi `bye` lịch sự (cũng là nút Huỷ khi đang kết nối).
    func disconnect() async {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
        inStream = false
        selectedDisplayId = nil
        activeWorkMode = defaultWorkMode
        suspended = false
        macKeyboard.reset()
        await session.disconnect()
    }

    private func start(_ target: ViewerTarget, _ config: DisplayConfig) async {
        currentConfig = config
        await session.connect(to: target, config: config)
        failIfNeeded()
    }

    enum FailureAction: Equatable {
        case deferUntilActive
        case autoReconnect
        case finish
    }

    static func failureAction(
        isPairing: Bool,
        suspended: Bool,
        isSceneActive: Bool,
        isTransient: Bool,
        hasTarget: Bool
    ) -> FailureAction {
        if suspended || !isSceneActive {
            return isPairing ? .finish : .deferUntilActive
        }
        if !isPairing, isTransient, hasTarget {
            return .autoReconnect
        }
        return .finish
    }

    /// Phiên hỏng (host đóng, mạng mất) → thử tự kết nối lại nếu lỗi mạng tạm thời, ngược lại về danh sách. An toàn khi gọi lặp.
    func failIfNeeded() {
        guard inStream, reconnectAttempt == 0, case .failed(let message) = session.state else { return }
        switch Self.failureAction(
            isPairing: isPairing,
            suspended: suspended,
            isSceneActive: isSceneActive,
            isTransient: session.lastFailureTransient,
            hasTarget: target != nil
        ) {
        case .deferUntilActive:
            suspended = true
        case .autoReconnect:
            if let target { startAutoReconnect(initialTarget: target, fallbackMessage: message) }
        case .finish:
            finishFailedSession(message: message)
        }
    }

    private func finishFailedSession(message: String) {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
        inStream = false
        selectedDisplayId = nil
        activeWorkMode = defaultWorkMode
        errorMessage = message
        // Phiên có thể vừa bị thu hồi (host đã bị xoá khỏi danh sách) → cập nhật nhãn "Đã ghép"/"Chưa ghép".
        Task {
            await session.disconnect()
            await refreshTrust()
        }
    }

    private func startAutoReconnect(initialTarget: ViewerTarget, fallbackMessage: String) {
        reconnectTask?.cancel()
        reconnectAttempt = 1
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            let delays = [1, 2, 4]
            var latestMessage = fallbackMessage
            for (index, delaySeconds) in delays.enumerated() {
                reconnectAttempt = index + 1
                do {
                    try await Task.sleep(for: .seconds(delaySeconds))
                } catch {
                    return
                }
                guard inStream, !Task.isCancelled else { return }
                if suspended || !isSceneActive {
                    suspended = true
                    reconnectAttempt = 0
                    reconnectTask = nil
                    return
                }
                let candidates = reconnectCandidates(primary: initialTarget)
                guard let config = plan(ScreenMetrics.current() ?? orientation.latest) else { break }
                currentConfig = config
                await session.connect(candidates: candidates, config: config)
                guard inStream, !Task.isCancelled else { return }
                if suspended || !isSceneActive {
                    suspended = true
                    reconnectAttempt = 0
                    reconnectTask = nil
                    return
                }
                if session.state == .streaming {
                    reconnectAttempt = 0
                    reconnectTask = nil
                    target = session.connectedTarget ?? initialTarget
                    await refreshTrust()
                    await recordManualConnection()
                    return
                }
                if case .failed(let msg) = session.state {
                    latestMessage = msg
                    if !session.lastFailureTransient { break }
                } else {
                    break
                }
            }
            guard inStream, !Task.isCancelled else { return }
            finishFailedSession(message: latestMessage)
        }
    }

    private func reconnectCandidates(primary: ViewerTarget) -> [ViewerTarget] {
        var list = [primary]
        guard TailscaleSupport.detect() == .active else { return list }
        let tailscaleAddresses = knownHosts.compactMap(\.lastAddress).filter(TailscaleSupport.isTailscaleHost)
        for address in tailscaleAddresses {
            if let parsed = ViewerTarget.parse(manual: address), !list.contains(parsed) {
                list.append(parsed)
            }
        }
        return list
    }

    // MARK: Vòng đời scene

    /// Theo dõi trạng thái `.active` ↔ `.inactive`/`.background` (vd. có cuộc gọi đến hoặc chuyển app).
    func setSceneActive(_ active: Bool) {
        isSceneActive = active
        if !active, inStream, !isPairing, reconnectTask != nil {
            reconnectTask?.cancel()
            reconnectTask = nil
            reconnectAttempt = 0
            suspended = true
        }
    }

    /// iOS treo socket khi vào nền → xin thời gian nền ngắn để gửi `bye` sạch sang Mac và giữ trạng thái chờ nối lại khi quay về.
    func enterBackground() async {
        guard inStream, !isPairing else { return }
        suspended = true
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
        guard session.state == .streaming || session.state == .connecting else { return }
        let bgTask = UIApplication.shared.beginBackgroundTask(withName: "XdeskBackgroundDisconnect")
        defer {
            if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) }
        }
        await session.disconnect()
    }

    func enterForeground() async {
        guard suspended, inStream, let target else { return }
        suspended = false
        guard session.state != .streaming else {
            ensureDisplayConfigSynced()
            return
        }
        guard let config = plan(ScreenMetrics.current() ?? orientation.latest) else { return }
        currentConfig = config
        let candidates = reconnectCandidates(primary: target)
        await session.connect(candidates: candidates, config: config)
        guard inStream, !suspended, isSceneActive else { return }
        if session.state == .streaming {
            targetUpdateAfterReconnect(initialTarget: target)
            return
        }
        // Wi-Fi / Tailscale vừa tỉnh từ nền hoặc cuộc gọi có thể chậm 0.5–1.5 s → thử tự kết nối lại nếu lỗi tạm thời.
        if let hostId = session.refusedHostId { refusedHost = RefusedHost(target: target, hostId: hostId) }
        if !isPairing, session.refusedHostId == nil, session.lastFailureTransient, case .failed(let message) = session.state {
            startAutoReconnect(initialTarget: target, fallbackMessage: message)
            return
        }
        failIfNeeded()
    }

    private func targetUpdateAfterReconnect(initialTarget: ViewerTarget) {
        reconnectAttempt = 0
        target = session.connectedTarget ?? initialTarget
        Task {
            await refreshTrust()
            await recordManualConnection()
        }
    }

    // MARK: Xoay màn hình

    func screenChanged(_ metrics: ScreenMetrics) { orientation.update(metrics) }

    /// Đảm bảo cấu hình màn hình trên Mac luôn khớp kích thước/hướng hiện tại (vd. xoay máy trong lúc đang kết nối hoặc ở nền).
    func ensureDisplayConfigSynced() {
        guard inStream, !suspended, !isRestarting, session.state == .streaming else { return }
        guard let metrics = orientation.latest ?? ScreenMetrics.current(),
              let desired = plan(metrics), desired != currentConfig else { return }
        Task { await syncDisplayConfig() }
    }

    private func screenSettled() {
        guard inStream, !suspended, !isRestarting, session.state == .streaming else { return }
        Task { await syncDisplayConfig() }
    }

    /// Đổi Bản sao/Mở rộng hoặc kiểu vừa khung giữa phiên → mở lại phiên với `display.config` mới (như khi xoay máy).
    private func displayOptionsChanged() {
        guard inStream, !suspended, !isRestarting, session.state == .streaming else { return }
        Task { await syncDisplayConfig() }
    }

    /// Host chưa đổi mode giữa phiên → ưu tiên đổi cấu hình nóng; fallback mở lại phiên nếu host cũ.
    private func syncDisplayConfig() async {
        isRestarting = true
        defer { isRestarting = false }
        while inStream, !suspended, let target, let config = plan(orientation.latest ?? ScreenMetrics.current()), config != currentConfig {
            if session.supportsHotReconfigure, await session.reconfigureDisplay(config) {
                currentConfig = config
                continue
            }
            await session.disconnect()
            await start(target, config)
            guard session.state == .streaming else { return }
        }
    }

    func plan(_ metrics: ScreenMetrics?) -> DisplayConfig? {
        guard let metrics else { return nil }
        let targetFps = UInt32(qualityPreset.effectiveFps(maxDeviceFps: metrics.maxFps))
        guard var config = DisplayConfigPlanner.config(
            pointsWidth: metrics.size.width, pointsHeight: metrics.size.height, scale: metrics.scale,
            fps: targetFps, codec: videoCodec,
            // Chế độ điều khiển (chuột/bàn phím/trình chiếu) không có hình: giữ nguyên màn hình thật của Mac
            // (chiếu gốc, không tạo màn hình ảo, không co cửa sổ, không đổi khi xoay điện thoại).
            mode: activeWorkMode.isControlMode ? .mirror : screenMode,
            mirrorFit: activeWorkMode.isControlMode ? .native : mirrorFit
        ) else { return nil }
        config.videoPaused = activeWorkMode.isControlMode ? true : nil
        config.displayId = (screenMode == .mirror ? selectedDisplayId : nil)
        config.showCursor = showCursor ? nil : false
        return config
    }
}

/// Luôn `.encrypted`; plaintext chỉ tồn tại ở build Debug và chỉ khi truyền `--plaintext`.
enum AppSecurity {
    static var current: TransportSecurity {
        #if DEBUG
        CommandLine.arguments.contains("--plaintext") ? .devPlaintext : .encrypted
        #else
        .encrypted
        #endif
    }
}
