import SwiftUI

/// 首次启动的邀请码激活界面
struct ActivationView: View {
    var onActivated: () -> Void
    @State private var code = ""
    @State private var message = ""

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [.blue, .purple],
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
                    .frame(width: 64, height: 64)
                Image(systemName: "waveform")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
            }

            Text("激活语砚").font(.title2.bold())
            Text("输入你收到的邀请码，激活后可终身免费使用 VIP 功能")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            TextField("HZ0001-XXXXXXXX", text: $code)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 15, design: .monospaced))
                .multilineTextAlignment(.center)
                .frame(width: 280)

            Button("激活") {
                if ActivationManager.shared.activate(code: code) {
                    onActivated()
                } else {
                    message = "邀请码无效，请检查后重试"
                }
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(Theme.onAccent)
            .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)

            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .frame(height: 16)
        }
        .padding(30)
        .frame(width: 420, height: 360)
    }
}
