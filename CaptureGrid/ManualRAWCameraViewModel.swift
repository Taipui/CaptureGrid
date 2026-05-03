//
//  ManualRAWCameraViewModel.swift
//  CaptureGrid
//
//  Created by Codex on 2026/04/21.
//

@preconcurrency import AVFoundation
import Combine
import CoreMedia
import Foundation
import SwiftUI
import simd

struct ResolutionOption: Identifiable, Hashable {
    let dimensions: CMVideoDimensions

    var id: String {
        "\(dimensions.width)x\(dimensions.height)"
    }

    var label: String {
        "\(dimensions.width) x \(dimensions.height)"
    }

    static func == (lhs: ResolutionOption, rhs: ResolutionOption) -> Bool {
        lhs.dimensions.width == rhs.dimensions.width && lhs.dimensions.height == rhs.dimensions.height
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(dimensions.width)
        hasher.combine(dimensions.height)
    }
}

struct CameraFormatOption: Identifiable, Hashable {
    let id: String
    let format: AVCaptureDevice.Format
    let videoDimensions: CMVideoDimensions
    let maxPhotoDimensions: CMVideoDimensions
    let maxFrameRate: Double
    let pixelFormatCode: String

    var label: String {
        let fpsText = maxFrameRate.isFinite ? String(format: "%.0f fps", maxFrameRate) : "fps n/a"
        return "\(videoDimensions.width) x \(videoDimensions.height) | photo \(maxPhotoDimensions.width) x \(maxPhotoDimensions.height) | \(pixelFormatCode) | \(fpsText)"
    }

    static func == (lhs: CameraFormatOption, rhs: CameraFormatOption) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct SavedCaptureMetadata: Encodable {
    let capturedAt: String
    let rawFilename: String
    let iso: Float
    let exposureSeconds: Double
    let lensPosition: Float
    let photoDimensions: [Int32]
    let intrinsicMatrix: [[Float]]
    let intrinsicReferenceDimensions: [Double]?
}

final class ManualRAWCameraViewModel: NSObject, ObservableObject, @unchecked Sendable {
    @Published var iso: Double = 100
    @Published var shutterSeconds: Double = 1.0 / 120.0
    @Published var lensPosition: Double = 1.0
    @Published var isCapturing = false
    @Published var isRAWCaptureSupported = false
    @Published var formatOptions: [CameraFormatOption] = []
    @Published var selectedFormatID: String = ""
    @Published var resolutionOptions: [ResolutionOption] = []
    @Published var selectedResolutionID: String = ""
    @Published var lastCaptureSummary: String?
    @Published var lastSavedPath: String?
    @Published var savedCaptureURLs: [URL] = []
    @Published var errorMessage: String?
    @Published var savedFilename: String = ""
    @Published var isCorrectionLockEnabled = true
    @Published var intervalSeconds: Double = 2.0
    @Published private(set) var focusModeLabel = "unknown"
    @Published private(set) var sessionStatusTitle = "Initializing camera"
    @Published private(set) var sessionStatusDetail = "AVCaptureSession をセットアップしています。"
    @Published private(set) var intrinsicsLabel = "waiting for sample buffer"
    @Published private(set) var intervalState: IntervalCaptureState = .idle

    let captureSession = AVCaptureSession()

    var canCaptureRAW: Bool {
        isRAWCaptureSupported && !isCapturing
    }

    var rawSupportLabel: String {
        isRAWCaptureSupported ? "Supported" : "Unsupported on current device/format"
    }

    var selectedFormatLabel: String {
        formatOptions.first(where: { $0.id == selectedFormatID })?.label ?? "No active format"
    }

    var selectedResolutionLabel: String {
        resolutionOptions.first(where: { $0.id == selectedResolutionID })?.label ?? "No resolution"
    }

    var isoRange: ClosedRange<Double> {
        guard let device else { return 25...2000 }
        return Double(device.activeFormat.minISO)...Double(device.activeFormat.maxISO)
    }

