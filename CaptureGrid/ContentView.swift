//
//  ContentView.swift
//  CaptureGrid
//
//  Created by Apple on 2026/04/21.
//

import SwiftUI
import Foundation
import ZIPFoundation

struct ContentView: View {
    @StateObject private var viewModel = ManualRAWCameraViewModel()
    @State private var isShowingShareSheet = false
    @State private var exportURL: URL?
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    previewSection
                    statusSection
                    resolutionSection
                    exposureSection
                    focusSection
                    captureSection
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("CaptureGrid")
        }
        .task {
            await viewModel.handleViewAppeared()
        }
        .sheet(isPresented: $isShowingShareSheet) {
            if let exportURL {
                ShareSheetView(activityItems: [exportURL])
            }
        }
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("RAW Preview")
                .font(.headline)

            CameraPreviewView(session: viewModel.captureSession)
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(viewModel.sessionStatusTitle)
                            .font(.subheadline.weight(.semibold))
                        Text(viewModel.sessionStatusDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.ultraThinMaterial)
                }
        }
    }

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Capture Status")
                .font(.headline)

            LabeledContent("RAW") {
                Text(viewModel.rawSupportLabel)
                    .foregroundStyle(viewModel.isRAWCaptureSupported ? .green : .orange)
            }

            LabeledContent("Intrinsics") {
                Text(viewModel.intrinsicsLabel)
                    .multilineTextAlignment(.trailing)
            }

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var resolutionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Resolution")
                .font(.headline)

            if viewModel.resolutionOptions.isEmpty {
                Text("RAW対応フォーマットの解像度を取得中です。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Photo Size", selection: $viewModel.selectedResolutionID) {
                    ForEach(viewModel.resolutionOptions) { option in
                        Text(option.label).tag(option.id)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: viewModel.selectedResolutionID) { _, newValue in
                    viewModel.selectResolution(id: newValue)
                }
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var exposureSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Manual Exposure")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("ISO")
                    Spacer()
                    Text(viewModel.isoLabel)
                        .foregroundStyle(.secondary)
                }

                Slider(value: $viewModel.iso, in: viewModel.isoRange)
                    .onChange(of: viewModel.iso) { _, value in
                        viewModel.updateISO(value)
                    }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Shutter")
                    Spacer()
                    Text(viewModel.shutterLabel)
                        .foregroundStyle(.secondary)
                }

                Slider(value: $viewModel.shutterSeconds, in: viewModel.shutterRange)
                    .onChange(of: viewModel.shutterSeconds) { _, value in
                        viewModel.updateShutterSeconds(value)
                    }
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var focusSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Focus Lock")
                    .font(.headline)
                Spacer()
                Button("Furthest") {
                    viewModel.lockFocusToFurthestDistance()
                }
                .buttonStyle(.bordered)
            }

            HStack {
                Text("Lens")
                Spacer()
                Text(viewModel.focusLabel)
                    .foregroundStyle(.secondary)
            }

            Slider(value: $viewModel.lensPosition, in: 0...1)
                .onChange(of: viewModel.lensPosition) { _, value in
                    viewModel.updateLensPosition(value)
                }

            Text("AVFoundationでは `1.0` が最遠ですが、厳密な無限遠ではありません。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var captureSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button {
                viewModel.captureRAWPhoto()
            } label: {
                HStack {
                    Spacer()
                    Text(viewModel.isCapturing ? "Capturing..." : "Capture DNG")
                        .fontWeight(.semibold)
                    Spacer()
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!viewModel.canCaptureRAW)
            
            Button {
                do {
                    let zipURL = try makeZip(from: viewModel.savedCaptureURLs)
                    exportURL = zipURL
                    isShowingShareSheet = true
                } catch {
                    viewModel.errorMessage = error.localizedDescription
                }
            } label: {
                HStack {
                    Spacer()
                    Text("Export DNG")
                        .fontWeight(.semibold)
                    Spacer()
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.lastCaptureSummary == nil)

            if let summary = viewModel.lastCaptureSummary {
                Text(summary)
                    .font(.footnote)
            }

            if let path = viewModel.lastSavedPath {
                Text(path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

enum ExportZipError: LocalizedError {
    case emptyInput
    case cannotCreateArchive

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "ZIP化する画像がありません。"
        case .cannotCreateArchive:
            return "ZIPファイルを作成できませんでした。"
        }
    }
}

func makeZip(from urls: [URL]) throws -> URL {
    guard !urls.isEmpty else {
        throw ExportZipError.emptyInput
    }

    let fileManager = FileManager.default
    let zipURL = fileManager.temporaryDirectory
        .appendingPathComponent("CaptureGrid-\(UUID().uuidString).zip")

    if fileManager.fileExists(atPath: zipURL.path) {
        try fileManager.removeItem(at: zipURL)
    }

    guard let archive = Archive(url: zipURL, accessMode: .create) else {
        throw ExportZipError.cannotCreateArchive
    }

    for url in urls {
        let entryName = url.lastPathComponent
        try archive.addEntry(
            with: entryName,
            relativeTo: url.deletingLastPathComponent()
        )
    }

    return zipURL
}
