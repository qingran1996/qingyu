import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Engine

struct ConfigurationTransferPanel: View {
    enum Mode: String, CaseIterable {
        case export = "导出配置"
        case `import` = "导入与冲突预览"
    }

    @ObservedObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .export

    // Export state
    @State private var exportSections = Set(ConfigurationSection.allCases)
    @State private var includeLiveProfiles = true
    @State private var exportNotice: String?

    // Import state
    @State private var loadedURL: URL?
    @State private var loadedArchive: ConfigurationArchive?
    @State private var loadError: String?
    @State private var importSections = Set<ConfigurationSection>()
    @State private var conflictPolicy: ImportConflictPolicy = .skip
    @State private var onlyExistingDevices = true
    @State private var confirmRestart = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private static let fileDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    private var importOptions: ConfigurationImportOptions {
        m.configurationImportOptions(
            sections: importSections,
            conflictPolicy: conflictPolicy,
            onlyExistingDevices: onlyExistingDevices
        )
    }

    private var importPlan: ConfigurationImportPlan? {
        guard let loadedArchive else { return nil }
        return m.library.previewImport(loadedArchive, options: importOptions)
    }

    var body: some View {
        let plan = importPlan
        VStack(spacing: 0) {
            header
            Divider()
            if mode == .export {
                exportBody
                    .frame(height: 430)
            } else {
                importBody(plan)
                    .frame(height: 460)
            }
            Divider()
            footer(plan)
        }
        .frame(width: 860)
        .alert("导入配置并重启需生效的实例？", isPresented: $confirmRestart) {
            Button("取消", role: .cancel) {}
            Button("导入并重启") {
                guard let loadedArchive else { return }
                if m.applyConfigurationImport(loadedArchive, options: importOptions, restart: true) {
                    dismiss()
                }
            }
        } message: {
            let names = plan?.restartRequiredDevices.joined(separator: "、") ?? ""
            Text(names + " 的硬件或启动参数发生变化，将关闭并重新启动以生效；其余设备不受影响。请先保存游戏进度。")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.up.arrow.down.square")
                .font(.title2)
                .foregroundStyle(.teal)
                .frame(width: 38, height: 38)
                .background(.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text("配置导入与导出").font(.title2.bold())
                Text("格式版本 v\(ConfigurationArchive.currentSchemaVersion) · 支持冲突检测预览、非法参数拦截与失败原子回滚")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("模式", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 240)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    private var exportBody: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("选择要导出的配置模块").font(.headline)
                    Spacer()
                    Button("全选") { exportSections = Set(ConfigurationSection.allCases) }
                        .buttonStyle(.link)
                        .font(.caption)
                    Button("清空") { exportSections.removeAll() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(ConfigurationSection.allCases) { section in
                        exportSectionRow(section)
                    }
                }
                if exportSections.contains(.deviceProfiles) {
                    Toggle("包含本机尚未单独保存的设备当前配置", isOn: $includeLiveProfiles)
                        .font(.callout)
                        .padding(.top, 4)
                }
                Spacer()
                if let exportNotice {
                    Label(exportNotice, systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.teal)
                }
            }
            .padding(22)
            .frame(width: 470)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                Text("导出范围与安全说明").font(.headline)
                GroupBox {
                    VStack(alignment: .leading, spacing: 9) {
                        Label("文件标识：\(ConfigurationArchive.formatIdentifier)", systemImage: "doc.badge.gearshape")
                            .font(.caption.monospaced())
                        Label("格式版本：Schema v\(ConfigurationArchive.currentSchemaVersion)（UTF-8 JSON）", systemImage: "tag")
                            .font(.caption)
                        Divider()
                        Text("• 导出前自动核验全部字段边界与关联完整性，采用同目录临时文件原子写入，失败不破坏原有目标文件。")
                        Text("• 不会导出虚拟磁盘镜像、快照、剪贴板认证令牌、屏幕 UUID 窗口坐标或本机私有保存路径。")
                        Text("• 导入到其他 Mac 时，对方可预览同名冲突并按需跳过本机不存在的实例。")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(6)
                }
                Spacer()
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.03))
        }
    }

    private func exportSectionRow(_ section: ConfigurationSection) -> some View {
        let countText = localSectionSummary(section)
        return HStack {
            Toggle(isOn: Binding(
                get: { exportSections.contains(section) },
                set: { on in
                    if on { exportSections.insert(section) }
                    else { exportSections.remove(section) }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(section.label).font(.callout.weight(.medium))
                    Text(countText).font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            Spacer()
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private func localSectionSummary(_ section: ConfigurationSection) -> String {
        switch section {
        case .defaultsAndSchedule:
            return m.library.standard.summary + " · " + m.library.schedule.summary
        case .templates:
            return m.library.templates.isEmpty ? "当前暂无自定义模板" : "共 \(m.library.templates.count) 个自定义模板"
        case .groups:
            return m.library.groups.isEmpty ? "当前暂无实例分组" : "共 \(m.library.groups.count) 个分组，已归属 \(m.library.groupMap.count) 台实例"
        case .deviceProfiles:
            let total = includeLiveProfiles
                ? Set(m.library.profiles.keys).union(m.devices.filter { !$0.conflict }.map(\.name)).count
                : m.library.profiles.count
            return total == 0 ? "当前暂无实例配置" : "共 \(total) 台实例参数"
        case .keyMaps:
            let count = m.library.keyMaps.filter { !$0.value.isEmpty }.count
            return count == 0 ? "当前暂无快捷键映射" : "共 \(count) 台实例已绑定快捷键"
        }
    }

    private func importBody(_ plan: ConfigurationImportPlan?) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Button("选择配置文件…", systemImage: "folder") {
                        pickImportFile()
                    }
                    if let loadedURL {
                        Text(loadedURL.lastPathComponent)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(loadedURL.path)
                    }
                    Spacer()
                }

                if let loadError {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("已拦截无效配置文件", systemImage: "xmark.octagon.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.red)
                        Text(loadError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }

                if let archive = loadedArchive {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("格式版本 v\(archive.schemaVersion)  ·  导出于 " + Self.dateFormatter.string(from: archive.exportedAt))
                                .font(.caption.weight(.medium))
                            Text(archive.contentSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    }

                    Text("导入模块").font(.subheadline.weight(.semibold))
                    let available = archive.availableSections
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(ConfigurationSection.allCases) { section in
                            let present = available.contains(section)
                            Toggle(isOn: Binding(
                                get: { present && importSections.contains(section) },
                                set: { on in
                                    if on { importSections.insert(section) }
                                    else { importSections.remove(section) }
                                }
                            )) {
                                HStack {
                                    Text(section.label).font(.callout)
                                    if !present {
                                        Text("文件中未包含")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .toggleStyle(.checkbox)
                            .disabled(!present)
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("冲突处理策略").font(.subheadline.weight(.semibold))
                        Picker("冲突策略", selection: $conflictPolicy) {
                            ForEach(ImportConflictPolicy.allCases, id: \.self) { policy in
                                Text(policy.rawValue).tag(policy)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)

                        Toggle("仅导入本机已存在的实例配置与映射", isOn: $onlyExistingDevices)
                            .font(.callout)
                    }
                } else if loadError == nil {
                    Spacer()
                    ContentUnavailableView(
                        "选择青屿配置文件",
                        systemImage: "doc.badge.arrow.up",
                        description: Text("读取后将先校验版本与参数范围，并在右侧预览新增项与冲突项，确认前不会修改任何本地设置。")
                    )
                    Spacer()
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(width: 390)

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                if let plan {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("冲突与变更预览").font(.headline)
                        HStack(spacing: 6) {
                            badge("新增 \(plan.additions.count)", color: .teal)
                            badge("冲突 \(plan.conflicts.count)" + (plan.conflicts.isEmpty ? "" : (conflictPolicy == .overwrite ? "（将覆盖）" : "（将跳过）")),
                                  color: plan.conflicts.isEmpty ? .secondary : .orange)
                            badge("一致 \(plan.unchangedCount)", color: .secondary)
                            if !plan.skippedMissingDevices.isEmpty {
                                badge("本机不存在跳过 \(plan.skippedMissingDevices.count) 台", color: .blue)
                            }
                            if !plan.restartRequiredDevices.isEmpty {
                                badge("需重启 \(plan.restartRequiredDevices.count) 台", color: .orange)
                            }
                        }
                        if !plan.skippedMissingDevices.isEmpty {
                            Text("已跳过非本机实例：" + plan.skippedMissingDevices.joined(separator: "、"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    Divider()
                    if plan.entries.isEmpty {
                        ContentUnavailableView(
                            "当前勾选范围内无匹配项",
                            systemImage: "tray",
                            description: Text(plan.skippedMissingDevices.isEmpty ? "请在左侧勾选要导入的配置模块。" : "文件中的实例均不在本机，如需预导入可关闭「仅导入本机已存在的实例」。")
                        )
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 9) {
                                ForEach(plan.entries) { entry in
                                    previewRow(entry)
                                }
                            }
                            .padding(14)
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "暂无预览",
                        systemImage: "magnifyingglass",
                        description: Text("选择有效的 JSON 配置文件后，此处将逐项列出冲突与变更详情。")
                    )
                }
            }
            .frame(maxWidth: .infinity)
            .background(Color.secondary.opacity(0.03))
        }
    }

    private func previewRow(_ entry: ConfigurationPreviewEntry) -> some View {
        let color: Color = {
            switch entry.action {
            case .add: return .teal
            case .overwrite: return .orange
            case .skipConflict: return .secondary
            case .unchanged: return .secondary
            }
        }()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(entry.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(entry.section.label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                if entry.requiresRestart {
                    Text("需重启")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
                Text(entry.action.rawValue)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.14), in: Capsule())
            }
            if let localDetail = entry.localDetail {
                if entry.action == .unchanged {
                    Text("当前与导入一致：" + incomingSummary(entry.incomingDetail))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本地：" + localDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("导入：" + entry.incomingDetail)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(entry.action == .overwrite ? .primary : .secondary)
                    }
                }
            } else {
                Text("新增：" + entry.incomingDetail)
                    .font(.caption)
                    .foregroundStyle(.primary)
            }
        }
        .padding(11)
        .background(.background, in: RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(entry.isConflict ? Color.orange.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func incomingSummary(_ text: String) -> String { text }

    private func footer(_ plan: ConfigurationImportPlan?) -> some View {
        HStack {
            if mode == .export {
                Text(exportSections.isEmpty ? "请至少勾选一类要导出的配置模块" : "导出为 UTF-8 JSON 文件，支持跨机迁移与版本核验")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("导出配置文件…") {
                    performExport()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(exportSections.isEmpty)
            } else {
                if let issue = plan?.validationIssue {
                    Label(issue, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if let plan, plan.appliedCount == 0, !plan.conflicts.isEmpty, conflictPolicy == .skip {
                    Text("检测到 \(plan.conflicts.count) 项冲突，当前策略为「跳过冲突」因此无实际写入；如需替换请切换为「覆盖本地冲突项」")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if let plan, plan.appliedCount > 0 {
                    Text("将应用 \(plan.appliedCount) 项配置变更（新增 \(plan.additions.count)，覆盖 \(plan.overwrites.count)），失败自动完整回滚")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("确认导入前不会改动任何本地设置")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if let plan, !plan.restartRequiredDevices.isEmpty {
                    Button("导入并重启 (\(plan.restartRequiredDevices.count) 台)") {
                        confirmRestart = true
                    }
                    .disabled(!plan.canApply)
                }
                Button((plan?.restartRequiredDevices.isEmpty == false) ? "仅导入配置" : "确认导入") {
                    guard let loadedArchive else { return }
                    if m.applyConfigurationImport(loadedArchive, options: importOptions, restart: false) {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(plan?.canApply != true)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 15)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.13), in: Capsule())
    }

    private func performExport() {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.json]
        savePanel.canCreateDirectories = true
        savePanel.nameFieldStringValue = "青屿配置-" + Self.fileDateFormatter.string(from: Date()) + ".json"
        savePanel.prompt = "导出"
        guard savePanel.runModal() == .OK, let url = savePanel.url else { return }
        if m.exportConfiguration(sections: exportSections, includeLiveDevices: includeLiveProfiles, to: url) {
            exportNotice = "已导出至 " + url.lastPathComponent
        }
    }

    private func pickImportFile() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.json]
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.prompt = "读取预览"
        guard openPanel.runModal() == .OK, let url = openPanel.url else { return }
        loadedURL = url
        do {
            let archive = try ConfigurationArchive.read(from: url)
            loadedArchive = archive
            importSections = archive.availableSections
            loadError = nil
        } catch {
            loadedArchive = nil
            importSections = []
            loadError = error.localizedDescription
        }
    }
}
