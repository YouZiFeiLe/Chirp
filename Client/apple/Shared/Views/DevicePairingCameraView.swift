@preconcurrency import AVFoundation
import ChirpMLS
import Observation
import SwiftUI
import Vision

struct DevicePairingCameraView: View {
    var serverInvite = false
    let onCode: @MainActor (String) -> Void
    let choosePhoto: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.openURL) private var openURL
    #endif
    @State private var camera = PairingCameraModel()
    @State private var delivered = false
    @State private var retry = 0

    private func importPhoto() {
        guard !delivered else { return }
        delivered = true
        camera.stop()
        choosePhoto()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    #if os(iOS)
                    if camera.failed {
                        phoneCameraRecovery
                    } else {
                        phoneViewfinder
                        photoButton.phoneAction(.neutral, expand: true)
                    }
                    #else
                    if !camera.failed {
                        MessageText(serverInvite ? "请将服务器二维码放入取景框" : "请扫描你本人新设备上的配对码")
                            .font(.headline).foregroundStyle(ChirpTheme.ink)
                    }
                    if let session = camera.session {
                        PairingCameraPreview(session: session)
                            .aspectRatio(1, contentMode: .fit)
                            .frame(maxWidth: 380)
                            .clipShape(.rect(cornerRadius: 18))
                            .overlay {
                                // Give the white guide a dark edge even over a white QR code.
                                RoundedRectangle(cornerRadius: 14)
                                    .strokeBorder(ChirpTheme.overlay, lineWidth: 6)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 12)
                                            .strokeBorder(.white, lineWidth: 2).padding(2)
                                    }
                                    .padding(16).allowsHitTesting(false)
                            }
                            .messageAccessibilityLabel("二维码取景框")
                    } else if camera.failed {
                        Image(systemName: "camera.fill").font(.largeTitle).foregroundStyle(ChirpTheme.accent)
                            .frame(width: 68, height: 68).background(ChirpTheme.hero, in: .circle)
                            .accessibilityHidden(true)
                        Text("无法使用摄像头").font(.title2.bold())
                        let denied = AVCaptureDevice.authorizationStatus(for: .video) == .denied
                        if denied {
                            MacPermissionHelp(message: "在「隐私与安全性」→「摄像头」中允许 Chirp 访问。")
                        } else {
                            Text("请检查摄像头是否已连接，或是否被其他应用占用。")
                                .foregroundStyle(ChirpTheme.secondary)
                        }
                        Button("重试", systemImage: "arrow.clockwise") { retry += 1 }
                            .macAction(denied ? .neutral : .secondary)
                    } else {
                        VStack(spacing: 20) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 54, weight: .light))
                                .foregroundStyle(ChirpTheme.accent)
                                .accessibilityHidden(true)
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在准备摄像头…").foregroundStyle(ChirpTheme.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 260)
                        .background(ChirpTheme.accentSubtle, in: .rect(cornerRadius: 18))
                    }
                    #endif
                }
                .controlSize(.large)
                .multilineTextAlignment(.center)
                .padding(24)
                #if os(iOS)
                .frame(maxWidth: 460)
                #endif
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .background(ChirpTheme.canvas)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .messageNavigationTitle(serverInvite ? "扫描服务器二维码" : "扫描新设备二维码")
            #if os(macOS)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                LoginActions {
                    Button("取消", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(action: importPhoto) {
                        Label("导入二维码图片", systemImage: "photo")
                    }
                    .macAction(.primary)
                    .accessibilityIdentifier("camera-import-code")
                }.macSheetFooter()
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { MessageText("取消") }.keyboardShortcut(.cancelAction)
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(width: 480, height: camera.failed ? 410 : camera.session == nil ? 466 : 564)
        #endif
        // The system camera permission prompt can temporarily make the scene inactive.
        .task(id: scenePhase == .background ? nil : retry) {
            guard scenePhase != .background else { camera.stop(); return }
            guard !delivered else { return }
            await camera.start { value in
                guard !delivered else { return }
                delivered = true; camera.stop(); onCode(value)
            }
        }
        .onDisappear { camera.stop() }
    }

    #if os(iOS)
    private var photoButton: some View {
        Button(action: importPhoto) {
            Label("从照片选择", systemImage: "photo.on.rectangle")
                .frame(maxWidth: .infinity, minHeight: 30)
                .contentShape(.rect)
        }
        .accessibilityIdentifier("camera-choose-photo")
    }

    private var phoneViewfinder: some View {
        VStack(spacing: 22) {
            MessageText(serverInvite ? "请将服务器连接码放入取景框" : "请扫描你本人新设备上的配对码")
                .font(.headline).foregroundStyle(ChirpTheme.ink)
            ZStack {
                ChirpTheme.sea
                if let session = camera.session {
                    PairingCameraPreview(session: session)
                        .messageAccessibilityLabel("二维码取景框")
                } else {
                    ProgressView("正在准备摄像头…")
                        .font(.callout).tint(.white).foregroundStyle(.white)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 28))
            .overlay {
                // The inner edge stays legible against light and dark camera frames.
                ScanGuide().stroke(ChirpTheme.overlay, lineWidth: 7)
                    .overlay { ScanGuide().stroke(.white, style: .init(lineWidth: 4, lineCap: .round)) }
                    .padding(28).allowsHitTesting(false)
            }
            .frame(maxWidth: 380)
        }
        .padding(.bottom, 6)
    }

    @ViewBuilder private var phoneCameraRecovery: some View {
        let permission = AVCaptureDevice.authorizationStatus(for: .video)
        VStack(spacing: 12) {
            Image(systemName: "camera.fill").font(.largeTitle).foregroundStyle(ChirpTheme.accent)
                .frame(width: 84, height: 84).background(ChirpTheme.hero, in: .circle)
                .accessibilityHidden(true)
                .padding(.bottom, 10)
            Text("无法使用摄像头").font(.title2.bold()).foregroundStyle(ChirpTheme.ink)
            Text(permission == .denied
                 ? "请在系统设置中允许 Chirp 使用摄像头。"
                 : "可以从照片中选择一张含有二维码的图片。")
                .foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 12)
        if permission == .denied {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                Label("打开系统设置", systemImage: "gearshape")
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .chirpPrimaryAction()
            photoButton.phoneTextAction()
        } else {
            photoButton.chirpPrimaryAction()
            if permission == .authorized {
                Button("重试", systemImage: "arrow.clockwise") { retry += 1 }.phoneTextAction()
            }
        }
    }
    #endif
}

