//
//  ContentView.swift
//  CaptureGrid
//
//  Created by Apple on 2026/04/21.
//

import Foundation
import CoreMedia
import SwiftUI
import ZIPFoundation

struct ContentView: View {
    @StateObject private var viewModel = ManualRAWCameraViewModel()
    @State private var isShowingShareSheet = false
    @State private var exportURL: URL?
    @State private var isGridVisible = false
    @State private var isStatusPanelVisible = false
    @State private var isCorrectionLocked = true
    @State private var isSetPanelVisible = false

    var body: some View {
        NavigationStack {
            ZStack {
                previewSection
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    Spacer()

                    if !isSetPanelVisible && isStatusPanelVisible {
                        InfoPanelView(
                            viewModel: viewModel,
                            onExportTapped: {
                                do {
                                    let zipURL = try makeZip(from: viewModel.savedCaptureURLs)
                                    exportURL = zipURL
                                    isShowingShareSheet = true
                                } catch {
                                    viewModel.errorMessage = error.localizedDescription
                                }
                            })
                            .padding(.horizontal, 16)
                            .padding(.bottom, 14)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    BottomControlView(viewModel: viewModel)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
            .background(.black)
            .toolbar(.hidden, for: .navigationBar)
            // Keep the top HUD below the notch / Dynamic Island by attaching it to the top safe area.
            .safeAreaInset(edge: .top) {
                VStack(spacing: 18) {
                    topBar
                    
                    GeometryReader { proxy in
                        let outerPadding: CGFloat = 16
                        let spacing: CGFloat = 12
                        let sideBarWidth: CGFloat = 56
                        let panelWidth = proxy.size.width - (outerPadding * 2) - sideBarWidth - spacing

                        ZStack(alignment: .top) {
                            HStack {
                                Spacer()
                                SideBarView(
                                    isGridVisible: isGridVisible,
                                    isStatusPanelVisible: isStatusPanelVisible,
                                    isCorrectionLocked: isCorrectionLocked,
                                    isSetPanelVisible: isSetPanelVisible,
                                    onGridTapped: {
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                            isGridVisible.toggle()
                                        }
                                    },
                                    onInfoTapped: {
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                            let nextIsStatusPanelVisible = !isStatusPanelVisible
                                            isStatusPanelVisible = nextIsStatusPanelVisible
                                            if nextIsStatusPanelVisible {
                                                isSetPanelVisible = false
                                            }
                                        }
                                    },
                                    onLockTapped: {
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                            isCorrectionLocked.toggle()
                                            viewModel.setCorrectionLockEnabled(isCorrectionLocked)
                                        }
                                    },
                                    onSetTapped: {
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                            let nextIsSetPanelVisible = !isSetPanelVisible
                                            isSetPanelVisible = nextIsSetPanelVisible
                                            if nextIsSetPanelVisible {
                                                isStatusPanelVisible = false
                                            }
                                        }
                                    }
                                )
                                .frame(width: sideBarWidth)
                            }
                            .padding(.horizontal, outerPadding)

                            if isSetPanelVisible {
                                SetPanelView(viewModel: viewModel)
                                    .frame(width: max(panelWidth, 220))
                                    .padding(.leading, outerPadding)
                                    .padding(.trailing, outerPadding + sideBarWidth + spacing)
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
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
        ZStack {
            CameraPreviewView(session: viewModel.captureSession)
                .ignoresSafeArea()
                .overlay {
                    LinearGradient(
                        colors: [Color.black.opacity(0.55), .clear, Color.black.opacity(0.65)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            VStack {
                Spacer()

                if isGridVisible {
                    RuleOfThirdsGridView()
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var topBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(viewModel.selectedResolutionLabel) (RAW)")
                    .font(.system(.footnote, design: .monospaced, weight: .semibold))
                    .foregroundStyle(.green)

                Text(viewModel.selectedFormatLabel)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(2)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 6) {
                Text(viewModel.sessionStatusTitle)
                    .font(.caption.weight(.semibold))
                Text(viewModel.sessionStatusDetail)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(.white.opacity(0.08), lineWidth: 1)
        }
        .foregroundStyle(.white)
    }
    
    struct RuleOfThirdsGridView: View {
        var body: some View {
            GeometryReader { proxy in
                let width = proxy.size.width
                let height = proxy.size.height

                Path { path in
                    path.move(to: CGPoint(x: width / 3, y: 0))
                    path.addLine(to: CGPoint(x: width / 3, y: height))

                    path.move(to: CGPoint(x: width * 2 / 3, y: 0))
                    path.addLine(to: CGPoint(x: width * 2 / 3, y: height))

                    path.move(to: CGPoint(x: 0, y: height / 3))
                    path.addLine(to: CGPoint(x: width, y: height / 3))

                    path.move(to: CGPoint(x: 0, y: height * 2 / 3))
                    path.addLine(to: CGPoint(x: width, y: height * 2 / 3))
                }
                .stroke(.white.opacity(0.45), lineWidth: 1)
            }
        }
    }
}

private struct IntervalShutterButton: View {
    let isRunning: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(.white, lineWidth: 6)
                    .frame(width: 88, height: 88)

                RoundedRectangle(cornerRadius: isRunning ? 10 : 29, style: .continuous)
                    .fill(.red)
                    .frame(
                        width: isRunning ? 34 : 58,
                        height: isRunning ? 34 : 58
                    )
            }
            .frame(width: 96, height: 96)
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: isRunning)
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

    let archive: Archive
    do {
        archive = try Archive(url: zipURL, accessMode: .create)
    } catch {
        throw ExportZipError.cannotCreateArchive
    }

    for url in urls {
        try archive.addEntry(
            with: url.lastPathComponent,
            relativeTo: url.deletingLastPathComponent()
        )
    }

    return zipURL
}

private struct SideBarView: View {
    let isGridVisible: Bool
    let isStatusPanelVisible: Bool
    let isCorrectionLocked: Bool
    let isSetPanelVisible: Bool
    
    let onGridTapped: () -> Void
    let onInfoTapped: () -> Void
    let onLockTapped: () -> Void
    let onSetTapped: () -> Void
    
    var body: some View {
        VStack(spacing: 14) {
            sideButton(
                title: "GRID",
                systemImage: "square.grid.3x3",
                isActive: isGridVisible
            ) {
                onGridTapped()
            }
            sideButton(
                title: "INFO",
                systemImage: isStatusPanelVisible ? "info.circle.fill" : "info.circle",
                isActive: isStatusPanelVisible
            ) {
                onInfoTapped()
            }
            sideButton(
                title: "LOCK",
                systemImage: "lock",
                isActive: isCorrectionLocked,
                statusText: isCorrectionLocked ? "LOCKED" : "AUTO"
            ) {
                onLockTapped()
            }
            sideButton(
                title: "SET",
                systemImage: "slider.horizontal.3",
                isActive: isSetPanelVisible
            ) {
                onSetTapped()
            }
        }
    }
    
    private func sideButton(
        title: String,
        systemImage: String,
        isActive: Bool = false,
        statusText: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.headline)
                
                Text(title)
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.5)
                
                if let statusText {
                    Text(statusText)
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .foregroundStyle(isActive ? Color.accentColor : .white)
            .frame(width: 56, height: 56)
            .background(Color.black.opacity(0.52))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isActive ? Color.accentColor : .white.opacity(0.12), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct InfoPanelView: View {
    @ObservedObject var viewModel: ManualRAWCameraViewModel
    let onExportTapped: () -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Capture Status")
                        .font(.headline)
                    Text(viewModel.rawSupportLabel)
                        .font(.caption)
                        .foregroundStyle(viewModel.isRAWCaptureSupported ? .green : .orange)
                }

                Spacer()

                Button("Furthest") {
                    viewModel.lockFocusToFurthestDistance()
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .disabled(!viewModel.isCorrectionLockEnabled)
            }

            LabeledContent("Intrinsics") {
                Text(viewModel.intrinsicsLabel)
                    .font(.caption)
                    .multilineTextAlignment(.trailing)
            }

            LabeledContent("Saved") {
                Text("\(viewModel.savedCaptureURLs.count) captures")
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Focus Mode") {
                Text(viewModel.focusModeLabel)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Lens Position")
                    Spacer()
                    Text(viewModel.focusLabel)
                        .foregroundStyle(.secondary)
                }

                Slider(value: $viewModel.lensPosition, in: 0...1)
                    .tint(.white)
                    .onChange(of: viewModel.lensPosition) { _, value in
                        viewModel.updateLensPosition(value)
                    }
                    .disabled(!viewModel.isCorrectionLockEnabled)
            }
            Button {
                onExportTapped()
            } label: {
                HStack {
                    Image(systemName: "archivebox")
                    Text("ZIP EXPORT")
                        .fontWeight(.semibold)
                    Spacer()
                    Text("\(viewModel.savedCaptureURLs.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.savedCaptureURLs.isEmpty)

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(.white.opacity(0.08), lineWidth: 1)
        }
        .foregroundStyle(.white)
    }
}

private struct SetPanelView: View {
    @ObservedObject var viewModel: ManualRAWCameraViewModel
    
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("SET")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            controlBlock(title: "ISO", value: viewModel.isoLabel) {
                Slider(value: $viewModel.iso, in: viewModel.isoRange)
                    .tint(.accentColor)
                    .onChange(of: viewModel.iso) { _, value in
                        viewModel.updateISO(value)
                    }
                    .disabled(!viewModel.isCorrectionLockEnabled)
            }

            controlBlock(title: "SHUTTER SPEED", value: viewModel.shutterLabel) {
                Slider(value: $viewModel.shutterSeconds, in: viewModel.shutterRange)
                    .tint(.accentColor)
                    .onChange(of: viewModel.shutterSeconds) { _, value in
                        viewModel.updateShutterSeconds(value)
                    }
                    .disabled(!viewModel.isCorrectionLockEnabled)
            }
            
            controlBlock(
                title: "INTERVAL",
                value: "\(String(format: "%.1f", viewModel.intervalSeconds))s"
            ) {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        presetButton(0.5)
                        presetButton(1.0)
                        presetButton(2.0)
                    }

                    HStack(spacing: 8) {
                        presetButton(3.0)
                        presetButton(5.0)
                        presetButton(10.0)
                    }
                }
            }
            
            controlBlock(title: "ACTIVE FORMAT", value: formatValueLabel) {
                Picker("Active Format", selection: $viewModel.selectedFormatID) {
                    ForEach(viewModel.formatOptions) { option in
                        Text(option.label)
                            .tag(option.id)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: viewModel.selectedFormatID) { _, newValue in
                    viewModel.selectFormat(id: newValue)
                }
            }

            controlBlock(title: "RESOLUTION", value: viewModel.selectedResolutionLabel) {
                Picker("Resolution", selection: $viewModel.selectedResolutionID) {
                    ForEach(viewModel.resolutionOptions) { option in
                        Text(option.label)
                            .tag(option.id)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: viewModel.selectedResolutionID) { _, newValue in
                    viewModel.selectResolution(id: newValue)
                }
            }
        }
        .padding(18)
        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(.white.opacity(0.08), lineWidth: 1)
        }
        .foregroundStyle(.white)
    }
    
    private func controlBlock<Content: View>(
        title: String,
        value: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(value)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
            }

            content()
        }
    }
    
    private func presetButton(_ seconds: Double) -> some View {
        Button {
            viewModel.intervalSeconds = seconds
        } label: {
            Text("\(String(format: "%.1f", seconds))s")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    viewModel.intervalSeconds == seconds
                    ? Color.accentColor
                    : Color.white.opacity(0.08)
                )
                .foregroundStyle(viewModel.intervalSeconds == seconds ? .white : .white.opacity(0.88))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
    
    private var formatValueLabel: String {
        guard let selected = viewModel.formatOptions.first(where: { $0.id == viewModel.selectedFormatID }) else {
            return "No active format"
        }
        return "\(selected.videoDimensions.width)x\(selected.videoDimensions.height)"
    }
}

private struct BottomControlView: View {
    @ObservedObject var viewModel: ManualRAWCameraViewModel
    
    var body: some View {
        VStack {
            HStack {
                Spacer()

                IntervalShutterButton(isRunning: viewModel.intervalState == .running) {
                    switch viewModel.intervalState {
                    case .idle, .paused:
                        viewModel.startIntervalCapture()
                    case .running:
                        viewModel.pauseIntervalCapture()
                    }
                }

                Spacer()
            }
            
            HStack {
                Text("INTERVAL  \(String(format: "%.1f", viewModel.intervalSeconds))s")
            }
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(.white.opacity(0.08), lineWidth: 1)
            }
            .foregroundStyle(.white)
        }
    }
}

#Preview {
    ContentView()
}