    var shutterRange: ClosedRange<Double> {
        guard let device else { return 1.0 / 4000.0...0.25 }
        return CMTimeGetSeconds(device.activeFormat.minExposureDuration)...CMTimeGetSeconds(device.activeFormat.maxExposureDuration)
    }

    var isoLabel: String {
        String(format: "%.0f", iso)
    }

    var shutterLabel: String {
        let denominator = Int(max(1, round(1.0 / max(shutterSeconds, 0.00025))))
        if shutterSeconds >= 1 {
            return String(format: "%.2fs", shutterSeconds)
        }
        return "1/\(denominator)s"
    }

    var focusLabel: String {
        String(format: "%.2f", lensPosition)
    }

    private let sessionQueue = DispatchQueue(label: "CaptureGrid.camera.session")
    private let videoOutputQueue = DispatchQueue(label: "CaptureGrid.camera.video-output")
    private let fileWriteQueue = DispatchQueue(label: "CaptureGrid.camera.file-write")

    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()

    private var device: AVCaptureDevice?
    private var latestIntrinsicMatrix: matrix_float3x3?
    private var latestIntrinsicReferenceDimensions: CGSize?
    
    private var intervalCancellable: AnyCancellable?

    func handleViewAppeared() async {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            configureSessionIfNeeded()
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            if granted {
                configureSessionIfNeeded()
            } else {
                sessionStatusTitle = "Camera permission denied"
                sessionStatusDetail = "設定からカメラ権限を有効化してください。"
                errorMessage = "カメラへのアクセスが許可されていません。"
            }
        default:
            sessionStatusTitle = "Camera unavailable"
            sessionStatusDetail = "設定からカメラ権限を有効化してください。"
            errorMessage = "カメラへのアクセスが許可されていません。"
        }
    }

    func selectResolution(id: String) {
        guard let option = resolutionOptions.first(where: { $0.id == id }) else { return }
        selectedResolutionID = option.id
        sessionQueue.async(group: nil, qos: .userInitiated, flags: []) { [weak self] in
            self?.photoOutput.maxPhotoDimensions = option.dimensions
        }
    }

