import AppKit
import SwiftUI
import Engine

struct AppShortcutPanel: View {
    @ObservedObject var m: Model
    let device: Device
    let package: String
    @Environment(\.dismiss) private var dismiss

    @State private var customTitle: String
    @State private var autoBoot: Bool

    init(m: Model, device: Device, package: String) {
        self.m = m
        self.device = device
        self.package = package
        _customTitle = State(initialValue: m.appTitle(package))
        _autoBoot = State(initialValue: m.library.shortcutAutoBoot ?? false)
    }

    private var identity: PlayerIdentity? { m.library.players[device.name] }
    private var currentDir: URL { m.effectiveShortcutDirectoryURL }
    private var effectiveTitle: String {
        let trimmed = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? m.appTitle(package) : trimmed
    }
    private var previewDisplayName: String {
        AppShortcut.displayName(
            appTitle: effectiveTitle,
            package: package,
            deviceName: device.name,
            identity: identity
        )
    }
    private var previewImage: NSImage? {
        ShortcutIcon.renderPreview(
            iconPNG: m.appIconData(package),
            appTitle: effectiveTitle,
            badge: identity?.badge,
            pixels: 160
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.forward.app.fill")
                    .font(.title2).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("创建桌面与应用快捷方式").font(.title2.bold())
                    Text("生成独立的 macOS 快捷启动应用包，双击即可定位实例并打开应用")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 16) {
                Group {
                    if let previewImage {
                        Image(nsImage: previewImage)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 76, height: 76)
                    } else {
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color.teal.opacity(0.16))
                            .frame(width: 76, height: 76)
                            .overlay(Image(systemName: "app.badge").font(.title).foregroundStyle(.teal))
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(previewDisplayName + ".app")
                        .font(.headline)
                        .lineLimit(1)
                        .help(previewDisplayName + ".app")
                    HStack(spacing: 8) {
                        Text("目标实例：" + m.playerLabel(device))
                        Text("·")
                        Text(package).monospaced()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    Text("多实例同名应用通过图标右下角实例编号（\(identity?.badge ?? device.name)）与应用包名称自动区分。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("快捷方式应用名称").font(.callout.weight(.medium))
                    Spacer()
                    if customTitle != m.appTitle(package) {
                        Button("恢复应用原名") { customTitle = m.appTitle(package) }
                            .buttonStyle(.link).font(.caption)
                    }
                }
                TextField(m.appTitle(package), text: $customTitle)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("保存位置").font(.callout.weight(.medium))
                HStack(spacing: 10) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(currentDir.path)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(currentDir.path)
                    Spacer()
                    Button("选择目录…") { m.chooseShortcutDirectory() }
                    if m.library.shortcutDirectory != nil {
                        Button("恢复桌面") { m.resetShortcutDirectory() }
                    }
                    Button("打开目录") { m.openShortcutDirectory() }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            }

            Toggle("目标实例未启动时，双击快捷方式直接启动该实例并在就绪后自动打开应用", isOn: $autoBoot)
                .onChange(of: autoBoot) { _, newValue in
                    m.library.shortcutAutoBoot = newValue
                }
            Text(autoBoot
                 ? "已开启自动启动：若实例处于关机状态，青屿会自动启动该实例，待开机完成后拉起目标应用并切换到模拟器窗口。"
                 : "当前为引导确认：若实例已就绪则直接打开应用并激活窗口；若未启动，青屿会定位到该实例并提示一键启动。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("创建并在访达中定位") {
                    if m.createAppShortcut(package: package, title: effectiveTitle,
                                           on: device, autoBoot: autoBoot, revealInFinder: true) != nil {
                        dismiss()
                    }
                }
                Button("创建快捷方式") {
                    if m.createAppShortcut(package: package, title: effectiveTitle,
                                           on: device, autoBoot: autoBoot, revealInFinder: false) != nil {
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }
}
