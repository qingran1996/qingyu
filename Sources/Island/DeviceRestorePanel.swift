import SwiftUI
import UniformTypeIdentifiers
import Engine

struct DeviceRestorePanel: View {
    @ObservedObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var preview: RestorePreview?
    @State private var name = ""
    @State private var filename = ""
    @State private var failure: String?
    @State private var checking = false
    @State private var restoring = false

    private var nameIssue: String? {
        do { try preview?.checkName(name, library: m.library); return nil }
        catch { return error.localizedDescription }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("导入设备备份", systemImage: "archivebox").font(.title2.bold())
            Text("仅打开可信来源的 .islandbackup 文件。导入会创建独立设备，保留原设备。")
                .foregroundStyle(.secondary)
            HStack {
                Button("选择备份…", action: choose).disabled(checking || restoring)
                Text(filename).lineLimit(1).truncationMode(.middle)
            }
            if let preview {
                let info = preview.manifest
                GroupBox {
                    VStack(spacing: 8) {
                        LabeledContent("原设备", value: info.deviceName)
                        LabeledContent("备份时间", value: info.createdAt.formatted())
                        LabeledContent("系统镜像", value: info.imageDependency.displayLabel)
                        LabeledContent("归档内容", value: "\(info.files.count) 个文件 · \(info.snapshots.count) 个快照")
                        LabeledContent("预计所需 / 可用", value: DiskFormatting.bytes(preview.requiredBytes) + " / " + DiskFormatting.bytes(preview.availableBytes))
                    }.padding(8)
                }
                TextField("新设备名称", text: $name).disabled(restoring)
                if let nameIssue { Text(nameIssue).foregroundStyle(.orange) }
            }
            if checking || restoring {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(checking ? "正在检查备份、SDK 与可用空间…" : m.message).lineLimit(2)
                }
            }
            if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
            Divider()
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(restoring)
                Button("导入为新设备") {
                    guard let preview else { return }
                    restoring = true
                    failure = nil
                    Task {
                        defer { restoring = false }
                        do {
                            try await m.restoreDevice(preview, as: name)
                            dismiss()
                            await m.refresh()
                        } catch { failure = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(preview == nil || nameIssue != nil || restoring || m.busy)
            }
        }.padding(24).frame(width: 540).interactiveDismissDisabled(restoring)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: DeviceBackupManifest.archiveExtension) ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        filename = url.lastPathComponent
        preview = nil
        failure = nil
        checking = true
        let engine = m.sdk
        Task {
            defer { checking = false }
            do {
                let result = try await Task.detached { try engine.previewRestore(at: url) }.value
                preview = result
                name = result.manifest.deviceName
                if nameIssue != nil { name = String(name.prefix(41)) + "_import" }
            } catch { failure = error.localizedDescription }
        }
    }
}