#if os(iOS)
private struct ScanGuide: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) * 0.06
        let length = radius * 2.4
        var path = Path()
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                let dx = x == rect.minX ? length : -length
                let dy = y == rect.minY ? length : -length
                path.move(to: .init(x: x + dx, y: y))
                path.addArc(tangent1End: .init(x: x, y: y), tangent2End: .init(x: x, y: y + dy), radius: radius)
                path.addLine(to: .init(x: x, y: y + dy))
            }
        }
        return path
    }
}
#endif

@MainActor @Observable
private final class PairingCameraModel {
    private(set) var failed = false
    private(set) var session: AVCaptureSession?
    @ObservationIgnored private var capture: PairingCameraCapture?
    @ObservationIgnored private var generation = UUID()

    func start(onCode: @escaping @MainActor @Sendable (String) -> Void) async {
        guard capture == nil else { return }
        failed = false
        let token = UUID()
        generation = token
        let allowed = await AVCaptureDevice.requestAccess(for: .video)
        guard !Task.isCancelled, generation == token else { return }
        guard allowed else { failed = true; return }
        let value = PairingCameraCapture { [weak self] value in
            Task { @MainActor [weak self] in
                guard self?.generation == token else { return }
                onCode(value)
            }
        }
        capture = value
        do {
            try await value.start()
            guard generation == token else { return }
            try Task.checkCancellation()
            // Attaching the preview adds a connection to the session.
            session = value.session
        } catch {
            guard generation == token else { return }
            if !Task.isCancelled {
                failed = true
            }
            stop()
        }
    }

    func stop() {
        generation = UUID()
        session = nil
        capture?.stop()
        capture = nil
    }
}

// All capture configuration and lifecycle writes run on controlQueue. Frame
// state is confined to frameQueue; only decoded public request text leaves it.
private final class PairingCameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private static let controlQueue = DispatchQueue(label: "cn.youzifeile.chirp.pairing-camera")
    private let frameQueue = DispatchQueue(label: "cn.youzifeile.chirp.pairing-qr")
    private let onCode: @Sendable (String) -> Void
    private var delivered = false
    private var lastFrame: TimeInterval = 0

    init(onCode: @escaping @Sendable (String) -> Void) {
        self.onCode = onCode
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            Self.controlQueue.async { [self] in
                do {
                    try configure()
                    session.startRunning()
                    guard session.isRunning else { throw DevicePairingError.cameraUnavailable }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func configure() throws {
        guard let device = AVCaptureDevice.default(for: .video) else { throw DevicePairingError.cameraUnavailable }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frameQueue)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        #if os(iOS)
        session.automaticallyConfiguresApplicationAudioSession = false
        #endif
        session.sessionPreset = .medium
        guard session.canAddInput(input) else { throw DevicePairingError.cameraUnavailable }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw DevicePairingError.cameraUnavailable }
        session.addOutput(output)
    }

    func stop() {
        Self.controlQueue.async { [self] in
            session.stopRunning()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date.timeIntervalSinceReferenceDate
        guard !delivered, now - lastFrame >= 0.25, let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = now
        let request = VNDetectBarcodesRequest(); request.symbologies = [.qr]
        do {
            try VNImageRequestHandler(cvPixelBuffer: image).perform([request])
            let values = (request.results ?? []).compactMap(\.payloadStringValue)
            guard values.count == 1, let value = values.first, value.utf8.count <= 4096, value.hasPrefix("chirp://") else { return }
            delivered = true; onCode(value)
        } catch { /* A blurred frame can be retried without authorizing anything. */ }
    }
}

#if os(iOS)
private struct PairingCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PairingPreviewUIView {
        let view = PairingPreviewUIView(); view.preview.session = session; view.preview.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ uiView: PairingPreviewUIView, context: Context) {
        if uiView.preview.session !== session { uiView.preview.session = session }
    }
}
private final class PairingPreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}
#elseif os(macOS)
private struct PairingCameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let view = NSView(); view.wantsLayer = true
        let preview = AVCaptureVideoPreviewLayer(session: session); preview.videoGravity = .resizeAspectFill
        view.layer = preview
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        if let preview = nsView.layer as? AVCaptureVideoPreviewLayer, preview.session !== session {
            preview.session = session
        }
    }
}
#endif