    func selectFormat(id: String) {
        selectedFormatID = id

        sessionQueue.async(group: nil, qos: .userInitiated, flags: []) { [weak self] in
            guard let self, let device = self.device else { return }
            guard let format = device.formats.first(where: { self.formatID(for: $0) == id }) else { return }

            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                device.activeFormat = format

                let preservedISO = min(max(Float(self.iso), format.minISO), format.maxISO)
                let preservedDuration = self.clampedDuration(
                    CMTime(seconds: self.shutterSeconds, preferredTimescale: 1_000_000_000),
                    for: device
                )

                if device.isExposureModeSupported(.custom) {
                    device.setExposureModeCustom(
                        duration: preservedDuration,
                        iso: preservedISO,
                        completionHandler: nil
                    )
                }

                let updatedResolutions = self.makeResolutionOptions(for: format)
                let selectedResolution = updatedResolutions.last
                if let selectedResolution {
                    self.photoOutput.maxPhotoDimensions = selectedResolution.dimensions
                }

                self.updatePublishedCameraState(
                    for: device,
                    preferredFormatID: id,
                    preferredResolutionID: selectedResolution?.id,
                    isoOverride: Double(preservedISO),
                    shutterOverride: CMTimeGetSeconds(preservedDuration)
                )
            } catch {
                Task { @MainActor in
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func updateISO(_ value: Double) {
        iso = clamped(value, range: isoRange)
        guard isCorrectionLockEnabled else { return }
        applyManualExposure()
    }

    func updateShutterSeconds(_ value: Double) {
        shutterSeconds = clamped(value, range: shutterRange)
        guard isCorrectionLockEnabled else { return }
        applyManualExposure()
    }

    func updateLensPosition(_ value: Double) {
        lensPosition = clamped(value, range: 0...1)
        guard isCorrectionLockEnabled else { return }
        applyFocusLock()
    }

    func lockFocusToFurthestDistance() {
        lensPosition = 1
        guard isCorrectionLockEnabled else { return }
        applyFocusLock()
    }

    func captureRAWPhoto() {
        guard canCaptureRAW else { return }
        isCapturing = true
        errorMessage = nil

        sessionQueue.async(group: nil, qos: .userInitiated, flags: []) { [weak self] in
            guard let self else { return }
            guard let rawPixelFormat = self.photoOutput.availableRawPhotoPixelFormatTypes.first else {
                Task { @MainActor in
                    self.isCapturing = false
                    self.errorMessage = "RAW pixel format が利用できません。"
                }
                return
            }

            let settings = AVCapturePhotoSettings(rawPixelFormatType: rawPixelFormat)
            settings.flashMode = .off
            settings.photoQualityPrioritization = .speed
            settings.isAutoVirtualDeviceFusionEnabled = false
            settings.isAutoRedEyeReductionEnabled = false
            settings.isAutoContentAwareDistortionCorrectionEnabled = false
            settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
            if #available(iOS 18.0, *) {
                if self.photoOutput.isShutterSoundSuppressionSupported {
                    settings.isShutterSoundSuppressionEnabled = true
                }
            }

            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }
    
    func setCorrectionLockEnabled(_ enabled: Bool) {
        isCorrectionLockEnabled = enabled

        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }

            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                if enabled {
                    if device.isSmoothAutoFocusSupported {
                        device.isSmoothAutoFocusEnabled = false
                    }
                    if device.isFocusModeSupported(.locked) {
                        device.setFocusModeLocked(lensPosition: Float(self.lensPosition), completionHandler: nil)
                    }
                    if device.isExposureModeSupported(.custom) {
                        let duration = self.secondsToCMTime(self.shutterSeconds, device: device)
                        device.setExposureModeCustom(duration: duration, iso: Float(self.iso), completionHandler: nil)
                    }
                    if device.isWhiteBalanceModeSupported(.locked) {
                        device.whiteBalanceMode = .locked
                    }
                    if device.isGeometricDistortionCorrectionSupported {
                        device.isGeometricDistortionCorrectionEnabled = false
                    }
                } else {
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                    if device.isSmoothAutoFocusSupported {
                        device.isSmoothAutoFocusEnabled = true
                    }
                    device.isSubjectAreaChangeMonitoringEnabled = true
                    if device.isGeometricDistortionCorrectionSupported {
                        device.isGeometricDistortionCorrectionEnabled = true
                    }
                }

                let focusModeLabel = self.focusModeDescription(device.focusMode)
                Task { @MainActor in
                    self.focusModeLabel = focusModeLabel
                }
            } catch {
                Task { @MainActor in
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func startIntervalCapture() {
        guard intervalState != .running else { return }
        intervalState = .running

        intervalCancellable = Timer
            .publish(every: intervalSeconds, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self else { return }
                guard self.intervalState == .running else { return }
                guard self.canCaptureRAW else { return }

                self.captureRAWPhoto()
            }
    }

    func pauseIntervalCapture() {
        guard intervalState == .running else { return }
        intervalState = .paused
        intervalCancellable?.cancel()
        intervalCancellable = nil
    }
    
    private func configureSessionIfNeeded() {
        sessionQueue.async(group: nil, qos: .userInitiated, flags: []) { [weak self] in
            guard let self else { return }
            guard self.captureSession.inputs.isEmpty else {
                self.startSession()
                return
            }

            self.captureSession.beginConfiguration()
            self.captureSession.sessionPreset = .photo

            do {
                guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
                    throw CameraSetupError.noBackCamera
                }

                try self.configureDevice(camera)

                let input = try AVCaptureDeviceInput(device: camera)
                guard self.captureSession.canAddInput(input) else {
                    throw CameraSetupError.cannotAddInput
                }
                self.captureSession.addInput(input)

                guard self.captureSession.canAddOutput(self.photoOutput) else {
                    throw CameraSetupError.cannotAddPhotoOutput
                }
                self.captureSession.addOutput(self.photoOutput)

                guard self.captureSession.canAddOutput(self.videoOutput) else {
                    throw CameraSetupError.cannotAddVideoOutput
                }
                self.captureSession.addOutput(self.videoOutput)

                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.setSampleBufferDelegate(self, queue: self.videoOutputQueue)

                if let photoConnection = self.photoOutput.connection(with: .video),
                   photoConnection.isVideoStabilizationSupported {
                    photoConnection.preferredVideoStabilizationMode = .off
                }

                if let videoConnection = self.videoOutput.connection(with: .video) {
                    if videoConnection.isVideoStabilizationSupported {
                        videoConnection.preferredVideoStabilizationMode = .off
                    }
                    if videoConnection.isCameraIntrinsicMatrixDeliverySupported {
                        videoConnection.isCameraIntrinsicMatrixDeliveryEnabled = true
                    }
                }

                self.photoOutput.maxPhotoQualityPrioritization = .speed
                self.photoOutput.isResponsiveCaptureEnabled = false
                self.photoOutput.isFastCapturePrioritizationEnabled = false
                self.photoOutput.isAutoDeferredPhotoDeliveryEnabled = false
                self.photoOutput.isContentAwareDistortionCorrectionEnabled = false
                self.photoOutput.photoSettingsForSceneMonitoring = nil

                self.captureSession.commitConfiguration()

                self.device = camera
                self.updatePublishedCameraState(for: camera)
                self.startSession()
            } catch {
                self.captureSession.commitConfiguration()
                Task { @MainActor in
                    self.sessionStatusTitle = "Setup failed"
                    self.sessionStatusDetail = "AVCaptureSession を開始できませんでした。"
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func configureDevice(_ device: AVCaptureDevice) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }

        if device.isGeometricDistortionCorrectionSupported {
            device.isGeometricDistortionCorrectionEnabled = false
        }
        if device.isSmoothAutoFocusSupported {
            device.isSmoothAutoFocusEnabled = false
        }
        if device.isFocusModeSupported(.locked) {
            device.setFocusModeLocked(lensPosition: 1, completionHandler: nil)
        }
        if device.isExposureModeSupported(.custom) {
            let defaultISO = min(max(device.activeFormat.minISO, 100), device.activeFormat.maxISO)
            let defaultDuration = CMTimeMake(value: 1, timescale: 120)
            device.setExposureModeCustom(duration: clampedDuration(defaultDuration, for: device), iso: defaultISO, completionHandler: nil)
        }
        if device.isWhiteBalanceModeSupported(.locked) {
            device.whiteBalanceMode = .locked
        }
    }

    private func updatePublishedCameraState(
        for device: AVCaptureDevice,
        preferredFormatID: String? = nil,
        preferredResolutionID: String? = nil,
        isoOverride: Double? = nil,
        shutterOverride: Double? = nil
    ) {
        let formats = makeFormatOptions(for: device)
        let activeFormatID = preferredFormatID ?? formatID(for: device.activeFormat)
        let resolutions = makeResolutionOptions(for: device.activeFormat)
        let selectedResolution = resolutions.first(where: { $0.id == preferredResolutionID }) ?? resolutions.last
        let publishedISO = isoOverride ?? Double(min(max(device.activeFormat.minISO, 100), device.activeFormat.maxISO))
        let publishedShutter = shutterOverride ?? CMTimeGetSeconds(clampedDuration(CMTimeMake(value: 1, timescale: 120), for: device))

        Task { @MainActor in
            self.isRAWCaptureSupported = !self.photoOutput.availableRawPhotoPixelFormatTypes.isEmpty
            self.formatOptions = formats
            self.selectedFormatID = activeFormatID
            self.resolutionOptions = resolutions
            self.selectedResolutionID = selectedResolution?.id ?? ""
            self.iso = publishedISO
            self.shutterSeconds = publishedShutter
            self.lensPosition = 1
            self.focusModeLabel = self.focusModeDescription(device.focusMode)
            self.sessionStatusTitle = "Manual RAW camera ready"
            self.sessionStatusDetail = "RAW(DNG) capture と camera intrinsics の取得が有効です。"
        }

        if let selectedResolution {
            photoOutput.maxPhotoDimensions = selectedResolution.dimensions
        }
    }

    private func startSession() {
        guard !captureSession.isRunning else { return }
        captureSession.startRunning()
    }

    private func applyManualExposure() {
        sessionQueue.async(group: nil, qos: .userInitiated, flags: []) { [weak self] in
            guard let self, let device = self.device, device.isExposureModeSupported(.custom) else { return }
            do {
                try device.lockForConfiguration()
                let duration = self.secondsToCMTime(self.shutterSeconds, device: device)
                device.setExposureModeCustom(duration: duration, iso: Float(self.iso), completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                Task { @MainActor in
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func applyFocusLock() {
        sessionQueue.async(group: nil, qos: .userInitiated, flags: []) { [weak self] in
            guard let self, let device = self.device, device.isFocusModeSupported(.locked) else { return }
            do {
                try device.lockForConfiguration()
                device.setFocusModeLocked(lensPosition: Float(self.lensPosition), completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                Task { @MainActor in
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func secondsToCMTime(_ seconds: Double, device: AVCaptureDevice) -> CMTime {
        let desired = CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
        return clampedDuration(desired, for: device)
    }

    private func clampedDuration(_ duration: CMTime, for device: AVCaptureDevice) -> CMTime {
        let minSeconds = CMTimeGetSeconds(device.activeFormat.minExposureDuration)
        let maxSeconds = CMTimeGetSeconds(device.activeFormat.maxExposureDuration)
        let value = clamped(CMTimeGetSeconds(duration), range: minSeconds...maxSeconds)
        return CMTime(seconds: value, preferredTimescale: 1_000_000_000)
    }

    private func clamped(_ value: Double, range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private func makeResolutionOptions(for format: AVCaptureDevice.Format) -> [ResolutionOption] {
        var seen = Set<String>()
        var resolutions: [ResolutionOption] = []
        for dimensions in format.supportedMaxPhotoDimensions {
            let key = "\(dimensions.width)x\(dimensions.height)"
            if seen.insert(key).inserted {
                resolutions.append(ResolutionOption(dimensions: dimensions))
            }
        }
        resolutions.sort { lhs, rhs in
            Int(lhs.dimensions.width) * Int(lhs.dimensions.height) < Int(rhs.dimensions.width) * Int(rhs.dimensions.height)
        }
        return resolutions
    }

    private func makeFormatOptions(for device: AVCaptureDevice) -> [CameraFormatOption] {
        device.formats.compactMap { format in
            let resolutions = makeResolutionOptions(for: format)
            guard let maxPhotoDimensions = resolutions.last?.dimensions else {
                return nil
            }

            let videoDimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let maxFrameRate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? .nan

            return CameraFormatOption(
                id: formatID(for: format),
                format: format,
                videoDimensions: videoDimensions,
                maxPhotoDimensions: maxPhotoDimensions,
                maxFrameRate: maxFrameRate,
                pixelFormatCode: fourCharacterCodeString(CMFormatDescriptionGetMediaSubType(format.formatDescription))
            )
        }
    }

    private func formatID(for format: AVCaptureDevice.Format) -> String {
        String(describing: ObjectIdentifier(format))
    }

    private func fourCharacterCodeString(_ value: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff)
        ]

        if bytes.allSatisfy({ $0 >= 32 && $0 <= 126 }) {
            return String(bytes: bytes, encoding: .ascii) ?? String(format: "0x%08X", value)
        }

        return String(format: "0x%08X", value)
    }

    private func focusModeDescription(_ mode: AVCaptureDevice.FocusMode) -> String {
        switch mode {
        case .locked:
            return "locked"
        case .autoFocus:
            return "autoFocus"
        case .continuousAutoFocus:
            return "continuousAutoFocus"
        @unknown default:
            return "unknown"
        }
    }

    private func intrinsicsArray(from matrix: matrix_float3x3) -> [[Float]] {
        [
            [matrix.columns.0.x, matrix.columns.1.x, matrix.columns.2.x],
            [matrix.columns.0.y, matrix.columns.1.y, matrix.columns.2.y],
            [matrix.columns.0.z, matrix.columns.1.z, matrix.columns.2.z]
        ]
    }

    private func persistCapture(photo: AVCapturePhoto, data: Data) {
        let baseName = "capture-\(Int(Date().timeIntervalSince1970 * 1000))"
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CaptureGridStep1", isDirectory: true)

        guard let directory = root else {
            Task { @MainActor in
                self.errorMessage = "保存先ディレクトリを解決できませんでした。"
                self.isCapturing = false
            }
            return
        }

        let dngURL = directory.appendingPathComponent("\(baseName).dng")
        
        savedFilename = "\(baseName).dng"

        fileWriteQueue.async { [weak self] in
            guard let self else { return }

            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: dngURL, options: [.atomic])

                Task { @MainActor in
                    self.lastCaptureSummary = "DNG を保存しました。"
                    self.lastSavedPath = dngURL.path
                    self.savedCaptureURLs.append(dngURL)
                    self.isCapturing = false
                }
            } catch {
                Task { @MainActor in
                    self.errorMessage = error.localizedDescription
                    self.isCapturing = false
                }
            }
        }
    }
}

extension ManualRAWCameraViewModel: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: (any Error)?) {
        if let error {
            Task { @MainActor in
                self.errorMessage = error.localizedDescription
                self.isCapturing = false
            }
            return
        }

        guard let data = photo.fileDataRepresentation() else {
            Task { @MainActor in
                self.errorMessage = "RAWデータの書き出しに失敗しました。"
                self.isCapturing = false
            }
            return
        }

        Task { @MainActor in
            self.persistCapture(photo: photo, data: data)
        }
    }
}

extension ManualRAWCameraViewModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let device = self.device else { return }
        
        let currentISO = Double(device.iso)
        let currentShutter = CMTimeGetSeconds(device.exposureDuration)
        let currentLens = Double(device.lensPosition)
        let currentFocusModeLabel = self.focusModeDescription(device.focusMode)
        
        var capturedMatrix: matrix_float3x3?
        var capturedDimensions: CMVideoDimensions?
        
        if let matrixData = CMGetAttachment(
            sampleBuffer,
            key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
            attachmentModeOut: nil
        ) as? Data,
           matrixData.count >= MemoryLayout<matrix_float3x3>.size {
            capturedMatrix = matrixData.withUnsafeBytes { rawBuffer in
                rawBuffer.load(as: matrix_float3x3.self)
            }
            if let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) {
                capturedDimensions = CMVideoFormatDescriptionGetDimensions(formatDescription)
            }
        }
        
        Task { @MainActor in
            if let capturedMatrix {
                self.latestIntrinsicMatrix = capturedMatrix
                if let capturedDimensions {
                    self.latestIntrinsicReferenceDimensions = CGSize(width: Int(capturedDimensions.width), height: Int(capturedDimensions.height))
                    self.intrinsicsLabel = "\(capturedDimensions.width)x\(capturedDimensions.height) | fx \(String(format: "%.1f", capturedMatrix.columns.0.x)) fy \(String(format: "%.1f", capturedMatrix.columns.1.y))"
                } else {
                    self.intrinsicsLabel = "intrinsics updated"
                }
            }
            
            if !self.isCorrectionLockEnabled {
                self.iso = currentISO
                self.shutterSeconds = currentShutter
                self.lensPosition = currentLens
            }
            self.focusModeLabel = currentFocusModeLabel
        }
    }
}

enum IntervalCaptureState {
    case idle
    case running
    case paused
}

private enum CameraSetupError: LocalizedError {
    case noBackCamera
    case cannotAddInput
    case cannotAddPhotoOutput
    case cannotAddVideoOutput

    var errorDescription: String? {
        switch self {
        case .noBackCamera:
            "背面カメラが見つかりません。"
        case .cannotAddInput:
            "カメラ入力をセッションへ追加できません。"
        case .cannotAddPhotoOutput:
            "写真出力をセッションへ追加できません。"
        case .cannotAddVideoOutput:
            "ビデオ出力をセッションへ追加できません。"
        }
    }
}
