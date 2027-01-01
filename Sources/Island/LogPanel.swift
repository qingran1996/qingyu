import SwiftUI
import Engine
import UniformTypeIdentifiers

struct LogPanel: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(InstanceLogs.daysKey) private var days = 30
    @AppStorage(InstanceLogs.sizeKey) private var size = 256
    @State private var records = [InstanceLog]()
    @State private var selected: String
    @State private var working = false
    @State private var status = ""
    let devices: [String]

    @MainActor init(_ model: Model) {
        devices = model.devices.map(\.name)
        _selected = State(initialValue: model.selection ?? "")
    }

    private var names: [String] { Set(devices + records.map(\.device)).sorted() }
    private var filtered: [InstanceLog] { records.filter { $0.device == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("运行日志与诊断").font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            HStack {
                Picker("实例", selection: $selected) {
                    if names.isEmpty { Text("暂无实例").tag("") }
                    ForEach(names, id: \.self) { Text($0).tag($0) }
                }.frame(width: 240)
                Button("刷新", systemImage: "arrow.clockwise") { reload() }
                Spacer()
                Button("导出诊断包…", systemImage: "square.and.arrow.up") { export() }
                    .disabled(filtered.isEmpty)
            }
            List(filtered) { log in
                HStack {
                    Image(systemName: log.active ? "waveform" : "doc.text").foregroundStyle(.secondary)
                    Text(log.modified.formatted(date: .numeric, time: .standard)).monospacedDigit()
                    Spacer()
                    Text(log.active ? "运行中" : log.exitSummary ?? "无退出记录").foregroundStyle(.secondary)
                    Text(ByteCountFormatter.string(fromByteCount: log.bytes, countStyle: .file))
                        .frame(width: 90, alignment: .trailing)
                    Button("查看") { NSWorkspace.shared.open(log.url) }.buttonStyle(.borderless)
                    Button("定位") { NSWorkspace.shared.activateFileViewerSelecting([log.url]) }.buttonStyle(.borderless)
                }.padding(.vertical, 3)
            }
            .overlay { if filtered.isEmpty { Text("暂无运行日志").foregroundStyle(.secondary) } }
            Text("诊断包包含实例名、版本、最近 5 次运行的状态和事件摘要，不包含原始日志。")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("全部实例").bold()
                Text(ByteCountFormatter.string(fromByteCount: records.reduce(0) { $0 + $1.bytes }, countStyle: .file))
                Spacer()
                Picker("保留", selection: $days) {
                    ForEach(InstanceLogs.days, id: \.self) { Text("\($0) 天").tag($0) }
                }.fixedSize()
                Picker("总量", selection: $size) {
                    ForEach(InstanceLogs.sizes, id: \.self) { Text("\($0) MiB").tag($0) }
                }.fixedSize()
                Button("按规则清理") { reload(clean: true) }
            }
            Text("启动及每天自动清理过期日志，超限时优先清理最旧记录。运行中日志和快照副本始终保留。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("查看快照保护副本", systemImage: "folder") {
                    let url = InstanceLogs.snapshotRoot
                    if !FileManager.default.fileExists(atPath: url.path) { status = "当前没有快照保护副本" }
                    else { NSWorkspace.shared.open(url) }
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Text(status).foregroundStyle(.secondary).lineLimit(2).help(status)
            }
        }
        .disabled(working).padding(22).frame(width: 730, height: 510)
        .onAppear { reload() }
    }

    private func reload(clean: Bool = false) {
        working = true
        Task {
            defer { working = false }
            do {
                let (items, count) = try await Task.detached {
                    let logs = InstanceLogs.standard
                    let deleted = clean ? try logs.maintain() : 0
                    return (try logs.entries(), deleted)
                }.value
                records = items
                if !names.contains(selected) { selected = names.first ?? "" }
                status = clean ? "已清理 \(count) 份日志" : ""
            } catch { status = error.localizedDescription }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "青屿-\(selected)-诊断.zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let device = selected
        working = true
        Task {
            defer { working = false }
            do {
                try await Task.detached { try InstanceLogs.standard.export(device: device, to: url) }.value
                status = "已导出诊断包"
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { status = error.localizedDescription }
        }
    }
}
