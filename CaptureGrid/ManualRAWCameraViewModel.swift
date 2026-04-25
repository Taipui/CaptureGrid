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
    @Published var resolutionOptions: [ResolutionOption] = []
    @Published var selectedResolutionID: String = ""
    @Published var lastCaptureSummary: String?
    @Published var lastSavedPath: String?
    @Published var errorMessage: String?
    @Published var savedFilename: String = ""
    @Published private(set) var sessionStatusTitle = "Initializing camera"
    @Published private(set) var sessionStatusDetail = "AVCaptureSession をセットアップしています。"
    @Published private(set) var intrinsicsLabel = "waiting for sample buffer"

    let captureSession = AVCaptureSession()

    var canCaptureRAW: Bool {
        isRAWCaptureSupported && !isCapturing
    }

    var rawSupportLabel: String {
        isRAWCaptureSupported ? "Supported" : "Unsupported on current device/format"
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

    func updateISO(_ value: Double) {
        iso = clamped(value, range: isoRange)
        applyManualExposure()
    }

    func updateShutterSeconds(_ value: Double) {
        shutterSeconds = clamped(value, range: shutterRange)
        applyManualExposure()
    }

    func updateLensPosition(_ value: Double) {
        lensPosition = clamped(value, range: 0...1)
        applyFocusLock()
    }

    func lockFocusToFurthestDistance() {
        lensPosition = 1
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

    private func updatePublishedCameraState(for device: AVCaptureDevice) {
        var seen = Set<String>()
        var resolutions: [ResolutionOption] = []
        for dimensions in device.activeFormat.supportedMaxPhotoDimensions {
            let key = "\(dimensions.width)x\(dimensions.height)"
            if seen.insert(key).inserted {
                resolutions.append(ResolutionOption(dimensions: dimensions))
            }
        }
        resolutions.sort { lhs, rhs in
            Int(lhs.dimensions.width) * Int(lhs.dimensions.height) < Int(rhs.dimensions.width) * Int(rhs.dimensions.height)
        }

        let defaultResolution = resolutions.last
        let defaultISO = Double(min(max(device.activeFormat.minISO, 100), device.activeFormat.maxISO))
        let defaultShutter = CMTimeGetSeconds(clampedDuration(CMTimeMake(value: 1, timescale: 120), for: device))

        Task { @MainActor in
            self.isRAWCaptureSupported = !self.photoOutput.availableRawPhotoPixelFormatTypes.isEmpty
            self.resolutionOptions = resolutions
            self.selectedResolutionID = defaultResolution?.id ?? ""
            self.iso = defaultISO
            self.shutterSeconds = defaultShutter
            self.lensPosition = 1
            self.sessionStatusTitle = "Manual RAW camera ready"
            self.sessionStatusDetail = "RAW(DNG) capture と camera intrinsics の取得が有効です。"
        }

        if let defaultResolution {
            photoOutput.maxPhotoDimensions = defaultResolution.dimensions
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

    private func intrinsicsArray(from matrix: matrix_float3x3) -> [[Float]] {
        [
            [matrix.columns.0.x, matrix.columns.1.x, matrix.columns.2.x],
            [matrix.columns.0.y, matrix.columns.1.y, matrix.columns.2.y],
            [matrix.columns.0.z, matrix.columns.1.z, matrix.columns.2.z]
        ]
    }

    private func persistCapture(photo: AVCapturePhoto, data: Data) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let baseName = "capture-\(Int(Date().timeIntervalSince1970))"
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
        let jsonURL = directory.appendingPathComponent("\(baseName).json")
        
        savedFilename = "\(baseName).dng"

        let calibrationMatrix = photo.cameraCalibrationData?.intrinsicMatrix ?? latestIntrinsicMatrix
        let referenceDimensions = photo.cameraCalibrationData?.intrinsicMatrixReferenceDimensions ?? latestIntrinsicReferenceDimensions

        let metadata = SavedCaptureMetadata(
            capturedAt: timestamp,
            rawFilename: dngURL.lastPathComponent,
            iso: Float(iso),
            exposureSeconds: shutterSeconds,
            lensPosition: Float(lensPosition),
            photoDimensions: [photo.resolvedSettings.photoDimensions.width, photo.resolvedSettings.photoDimensions.height],
            intrinsicMatrix: calibrationMatrix.map(intrinsicsArray(from:)) ?? [],
            intrinsicReferenceDimensions: referenceDimensions.map { [Double($0.width), Double($0.height)] }
        )

        fileWriteQueue.async { [weak self] in
            guard let self else { return }

            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: dngURL, options: [.atomic])
                let jsonData = try JSONEncoder.prettyPrinted.encode(metadata)
                try jsonData.write(to: jsonURL, options: [.atomic])

                Task { @MainActor in
                    self.lastCaptureSummary = "DNG と JSON を保存しました。"
                    self.lastSavedPath = dngURL.path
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
        if let matrixData = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? Data,
           matrixData.count >= MemoryLayout<matrix_float3x3>.size {
            let matrix: matrix_float3x3 = matrixData.withUnsafeBytes { rawBuffer in
                rawBuffer.load(as: matrix_float3x3.self)
            }
            let dimensions: CMVideoDimensions? = if let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) {
                CMVideoFormatDescriptionGetDimensions(formatDescription)
            } else {
                nil
            }

            Task { @MainActor in
                self.latestIntrinsicMatrix = matrix
                if let dimensions {
                    self.latestIntrinsicReferenceDimensions = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
                    self.intrinsicsLabel = "\(dimensions.width)x\(dimensions.height) | fx \(String(format: "%.1f", matrix.columns.0.x)) fy \(String(format: "%.1f", matrix.columns.1.y))"
                } else {
                    self.intrinsicsLabel = "intrinsics updated"
                }
            }
        }
    }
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

private extension JSONEncoder {
    static var prettyPrinted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}
