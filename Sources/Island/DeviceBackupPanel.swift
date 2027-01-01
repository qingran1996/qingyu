import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Engine

struct DeviceBackupPanel: View {
    enum Mode: String, CaseIterable {
        case create = "创建完整备份"
        case verify = "核验备份归档"
    }

    @ObservedObject var m: Model
    let device: Device?
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode
    @State private var readiness: DeviceBackupReadiness?
    @State private var readinessError: String?
    @State private var lastCreatedReport: DeviceBackupVerificationReport?

    @State private var verifying = false
    @State private var verifyProgress = ""
    @State private var verifiedReport: DeviceBackupVerificationReport?
    @State private var verifyError: String?

    init(m: Model, device: Device?) {
        self.m = m
        self.device = device
        _mode = State(initialValue: device == nil ? .verify : .create)
    }

    private static let fileDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    private static let displayDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private static var archiveContentType: UTType {
        UTType(filenameExtension: DeviceBackupManifest.archiveExtension) ?? .data
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if mode == .create, let device {
                createBody(for: device)
                    .frame(height: 465)
            } else {
                verifyBody
                    .frame(height: 465)
            }
            Divider()
            footer
        }
        .frame(width: 840)
        .onAppear { reloadReadiness() }
        .onChange(of: m.busy) { _, busy in
            if !busy { reloadReadiness() }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "archivebox.fill")
                .font(.title2)
                .foregroundStyle(.teal)
                .frame(width: 38, height: 38)
                .background(.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("关机设备完整备份").font(.title2.bold())
                    if let device {
                        Text(m.playerLabel(device))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("归档格式 .\(DeviceBackupManifest.archiveExtension)（v\(DeviceBackupManifest.currentSchemaVersion)） · 打包虚拟磁盘、快照、设备配置与镜像依赖并生成 SHA-256 清单")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if device != nil {
                Picker("模式", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 220)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    private func createBody(for target: Device) -> some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let readiness {
                        GroupBox("实例存储与依赖摘要") {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 18) {
                                    statItem("配置容量", "\(readiness.configuredStorageGB) GB")
                                    statItem("实际磁盘占用", DiskFormatting.bytes(readiness.totalAllocatedBytes))
                                    statItem("逻辑总容量", DiskFormatting.bytes(readiness.totalLogicalBytes))
                                    statItem("快照数量", "\(readiness.snapshots.count) 个")
                                }
                                Divider()
                                LabeledContent("系统镜像依赖", value: readiness.imageDependency.displayLabel)
                                    .font(.caption)
                                LabeledContent("数据加密状态", value: readiness.encryptedFBE ? "FBE 文件级加密（含密钥盘）" : (readiness.isBlank ? "尚未初始化" : "标准未加密分区"))
                                    .font(.caption)
                                LabeledContent("待归档文件数", value: "\(readiness.fileCount) 个文件")
                                    .font(.caption)
                            }
                            .padding(6)
                        }

                        GroupBox("备份前安全预检") {
                            let checks = readiness.preflight()
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(checks) { item in
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: item.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                            .foregroundStyle(item.passed ? Color.teal : .orange)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title).font(.callout.weight(.medium))
                                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                        }
                    } else if let readinessError {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("无法读取设备存储状态", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(readinessError).font(.caption).foregroundStyle(.secondary)
                            Button("重试") { reloadReadiness() }
                        }
                        .padding()
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在扫描设备磁盘、快照与配置依赖…").foregroundStyle(.secondary)
                        }
                        .padding()
                    }
                }
                .padding(18)
            }
            .frame(width: 470)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                Text("归档内容与校验机制").font(.headline)
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("• 虚拟磁盘与密钥：包含 userdata 数据盘、FBE 加密元数据盘、SD 卡与 qcow2 叠层（自动保留稀疏空洞，不膨胀体积）。")
                        Text("• 快照现场：完整保留默认快速启动与全部命名快照目录及内部快照标签。")
                        Text("• 配置与依赖：记录 AVD 硬件配置、青屿单实例参数、快捷键触点映射、收藏应用及 Android 系统镜像依赖 ID。")
                        Text("• 原子自检落盘：生成归档包后先执行 100% 文件列表与分块 SHA-256 摘要复核，通过后才输出目标文件。")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(6)
                }

                if let report = lastCreatedReport {
                    verifiedCard(report, title: "已完成备份并通过完整性自检")
                }

                Spacer()
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.03))
        }
    }

    private var verifyBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button("选择备份归档文件…", systemImage: "doc.badge.gearshape") {
                    chooseArchiveToVerify()
                }
                .disabled(verifying || m.busy)
                if verifying {
                    ProgressView().controlSize(.small)
                    Text(verifyProgress.isEmpty ? "正在核验归档清单与 SHA-256 摘要…" : verifyProgress)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            if let verifyError {
                VStack(alignment: .leading, spacing: 6) {
                    Label("归档校验未通过", systemImage: "xmark.octagon.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.red)
                    Text(verifyError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            if let report = verifiedReport {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        verifiedCard(report, title: "归档清单与全部文件 SHA-256 校验通过")
                        manifestFileTable(report.manifest)
                    }
                }
            } else if !verifying && verifyError == nil {
                Spacer()
                ContentUnavailableView(
                    "核验设备备份归档包",
                    systemImage: "checkmark.shield",
                    description: Text("选择 .\(DeviceBackupManifest.archiveExtension) 备份文件，核对归档结构、系统镜像依赖以及每个磁盘与快照文件的 SHA-256 摘要。")
                )
                Spacer()
            }
        }
        .padding(20)
    }

    private func verifiedCard(_ report: DeviceBackupVerificationReport, title: String) -> some View {
        let mf = report.manifest
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: "checkmark.seal.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.teal)
                Spacer()
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([report.archiveURL])
                }
                .controlSize(.small)
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("实例名称：\(mf.deviceName)" + (mf.customTitle.map { "（标题：\($0)）" } ?? ""))
                Text("归档大小：\(DiskFormatting.bytes(report.archiveBytes))  ·  原始实际占用：\(DiskFormatting.bytes(mf.totalAllocatedBytes))  ·  配置容量：\(mf.configuredStorageGB) GB")
                Text("硬件参数：\(mf.profile.summary)  ·  快捷键 \(mf.keyMap.count) 项")
                Text("快照记录：\(mf.snapshots.isEmpty ? "无快照" : mf.snapshots.map(\.name).joined(separator: "、"))")
                HStack(spacing: 6) {
                    Text("镜像依赖：\(mf.imageDependency.displayLabel)")
                    Text(report.localImageInstalled ? "本机已安装" : "本机尚未安装该镜像")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(report.localImageInstalled ? Color.teal : .orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background((report.localImageInstalled ? Color.teal : Color.orange).opacity(0.14), in: Capsule())
                }
                Text("清单时间：\(Self.displayDateFormatter.string(from: mf.createdAt))  ·  已校验 \(report.verifiedFilesCount) 个文件")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.teal.opacity(0.35), lineWidth: 1)
        )
    }

    private func manifestFileTable(_ manifest: DeviceBackupManifest) -> some View {
        GroupBox("可核验文件清单（共 \(manifest.files.count) 项 · 算法 \(manifest.digestAlgorithm)）") {
            VStack(spacing: 6) {
                ForEach(manifest.files) { entry in
                    HStack(spacing: 10) {
                        Text(entry.relativePath)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(entry.category.rawValue)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(DiskFormatting.bytes(entry.allocatedBytes))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(String(entry.sha256.prefix(12)) + "…")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .help("SHA-256: " + entry.sha256)
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(6)
        }
    }

    private var footer: some View {
        HStack {
            if mode == .create, let target = device {
                let passed = readiness.map { $0.preflight().allSatisfy(\.passed) && m.isOff(target) } ?? false
                if m.busy {
                    ProgressView().controlSize(.small)
                    Text(m.message).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(passed ? "预检全部通过，可导出完整归档包" : "请先关闭设备并确保预检项全部通过")
                        .font(.callout)
                        .foregroundStyle(passed ? Color.secondary : Color.orange)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("导出完整备份归档…") {
                    chooseDestinationAndBackup(target)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!passed || m.busy)
            } else {
                Text("通过 SHA-256 清单核验的归档包可用于后续完整恢复与跨机迁移")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 15)
    }

    private func statItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.callout.monospacedDigit().weight(.semibold))
        }
    }

    private func reloadReadiness() {
        guard let target = device else { return }
        let engine = m.sdk
        Task {
            do {
                let info = try await Task.detached {
                    try engine.inspectBackupReadiness(for: target)
                }.value
                readiness = info
                readinessError = nil
            } catch {
                readinessError = error.localizedDescription
            }
        }
    }

    private func chooseDestinationAndBackup(_ target: Device) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.archiveContentType]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(target.name)-完整备份-" + Self.fileDateFormatter.string(from: Date())
            + "." + DeviceBackupManifest.archiveExtension
        panel.prompt = "开始备份"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        m.createFullDeviceBackup(for: target, to: url) { report in
            lastCreatedReport = report
            reloadReadiness()
        }
    }

    private func chooseArchiveToVerify() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.archiveContentType, .gzip]
        panel.allowsOtherFileTypes = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "开始核验"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        verifying = true
        verifyError = nil
        verifiedReport = nil
        verifyProgress = "正在读取归档清单…"
        let engine = m.sdk
        Task {
            do {
                let report = try await Task.detached {
                    try engine.verifyDeviceBackup(at: url) { step in
                        Task { @MainActor in verifyProgress = step }
                    }
                }.value
                verifiedReport = report
                verifyError = nil
            } catch {
                verifiedReport = nil
                verifyError = error.localizedDescription
            }
            verifying = false
            verifyProgress = ""
        }
    }
}
