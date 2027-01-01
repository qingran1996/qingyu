import SwiftUI
import Engine

struct DeviceStorageSection: View {
    @ObservedObject var m: Model
    let device: Device
    @Binding var draft: Profile
    @Binding var firstBootSize: Int?

    @State private var report: StorageReport?
    @State private var reportError: String?
    @State private var expandTargetGB = 32
    @State private var newDeviceSize: Int?
    @State private var snapshotName = ""
    @State private var clearQuickboot = false

    @State private var migrationParent: URL?
    @State private var migrationResult: String?
    @State private var migrating = false
    @State private var confirmExpand = false
    @State private var confirmRollback = false
    @State private var confirmDeleteBackup = false
    @State private var snapshotToRestore: SnapshotEntry?
    @State private var snapshotToDelete: SnapshotEntry?

    private var guest: GuestSample? { m.history[device.name]?.last?.guest }

    var body: some View {
        Group {
            overviewSection
            if let report {
                if report.isBlank {
                    firstBootSection(report)
                } else {
                    migrationSection(report)
                    inPlaceExpansionSection(report)
                }
                if let backup = report.backup {
                    backupSection(backup, isOffline: report.isOffline)
                }
                snapshotsSection(report)
                reclaimSection(report)
                fullArchiveBackupSection(report)
            } else if let reportError {
                Section("磁盘检查") {
                    Text(reportError).foregroundStyle(.orange)
                    Button("重新读取") { reload() }
                }
            } else {
                Section("磁盘检查") {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取磁盘与快照信息…").foregroundStyle(.secondary)
                    }
                }
            }
            if report?.isBlank == false {
                cloneBlankSection
            }
        }
        .onAppear {
            suggestSnapshotName()
            reload()
        }
        .onChange(of: device.ready) { _, _ in reload() }
        .onChange(of: m.busy) { _, busy in if !busy { reload() } }
        .alert("确认自动备份并原地扩容？", isPresented: $confirmExpand) {
            Button("取消", role: .cancel) {}
            Button("备份并扩容至 \(expandTargetGB) GB") {
                m.expandDeviceStorage(device, to: expandTargetGB) { reload() }
            }
        } message: {
            Text("青屿将先自动备份 \(device.name) 的原始数据盘、加密元数据与快照，再将虚拟磁盘与 ext4 分区扩展至 \(expandTargetGB) GB。扩容后首次启动采用冷启动以刷新分区容量；若任一步骤异常将自动无损回滚。")
        }
        .alert("回滚至扩容前磁盘状态？", isPresented: $confirmRollback) {
            Button("取消", role: .cancel) {}
            Button("确认回滚", role: .destructive) {
                m.rollbackDeviceStorage(device) { reload() }
            }
        } message: {
            let prev = report?.backup?.manifest.previousGB ?? 0
            Text("将恢复扩容前保存的 \(prev) GB 原始磁盘与快照，扩容后新写入的应用或进度将被替换。")
        }
        .alert("清理扩容前备份？", isPresented: $confirmDeleteBackup) {
            Button("取消", role: .cancel) {}
            Button("删除备份", role: .destructive) {
                m.removeDeviceBackup(device) { reload() }
            }
        } message: {
            let sizeText = DiskFormatting.bytes(report?.backup?.allocatedBytes ?? 0)
            Text("请先确认扩容后的设备启动正常且账号与存档完整。删除后将释放 \(sizeText) Mac 空间，且无法再回滚到旧容量。")
        }
        .alert("恢复到该快照？", isPresented: Binding(
            get: { snapshotToRestore != nil },
            set: { if !$0 { snapshotToRestore = nil } }
        )) {
            Button("取消", role: .cancel) {}
            if let snap = snapshotToRestore {
                Button("恢复快照", role: .destructive) {
                    m.restoreDeviceSnapshot(snap.name, on: device) { reload() }
                }
            }
        } message: {
            Text("设备将立即切回快照「\(snapshotToRestore?.name ?? "")」保存时的运行与存储状态，此后的未保存更改将丢失。")
        }
        .alert("删除快照？", isPresented: Binding(
            get: { snapshotToDelete != nil },
            set: { if !$0 { snapshotToDelete = nil } }
        )) {
            Button("取消", role: .cancel) {}
            if let snap = snapshotToDelete {
                Button("删除", role: .destructive) {
                    m.deleteDeviceSnapshot(snap.name, on: device) { reload() }
                }
            }
        } message: {
            Text("将从 \(device.name) 中移除快照「\(snapshotToDelete?.name ?? "")」，不影响当前磁盘数据。")
        }
    }

    private var overviewSection: some View {
        Section("Android 内部存储与宿主占用") {
            LabeledContent("配置容量", value: "\(report?.configuredGB ?? m.profile(device).capacity) GB")
            if let report {
                LabeledContent("分区格式", value: report.layoutSummary)
            }
            if let guest {
                ProgressView(value: max(0, guest.storage - guest.free), total: max(0.1, guest.storage))
                    .tint(guest.storageWarning ? .orange : .teal)
                Text("Android 实测可用 " + metricValue(guest.free, " GB") + " / 分区总量 " + metricValue(guest.storage, " GB"))
                    .font(.callout)
            } else {
                Text("启动设备后可自动读取 Android 实际分区总量与可用空间。").font(.caption).foregroundStyle(.secondary)
            }
            if let report {
                HStack(spacing: 16) {
                    statPill("数据镜像", DiskFormatting.bytes(report.userdataBytes))
                    statPill("系统与缓存叠层", DiskFormatting.bytes(report.overlayBytes))
                    statPill("快照占用", DiskFormatting.bytes(report.snapshotBytes))
                    statPill("Mac 可用", DiskFormatting.bytes(report.hostAvailableBytes))
                }
            }
        }
    }

    private func firstBootSection(_ report: StorageReport) -> some View {
        Section("首次启动容量") {
            let current = m.profile(device).capacity
            StoragePicker(size: Binding(get: { firstBootSize ?? current }, set: { firstBootSize = $0 }))
            Text("这台设备尚未初始化数据盘，可在首次启动前直接调整目标容量，保存设置即可生效。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func inPlaceExpansionSection(_ report: StorageReport) -> some View {
        Section("已有设备保留数据原地扩容") {
            if report.availableTargets.isEmpty {
                Text("当前设备已为最大支持的 128 GB 容量档位。").foregroundStyle(.secondary)
            } else {
                Picker("扩容目标容量", selection: $expandTargetGB) {
                    ForEach(report.availableTargets, id: \.self) { size in
                        Text("\(size) GB").tag(size)
                    }
                }.pickerStyle(.segmented)

                let checks = report.preflight(targetGB: expandTargetGB)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(checks) { item in
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: item.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(item.passed ? Color.teal : .orange)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(.caption.weight(.medium))
                                Text(item.detail).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.padding(.vertical, 4)

                HStack {
                    Text("保留已安装应用、账号登录态与加密密钥，失败时自动回滚。")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("自动备份并扩容…") { confirmExpand = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(m.busy || !checks.allSatisfy(\.passed))
                }
            }
        }
    }

    private func backupSection(_ backup: ExpansionBackupInfo, isOffline: Bool) -> some View {
        let info = backup.manifest
        return Section("扩容备份与核验状态") {
            HStack {
                Image(systemName: info.verifiedInGuest ? "checkmark.seal.fill" : "clock.badge.checkmark")
                    .foregroundStyle(info.verifiedInGuest ? Color.teal : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("原始 \(info.previousGB) GB → \(info.targetGB) GB 备份（占用 \(DiskFormatting.bytes(backup.allocatedBytes))）")
                        .font(.callout.weight(.medium))
                    if info.verifiedInGuest {
                        let actual = info.verifiedGuestGB.map { String(format: "Android 实测 %.2f GB", $0) } ?? "Android 容量已核验"
                        let pkgs = info.verifiedPackages.map { " · 已核对 \($0) 个应用" } ?? ""
                        Text(actual + pkgs + " · 确认存档正常后可清理此备份").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("离线文件系统检查已通过；启动该设备后青屿将自动核验 Android 分区实际容量。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            HStack {
                Button("回滚到 \(info.previousGB) GB 备份…") { confirmRollback = true }
                    .disabled(m.busy || !isOffline)
                    .help(isOffline ? "恢复扩容前的原始磁盘与快照" : "请先关闭设备后再执行回滚")
                Spacer()
                Button("清理扩容备份（释放 \(DiskFormatting.bytes(backup.allocatedBytes))）") {
                    confirmDeleteBackup = true
                }.disabled(m.busy)
            }
        }
    }

    private func snapshotsSection(_ report: StorageReport) -> some View {
        Section("快照管理（共 \(report.snapshots.count) 个 · \(DiskFormatting.bytes(report.snapshotBytes))）") {
            if device.ready {
                HStack {
                    TextField("快照名称（字母/数字/下划线）", text: $snapshotName)
                        .textFieldStyle(.roundedBorder)
                    Button("保存当前快照") {
                        let tag = snapshotName.trimmingCharacters(in: .whitespacesAndNewlines)
                        m.createDeviceSnapshot(tag, on: device) {
                            suggestSnapshotName()
                            reload()
                        }
                    }.disabled(m.busy || !SnapshotEntry.validName(snapshotName.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            } else {
                Text("设备运行中可在此随时创建命名快照；关机状态下可从指定快照启动或删除快照释放空间。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if report.snapshots.isEmpty {
                Text("当前没有已保存的快照。").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(report.snapshots) { snap in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(snap.name).font(.callout.weight(.medium))
                                if snap.isQuickboot {
                                    Text("默认快速启动").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Color.teal.opacity(0.14), in: Capsule())
                                }
                            }
                            HStack(spacing: 8) {
                                Text(DiskFormatting.bytes(snap.bytes))
                                if let date = snap.modifiedAt {
                                    Text(date, style: .date)
                                    Text(date, style: .time)
                                }
                            }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if device.ready {
                            Button("恢复") { snapshotToRestore = snap }.controlSize(.small).disabled(m.busy)
                        } else if report.isOffline {
                            Button("从此快照启动") { m.bootDeviceSnapshot(snap.name, on: device) }
                                .controlSize(.small)
                                .disabled(m.busy || m.library.pending.contains(device.name))
                        }
                        Button(role: .destructive) {
                            snapshotToDelete = snap
                        } label: {
                            Image(systemName: "trash")
                        }.buttonStyle(.borderless).disabled(m.busy || (!device.ready && !report.isOffline))
                            .help("删除此快照")
                    }.padding(.vertical, 2)
                }
            }
        }
    }

    private func reclaimSection(_ report: StorageReport) -> some View {
        Section("磁盘空间回收") {
            if device.ready {
                HStack {
                    Text("向 Android 发送 fstrim 指令，回收文件系统内已删除应用和缓存释放的空闲块。")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("在线 TRIM 整理") {
                        m.reclaimDeviceSpace(device, clearQuickboot: false) { reload() }
                    }.disabled(m.busy)
                }
            } else {
                Toggle("同时清理默认快速启动快照（default_boot）", isOn: $clearQuickboot)
                HStack {
                    Text("清理缓存叠层与临时文件，并在无快照时压实 qcow2 镜像碎片（预计可清理缓存/快照约 \(DiskFormatting.bytes(report.reclaimableBytes))）。")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("离线回收磁盘空间") {
                        m.reclaimDeviceSpace(device, clearQuickboot: clearQuickboot) { reload() }
                    }.disabled(m.busy || !report.isOffline)
                }
            }
        }
    }

    private func migrationSection(_ report: StorageReport) -> some View {
        Section("设备存储位置") {
            if let current = try? m.sdk.storageLocation(for: device) {
                Text(current.path).font(.caption).textSelection(.enabled)
            }
            Text("选择目标父目录。复制校验并只读冷启动成功后才切换路径，原目录保留。外接磁盘需要在启动前接入。")
                .font(.caption).foregroundStyle(.secondary)
            if migrating {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(m.message).font(.caption).lineLimit(2)
                }
            } else {
                Button("迁移存储目录…") {
                    let picker = NSOpenPanel()
                    picker.canChooseFiles = false
                    picker.canChooseDirectories = true
                    picker.canCreateDirectories = true
                    picker.prompt = "选择目标目录"
                    if picker.runModal() == .OK { migrationParent = picker.url }
                }.disabled(m.busy || !report.isOffline || !m.isOff(device))
            }
            if let migrationResult {
                Text(migrationResult).font(.caption).textSelection(.enabled)
            }
        }
        .alert("迁移 \(device.name) 的存储目录？", isPresented: Binding(
            get: { migrationParent != nil }, set: { if !$0 { migrationParent = nil } }
        ), presenting: migrationParent) { parent in
            Button("取消", role: .cancel) {}
            Button("复制并验证") {
                migrating = true
                migrationResult = nil
                m.migrateStorage(device, to: parent) { result in
                    migrating = false
                    switch result {
                    case .success(let old):
                        migrationResult = "已切换到新目录。请确认应用数据后再处理旧目录：\(old.path)"
                    case .failure(let error):
                        migrationResult = "迁移失败，原路径未切换。\(error.localizedDescription)"
                    }
                }
            }
        } message: { parent in
            Text("新位置：\(parent.appendingPathComponent(device.name + ".avd").path)\n验证期间请勿启动此设备或断开磁盘。")
        }
    }

    private func fullArchiveBackupSection(_ report: StorageReport) -> some View {
        Section("完整设备归档备份") {
            HStack {
                Text("关机状态下将虚拟磁盘、加密密钥、全部快照、设备参数与镜像依赖打包为带 SHA-256 校验清单的归档文件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("完整备份与核验…") {
                    m.present(.deviceBackup, [device])
                }
                .disabled(m.busy)
            }
        }
    }

    private var cloneBlankSection: some View {
        Section("另建新容量空白设备（不影响原机）") {
            StoragePicker(size: Binding(
                get: { newDeviceSize ?? m.library.standard.capacity },
                set: { newDeviceSize = $0 }
            ))
            HStack {
                Text("保留当前设备不变，按当前硬件参数另建全新空白设备。")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("按此配置新建设备…") {
                    var fresh = draft
                    fresh.capacity = newDeviceSize ?? m.library.standard.capacity
                    m.panel = Panel(kind: .create, devices: [device], initial: fresh)
                }.disabled(!m.canCreate || draft.validation != nil)
            }
        }
    }

    private func statPill(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.callout.monospacedDigit().weight(.medium))
        }
    }

    private func suggestSnapshotName() {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMdd_HHmm"
        snapshotName = "snap_" + formatter.string(from: Date())
    }

    private func reload() {
        let engine = m.sdk
        let target = device
        Task {
            do {
                let inspected = try await Task.detached {
                    try engine.inspectStorage(for: target)
                }.value
                report = inspected
                reportError = nil
                if !inspected.availableTargets.contains(expandTargetGB),
                   let first = inspected.availableTargets.first {
                    expandTargetGB = first
                }
            } catch {
                reportError = error.localizedDescription
            }
        }
    }
}
