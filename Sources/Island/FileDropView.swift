import SwiftUI
import Engine

struct FileDropReview: View {
    @ObservedObject var m: Model
    let drop: FileDrop
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("发送到 \(drop.device.name)").font(.title2.bold())
            Text("安装 \(drop.installations) 个 APK · 传输 \(drop.transfers) 个文件")
            List(Array(drop.files.enumerated()), id: \.offset) { _, file in
                HStack {
                    Label(file.lastPathComponent, systemImage: FileDrop.isAPK(file) ? "shippingbox" : "doc")
                        .lineLimit(1).truncationMode(.middle).help(file.path)
                    Spacer()
                    Text(FileDrop.isAPK(file) ? "安装" : "传输").foregroundStyle(.secondary)
                }
            }.frame(height: 165)
            if drop.installations > 0 {
                Label("安装可能更新已有应用，请确认 APK 来源可信。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if drop.transfers > 0 {
                Text("保存到 \(drop.folder)").textSelection(.enabled).foregroundStyle(.secondary)
            }
            let available = m.current == drop.device && !m.busy
            if !available { Text("目标设备状态已变化或正在忙，请取消后重试。").foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(drop.installations > 0 ? "确认并安装" : "确认传输") {
                    guard m.current == drop.device, !m.busy else { return }
                    dismiss()
                    let location = drop.transfers > 0 ? " · " + drop.folder : ""
                    m.execute("正在发送到 \(drop.device.name)…", success: "已安装 \(drop.installations) 个 APK，已传输 \(drop.transfers) 个文件" + location) {
                        try $0.receive(drop)
                        return nil
                    }
                }.disabled(!available).buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width: 490)
    }
}
