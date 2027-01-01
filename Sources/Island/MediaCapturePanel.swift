import AppKit
import Combine
import SwiftUI
import Engine

struct MediaCapturePanel: View {
    @ObservedObject var m: Model
    let device: Device
    @Environment(\.dismiss) private var dismiss

    @State private var bitRate = 8
    @State private var timeLimit = 180
    @State private var onlyCurrentDevice = true
    @State private var items = [CapturedMedia]()
    @State private var selectedPath: String?
    @State private var now = Date()

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var online: Bool { m.ready.contains(device) && !device.conflict }
    private var activeSession: RecordingSession? { m.recordings[device.name] }
    private var isStopping: Bool { m.recordingStopping.contains(device.name) }
    private var isCapturing: Bool { m.capturingMedia.contains(device.name) }
    private var currentDir: URL { m.effectiveMediaDirectoryURL }
    private var selectedMedia: CapturedMedia? {
        items.first { $0.url.path == selectedPath } ?? items.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            directoryBar
            captureControls
            Divider()
            contentArea
            Divider()
            footer
        }
        .padding(22)
        .frame(width: 780, height: 560)
        .onAppear { reloadFiles() }
        .onChange(of: onlyCurrentDevice) { _, _ in reloadFiles() }
        .onChange(of: m.library.mediaDirectory) { _, _ in reloadFiles() }
        .onChange(of: m.capturingMedia) { _, _ in reloadFiles() }
        .onReceive(ticker) { tick in
            now = tick
            if let session = activeSession, !session.isRunning, !isStopping, online {
                m.stopDeviceRecording(on: device) { _ in reloadFiles() }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "camera.aperture").font(.title2).foregroundStyle(.teal)
            Text("截图与录屏").font(.title2.bold())
            Text(m.playerLabel(device)).foregroundStyle(.secondary).lineLimit(1)
            if let session = activeSession {
                HStack(spacing: 5) {
                    Circle().fill(.red).frame(width: 8, height: 8)
                    Text("录制中 " + elapsedText(since: session.startedAt) + " / " + durationLabel(session.options.timeLimitSeconds))
                        .font(.caption.monospacedDigit().weight(.semibold))
                }
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(.red.opacity(0.14), in: Capsule())
                .foregroundStyle(.red)
            }
            Spacer()
            Toggle("仅看当前实例", isOn: $onlyCurrentDevice).toggleStyle(.checkbox)
        }
    }

    private var directoryBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder").foregroundStyle(.secondary)
            Text("保存目录：").font(.callout).foregroundStyle(.secondary)
            Text(currentDir.path)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(currentDir.path)
            Spacer()
            Button("选择目录…") {
                m.chooseMediaDirectory()
                reloadFiles()
            }
            if m.library.mediaDirectory != nil {
                Button("恢复默认") {
                    m.resetMediaDirectory()
                    reloadFiles()
                }
            }
            Button("在访达中打开") { m.openMediaDirectory() }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
    }

    private var captureControls: some View {
        HStack(spacing: 10) {
            Button("一键截图", systemImage: "camera.fill") {
                m.captureScreenshot(on: device) { saved in
                    reloadFiles(selecting: saved.url.path)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!online || isCapturing)

            Button("截图并复制", systemImage: "doc.on.clipboard") {
                m.captureScreenshot(on: device, copyToClipboard: true) { saved in
                    reloadFiles(selecting: saved.url.path)
                }
            }
            .disabled(!online || isCapturing)

            Divider().frame(height: 22)

            Picker("码率", selection: $bitRate) {
                Text("4 Mbps · 轻量").tag(4)
                Text("8 Mbps · 标准").tag(8)
                Text("16 Mbps · 高清").tag(16)
            }
            .frame(width: 158)
            .disabled(activeSession != nil || isStopping)

            Picker("上限", selection: $timeLimit) {
                Text("上限 1 分钟").tag(60)
                Text("上限 3 分钟").tag(180)
                Text("上限 10 分钟").tag(600)
            }
            .frame(width: 148)
            .disabled(activeSession != nil || isStopping)

            Spacer()

            if activeSession != nil {
                Button(isStopping ? "正在导出视频…" : "停止并导出", systemImage: "stop.circle.fill") {
                    m.stopDeviceRecording(on: device) { saved in
                        reloadFiles(selecting: saved.url.path)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(isStopping || !online)
            } else {
                Button("开始录屏", systemImage: "record.circle") {
                    let opts = RecordingOptions(bitRateMbps: bitRate, timeLimitSeconds: timeLimit)
                    m.startDeviceRecording(on: device, options: opts)
                }
                .disabled(!online || isCapturing)
            }
        }
    }

    private var contentArea: some View {
        HStack(spacing: 16) {
            previewPane
                .frame(width: 320)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(onlyCurrentDevice ? "本实例媒体记录 (\(items.count))" : "目录内全部实例记录 (\(items.count))")
                        .font(.headline)
                    Spacer()
                    Button("刷新列表", systemImage: "arrow.clockwise") { reloadFiles() }
                        .buttonStyle(.link).font(.caption)
                }
                if items.isEmpty {
                    ContentUnavailableView(
                        "暂无截图或录屏",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("截图会直接存为 PNG，录屏停止后自动导出为 MP4。")
                    ).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(items, selection: $selectedPath) { item in
                        mediaRow(item).tag(item.url.path)
                    }
                    .listStyle(.bordered)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder private var previewPane: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08))
            if let item = selectedMedia {
                VStack(spacing: 10) {
                    if item.kind == .screenshot, let image = NSImage(contentsOf: item.url) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .padding(10)
                    } else {
                        Spacer()
                        Image(systemName: "film.stack")
                            .font(.system(size: 46))
                            .foregroundStyle(.teal)
                        Text(item.url.lastPathComponent)
                            .font(.callout.weight(.medium))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, 14)
                        Text(DiskFormatting.bytes(item.bytes))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button("使用系统播放器打开", systemImage: "play.fill") {
                            NSWorkspace.shared.open(item.url)
                        }.buttonStyle(.borderedProminent)
                        Spacer()
                    }
                    HStack(spacing: 10) {
                        Button("打开") { NSWorkspace.shared.open(item.url) }
                        Button("访达定位") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                        if item.kind == .screenshot {
                            Button("复制图片") { copyImage(at: item.url) }
                        }
                        Button(role: .destructive) { trash(item) } label: {
                            Image(systemName: "trash")
                        }.help("移到废纸篓")
                    }
                    .controlSize(.small)
                    .padding(.bottom, 10)
                }
            } else {
                Text("选择右侧文件可预览或快速打开")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func mediaRow(_ item: CapturedMedia) -> some View {
        HStack(spacing: 9) {
            Image(systemName: item.kind == .screenshot ? "photo" : "video.fill")
                .foregroundStyle(item.kind == .screenshot ? Color.teal : .orange)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.url.lastPathComponent)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !onlyCurrentDevice {
                        Text(m.library.players[item.deviceName]?.badge ?? item.deviceName)
                            .font(.caption2)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.teal.opacity(0.14), in: Capsule())
                    }
                }
                HStack(spacing: 8) {
                    Text(item.kind.rawValue)
                    Text(DiskFormatting.bytes(item.bytes))
                    Text(item.createdAt, style: .date)
                    Text(item.createdAt, style: .time)
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "magnifyingglass.circle")
            }
            .buttonStyle(.borderless)
            .help("在访达中定位")
        }
        .padding(.vertical, 3)
    }

    private var footer: some View {
        HStack {
            if isCapturing || isStopping {
                ProgressView().controlSize(.small)
            }
            Text("多台实例可同时独立录屏与截图。关闭此窗口不会中断正在进行的录屏。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }

    private func reloadFiles(selecting path: String? = nil) {
        let dir = currentDir
        let filterName = onlyCurrentDevice ? device.name : nil
        let found = MediaCapture.listFiles(in: dir, forDevice: filterName)
        items = found
        if let path {
            selectedPath = path
        } else if let selectedPath, found.contains(where: { $0.url.path == selectedPath }) {
            // Keep existing selection.
        } else {
            selectedPath = found.first?.url.path
        }
    }

    private func copyImage(at url: URL) {
        guard let image = NSImage(contentsOf: url) else {
            m.error = "无法读取图片文件。"
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([image])
        m.message = "已复制截图到 Mac 剪贴板"
    }

    private func trash(_ item: CapturedMedia) {
        do {
            try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
            m.message = "已移到废纸篓 · " + item.url.lastPathComponent
            reloadFiles()
        } catch {
            m.error = "删除文件失败：" + error.localizedDescription
        }
    }

    private func elapsedText(since start: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func durationLabel(_ sec: Int) -> String {
        String(format: "%02d:%02d", sec / 60, sec % 60)
    }
}
