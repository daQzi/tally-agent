import AVFoundation
import CoreImage
import PhotosUI
import SwiftUI
import UIKit

/// Native camera QR code scanner with flashlight torch toggle, Photos library QR decode,
/// and camera-permission guidance matching Android `QrScannerActivity`.
public struct QRScannerSheet: View {
    public let palette: DingPinMobilePalette
    public var onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    private let l10n = L10nStore.shared

    @State private var cameraAuthStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var torchEnabled: Bool = false
    @State private var hasTorch: Bool = AVCaptureDevice.default(for: .video)?.hasTorch == true
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var albumErrorMessage: String? = nil

    public init(palette: DingPinMobilePalette, onScanned: @escaping (String) -> Void) {
        self.palette = palette
        self.onScanned = onScanned
    }

    public var body: some View {
        ZStack {
            Color(hex: 0x090B10).ignoresSafeArea()

            if cameraAuthStatus == .authorized {
                QRCameraPreviewRepresentable(torchEnabled: $torchEnabled) { value in
                    onScanned(value)
                    dismiss()
                }
                .ignoresSafeArea()
            } else {
                cameraPermissionFallback
            }

            // Viewfinder & chrome overlay
            VStack(spacing: 0) {
                // High-contrast top dark studio bar (always readable in Light & Dark Mode)
                HStack(spacing: 12) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                    .accessibilityLabel(l10n.t("btn.close"))

                    Spacer()

                    Text(l10n.t("lobby.scan_cta"))
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Spacer()

                    if hasTorch && cameraAuthStatus == .authorized {
                        Button {
                            torchEnabled.toggle()
                        } label: {
                            Image(systemName: torchEnabled ? "flashlight.on.fill" : "flashlight.off.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(torchEnabled ? Color(hex: 0x111317) : .white)
                                .frame(width: 44, height: 44)
                                .background(
                                    torchEnabled ? Color(hex: 0xFBBF24) : Color.white.opacity(0.14),
                                    in: Circle()
                                )
                        }
                        .accessibilityLabel(l10n.t(torchEnabled ? "pair.scan_torch_off" : "pair.scan_torch_on"))
                    } else {
                        Color.clear.frame(width: 44, height: 44)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .background(
                    LinearGradient(
                        colors: [Color(hex: 0x090B10).opacity(0.88), Color(hex: 0x090B10).opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                Spacer()

                if cameraAuthStatus == .authorized {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color(hex: 0x6BA6FF), Color(hex: 0x34D399)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 2.8
                        )
                        .frame(width: 248, height: 248)
                        .shadow(color: Color(hex: 0x3B82F6).opacity(0.32), radius: 14)
                }

                Spacer()

                // Bottom guidance + Album QR Picker
                VStack(spacing: 14) {
                    if let albumErrorMessage {
                        Text(albumErrorMessage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(hex: 0xFCA5A5))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color(hex: 0x35191C).opacity(0.92), in: Capsule())
                    }

                    Text(l10n.t("pair.scan_prompt"))
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Color(hex: 0xE2E8F0))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Color(hex: 0x12141A).opacity(0.82), in: Capsule())

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                        HStack(spacing: 8) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 16, weight: .semibold))
                            Text(l10n.t("pair.scan_album"))
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(minHeight: 46)
                        .padding(.horizontal, 22)
                        .background(Color(hex: 0x1C2029).opacity(0.94), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 28)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            refreshCameraPermission()
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            albumErrorMessage = nil
            Task {
                await decodePickedPhoto(newItem)
            }
        }
    }

    private var cameraPermissionFallback: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 46, weight: .medium))
                .foregroundStyle(Color(hex: 0x6BA6FF))

            Text(l10n.t("pair.scan_no_permission"))
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(Color(hex: 0xD0D6E1))
                .padding(.horizontal, 32)

            if cameraAuthStatus == .notDetermined {
                Button {
                    AVCaptureDevice.requestAccess(for: .video) { granted in
                        DispatchQueue.main.async {
                            cameraAuthStatus = granted ? .authorized : .denied
                        }
                    }
                } label: {
                    Text(l10n.t("pair.scan_grant_cam"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 22)
                        .background(Color(hex: 0x1D4ED8), in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                } label: {
                    Text(l10n.t("pair.scan_open_settings"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 22)
                        .background(Color(hex: 0x1D4ED8), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func refreshCameraPermission() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        cameraAuthStatus = status
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    cameraAuthStatus = granted ? .authorized : .denied
                }
            }
        }
    }

    @MainActor
    private func decodePickedPhoto(_ item: PhotosPickerItem) async {
        defer { selectedPhotoItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let uiImage = UIImage(data: data) else {
            albumErrorMessage = l10n.t("pair.scan_album_no_qr")
            return
        }
        let decoded: String? = await Task.detached(priority: .userInitiated) {
            Self.detectQRCode(in: uiImage)
        }.value

        if let decoded, !decoded.isEmpty {
            onScanned(decoded)
            dismiss()
        } else {
            albumErrorMessage = l10n.t("pair.scan_album_no_qr")
        }
    }

    private nonisolated static func detectQRCode(in image: UIImage) -> String? {
        let ciImage: CIImage?
        if let cg = image.cgImage {
            ciImage = CIImage(cgImage: cg)
        } else {
            ciImage = CIImage(image: image)
        }
        guard let ciImage else { return nil }
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let features = detector?.features(in: ciImage) ?? []
        for feature in features {
            if let qr = feature as? CIQRCodeFeature,
               let msg = qr.messageString?.trimmingCharacters(in: .whitespacesAndNewlines),
               !msg.isEmpty {
                return msg
            }
        }
        return nil
    }
}

private struct QRCameraPreviewRepresentable: UIViewControllerRepresentable {
    @Binding var torchEnabled: Bool
    var onDetected: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraViewController {
        let vc = QRCameraViewController()
        vc.onDetected = onDetected
        return vc
    }

    func updateUIViewController(_ uiViewController: QRCameraViewController, context: Context) {
        uiViewController.setTorch(enabled: torchEnabled)
    }
}

private final class QRCameraViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onDetected: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var captureDevice: AVCaptureDevice?
    private var didEmit = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input)
        else { return }
        self.captureDevice = device
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            if output.availableMetadataObjectTypes.contains(.qr) {
                output.metadataObjectTypes = [.qr]
            }
        }

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        self.previewLayer = layer

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    func setTorch(enabled: Bool) {
        guard let device = captureDevice, device.hasTorch else { return }
        let desired: AVCaptureDevice.TorchMode = enabled ? .on : .off
        guard device.torchMode != desired else { return }
        do {
            try device.lockForConfiguration()
            device.torchMode = desired
            device.unlockForConfiguration()
        } catch {
            // Ignore transient torch lock errors.
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setTorch(enabled: false)
        if session.isRunning {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.session.stopRunning()
            }
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !didEmit,
              let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = readable.stringValue,
              !value.isEmpty
        else { return }
        didEmit = true
        setTorch(enabled: false)
        session.stopRunning()
        onDetected?(value)
    }
}
