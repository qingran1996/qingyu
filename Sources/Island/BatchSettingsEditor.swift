import SwiftUI
import Engine

struct BatchSettingsEditor: View {
    @ObservedObject var m: Model
    let devices: [Device]
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Profile
    @State private var selectedFields = Set<ProfileField>()
    @State private var confirmRestart = false

    init(m: Model, devices: [Device]) {
        self.m = m
        self.devices = devices
        _draft = State(initialValue: devices.first.map { m.profile($0) } ?? m.library.standard)
    }

    private var plan: BatchProfilePlan {
        m.library.previewBatch(draft, fields: selectedFields, targets: m.batchTargets(for: devices))
    }

    var body: some View {
        let currentPlan = plan
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                fieldColumn
                    .frame(width: 455)
                Divider()
                previewColumn(currentPlan)
                    .frame(maxWidth: .infinity)
            }
            .frame(height: 465)
            Divider()
            footer(currentPlan)
        }
        .frame(width: 890)
        .alert("保存并重启需生效的运行中设备？", isPresented: $confirmRestart) {
            Button("取消", role: .cancel) {}
            Button("保存并重启") {
                if m.applyBatch(draft, fields: selectedFields, for: devices, restart: true) {
                    dismiss()
                }
            }
        } message: {
            Text(currentPlan.restartRequiredNames.joined(separator: "、")
                 + " 将关闭并重新启动以应用新配置；未变更启动参数的设备不会重启。请先保存游戏进度。")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "checklist")
                .font(.title2)
                .foregroundStyle(.teal)
                .frame(width: 38, height: 38)
                .background(.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("按字段批量配置").font(.title2.bold())
                    Text("目标 \(devices.count) 台 · 已勾选 \(selectedFields.count)/\(ProfileField.allCases.count) 项")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text(devices.map(\.name).joined(separator: "、"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Menu("载入模板…") {
                Button("新建默认设置（全选字段）") {
                    loadTemplate(m.library.standard)
                }
                Button("多开轻量 · 30 Hz（全选字段）") {
                    loadTemplate(.lightweight)
                }
                if !m.library.templates.isEmpty {
                    Divider()
                    ForEach(m.library.templates.keys.sorted(), id: \.self) { name in
                        if let tpl = m.library.templates[name] {
                            Button("模板「\(name)」（全选字段）") {
                                loadTemplate(tpl)
                            }
                        }
                    }
                }
            }
            .fixedSize()
            Button("全选字段") {
                selectedFields = Set(ProfileField.allCases)
            }
            .disabled(selectedFields.count == ProfileField.allCases.count)
            Button("清空勾选") {
                selectedFields.removeAll()
            }
            .disabled(selectedFields.isEmpty)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    private var fieldColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                groupCard(.performance, icon: "cpu") {
                    HStack(spacing: 6) {
                        ForEach(Profile.presets, id: \.0) { title, cpu, ram in
                            let matched = selectedFields.contains(.cores) && selectedFields.contains(.memory)
                                && draft.cores == cpu && draft.memory == ram
                            Button {
                                draft.cores = cpu
                                draft.memory = ram
                                selectedFields.insert(.cores)
                                selectedFields.insert(.memory)
                            } label: {
                                let ramLabel = ram % 1024 == 0 ? "\(ram / 1024) GB" : "\(ram) MB"
                                VStack(spacing: 3) {
                                    Text(title).font(.callout.weight(.medium))
                                    Text("\(cpu)核·\(ramLabel)").font(.caption2).foregroundStyle(.secondary)
                                        .lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(matched ? Color.teal.opacity(0.18) : Color.secondary.opacity(0.08),
                                            in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    fieldRow(.cores) {
                        Stepper("\(draft.cores) 核", value: edit(.cores, \.cores), in: 1...8)
                            .monospacedDigit()
                    }
                    fieldRow(.memory) {
                        Stepper("\(draft.memory) MB", value: edit(.memory, \.memory), in: 1536...8192, step: 256)
                            .monospacedDigit()
                    }
                    fieldRow(.slim) {
                        Toggle(draft.slim ? "开启" : "关闭", isOn: edit(.slim, \.slim))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                groupCard(.display, icon: "display") {
                    fieldRow(.orientation) {
                        Picker("方向", selection: edit(.orientation, \.orientation)) {
                            ForEach(Orientation.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 210)
                    }
                    fieldRow(.refresh) {
                        Picker("刷新率", selection: edit(.refresh, \.refresh)) {
                            Text("30 Hz").tag(30)
                            Text("60 Hz").tag(60)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 140)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        fieldRow(.resolution) {
                            Picker("预设分辨率", selection: Binding(
                                get: { "\(draft.longEdge)x\(draft.shortEdge)" },
                                set: { s in
                                    let parts = s.split(separator: "x").compactMap { Int($0) }
                                    if parts.count == 2 {
                                        draft.longEdge = parts[0]
                                        draft.shortEdge = parts[1]
                                        selectedFields.insert(.resolution)
                                    }
                                }
                            )) {
                                let sizes = ["1280x720", "1600x900", "1920x1080", "2400x1080", "2560x1440"]
                                ForEach(sizes, id: \.self) {
                                    Text($0.replacingOccurrences(of: "x", with: " × ")).tag($0)
                                }
                                let current = "\(draft.longEdge)x\(draft.shortEdge)"
                                if !sizes.contains(current) { Text("自定义").tag(current) }
                            }
                            .labelsHidden()
                            .frame(width: 155)
                        }
                        HStack(spacing: 10) {
                            Spacer()
                            numberInput("长边", value: edit(.resolution, \.longEdge))
                            numberInput("短边", value: edit(.resolution, \.shortEdge))
                        }
                    }
                    fieldRow(.dpi) {
                        numberInput("DPI", value: edit(.dpi, \.dpi))
                    }
                }

                groupCard(.graphics, icon: "square.3.layers.3d") {
                    fieldRow(.renderer) {
                        Picker("渲染引擎", selection: edit(.renderer, \.renderer)) {
                            ForEach(Renderer.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 155)
                    }
                    fieldRow(.vulkan) {
                        Toggle(draft.vulkan ? "开启" : "关闭", isOn: edit(.vulkan, \.vulkan))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                groupCard(.background, icon: "moon") {
                    fieldRow(.backgroundFPS) {
                        Picker("后台帧率", selection: Binding(
                            get: { draft.dynamicFPS == true ? -1 : (draft.backgroundFPS ?? 0) },
                            set: { value in
                                draft.dynamicFPS = value == -1
                                draft.backgroundFPS = max(0, value)
                                selectedFields.insert(.backgroundFPS)
                            }
                        )) {
                            Text("不限制").tag(0)
                            Text("30 FPS").tag(30)
                            Text("15 FPS").tag(15)
                            Text("动态节能").tag(-1)
                        }
                        .labelsHidden()
                        .frame(width: 155)
                    }
                    fieldRow(.muteInBackground) {
                        Toggle(draft.muteInBackground == true ? "开启" : "关闭", isOn: Binding(
                            get: { draft.muteInBackground == true },
                            set: {
                                draft.muteInBackground = $0
                                selectedFields.insert(.muteInBackground)
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }

                groupCard(.clipboard, icon: "doc.on.clipboard") {
                    fieldRow(.clipboard) {
                        Toggle(draft.clipboardEnabled == true ? "开启" : "关闭", isOn: Binding(
                            get: { draft.clipboardEnabled == true },
                            set: {
                                draft.clipboardEnabled = $0
                                selectedFields.insert(.clipboard)
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }
            }
            .padding(16)
        }
    }

    private func previewColumn(_ currentPlan: BatchProfilePlan) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("设备差异与生效预览").font(.headline)
                    Spacer()
                    Text("存储容量始终独立保留").font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    summaryBadge("变更 \(currentPlan.changedCount)/\(currentPlan.devices.count) 台",
                                 color: currentPlan.changedCount > 0 ? .teal : .secondary)
                    if !currentPlan.restartRequiredNames.isEmpty {
                        summaryBadge("需重启 \(currentPlan.restartRequiredNames.count) 台", color: .orange)
                    }
                    if currentPlan.nextBootCount > 0 {
                        summaryBadge("下次启动生效 \(currentPlan.nextBootCount) 台", color: .blue)
                    }
                    if !currentPlan.immediateOnlyNames.isEmpty {
                        summaryBadge("即时生效 \(currentPlan.immediateOnlyNames.count) 台", color: .green)
                    }
                    if currentPlan.unchangedCount > 0 {
                        summaryBadge("无变化 \(currentPlan.unchangedCount) 台", color: .secondary)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(currentPlan.devices) { item in
                        devicePreviewCard(item)
                    }
                }
                .padding(14)
            }
        }
        .background(Color.secondary.opacity(0.03))
    }

    private func devicePreviewCard(_ item: BatchDevicePreview) -> some View {
        let title = m.library.players[item.name]?.label(for: item.name) ?? item.name
        let badgeColor: Color = {
            if item.validationError != nil { return .red }
            switch item.effect {
            case .restartRequired, .restartAfterBoot: return .orange
            case .nextBoot: return .blue
            case .immediate: return .teal
            case .unchanged: return .secondary
            }
        }()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(item.state.rawValue)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                Spacer()
                Text(item.statusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(badgeColor.opacity(0.14), in: Capsule())
            }
            if let err = item.validationError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if item.changes.isEmpty {
                Text(selectedFields.isEmpty ? "尚未勾选要覆盖的字段，保留全部原有设置" : "所选字段已与当前配置一致，跳过写入")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 5) {
                    ForEach(item.changes) { change in
                        HStack(spacing: 6) {
                            Text(change.field.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !change.requiresBoot {
                                Text("即时")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.teal)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                            }
                            Spacer()
                            Text(change.oldValue)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(change.newValue)
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(change.requiresBoot ? Color.primary : Color.teal)
                        }
                    }
                }
                .padding(8)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
            }
            let storageText = item.merged.storageGB.map { " · 存储 \($0) GB 不变" } ?? ""
            Text("保留 \(item.preservedCount) 项未勾选字段" + storageText)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(item.validationError != nil ? Color.orange.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func footer(_ currentPlan: BatchProfilePlan) -> some View {
        HStack {
            if selectedFields.isEmpty {
                Text("请勾选左侧需要批量覆盖的字段，未勾选参数保持各实例原样")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if let issue = currentPlan.validationIssue {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if currentPlan.changedCount == 0 {
                Text("所选设备的目标字段均已一致，无需更改")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if !currentPlan.restartRequiredNames.isEmpty {
                Text("\(currentPlan.restartRequiredNames.count) 台运行中设备变更了启动参数，可仅保存或立即重启生效")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if !currentPlan.pendingBootNames.isEmpty {
                Text("启动参数已就绪，将在设备下次启动或重启时生效")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text("仅变更后台策略，保存后立即对在线实例自动应用")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            if !currentPlan.restartRequiredNames.isEmpty {
                Button("保存并重启 (\(currentPlan.restartRequiredNames.count) 台)") {
                    confirmRestart = true
                }
                .disabled(!currentPlan.canApply)
            }
            Button(currentPlan.restartRequiredNames.isEmpty ? "应用设置" : "仅保存设置") {
                if m.applyBatch(draft, fields: selectedFields, for: devices, restart: false) {
                    dismiss()
                }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .disabled(!currentPlan.canApply)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 15)
    }

    private func loadTemplate(_ profile: Profile) {
        var next = profile
        next.storageGB = draft.storageGB
        draft = next
        selectedFields = Set(ProfileField.allCases)
    }

    private func edit<Value>(_ field: ProfileField, _ keyPath: WritableKeyPath<Profile, Value>) -> Binding<Value> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { newValue in
                draft[keyPath: keyPath] = newValue
                selectedFields.insert(field)
            }
        )
    }

    private func groupCard<Content: View>(_ group: ProfileFieldGroup, icon: String,
                                          @ViewBuilder content: () -> Content) -> some View {
        let fields = group.fields
        let allSelected = fields.allSatisfy { selectedFields.contains($0) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(group.rawValue, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(allSelected ? "取消本组" : "全选本组") {
                    if allSelected {
                        selectedFields.subtract(fields)
                    } else {
                        selectedFields.formUnion(fields)
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            content()
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func fieldRow<Control: View>(_ field: ProfileField, @ViewBuilder control: () -> Control) -> some View {
        let isSelected = selectedFields.contains(field)
        return HStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { isSelected },
                set: { on in
                    if on { selectedFields.insert(field) }
                    else { selectedFields.remove(field) }
                }
            )) {
                HStack(spacing: 5) {
                    Text(field.label)
                        .font(.callout)
                        .foregroundStyle(isSelected ? .primary : .secondary)
                    if !field.requiresBoot {
                        Text("即时")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.teal)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }
            .toggleStyle(.checkbox)
            Spacer(minLength: 8)
            control()
                .opacity(isSelected ? 1.0 : 0.72)
        }
    }

    private func numberInput(_ title: String, value: Binding<Int>) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(title, text: Binding(
                get: { value.wrappedValue == 0 ? "" : String(value.wrappedValue) },
                set: { value.wrappedValue = Int($0.filter(\.isNumber).prefix(4)) ?? 0 }
            ))
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 66)
        }
    }

    private func summaryBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.13), in: Capsule())
    }
}
