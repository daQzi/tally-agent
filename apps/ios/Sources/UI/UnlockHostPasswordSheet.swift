import SwiftUI

public struct UnlockHostPasswordSheet: View {
    let hostName: String
    let biometricAvailable: Bool
    let biometricLabel: String
    let hasSavedCredential: Bool
    let isUnlocking: Bool
    let feedback: String?
    let onSubmit: (_ password: String, _ saveForBiometric: Bool) -> Void
    let onWakeOnly: () -> Void
    let onClearSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var password: String = ""
    @State private var showPassword: Bool = false
    @State private var saveForBiometric: Bool = true

    public init(
        hostName: String,
        biometricAvailable: Bool,
        biometricLabel: String,
        hasSavedCredential: Bool,
        isUnlocking: Bool,
        feedback: String?,
        onSubmit: @escaping (_ password: String, _ saveForBiometric: Bool) -> Void,
        onWakeOnly: @escaping () -> Void,
        onClearSaved: @escaping () -> Void
    ) {
        self.hostName = hostName
        self.biometricAvailable = biometricAvailable
        self.biometricLabel = biometricLabel
        self.hasSavedCredential = hasSavedCredential
        self.isUnlocking = isUnlocking
        self.feedback = feedback
        self.onSubmit = onSubmit
        self.onWakeOnly = onWakeOnly
        self.onClearSaved = onClearSaved
        _saveForBiometric = State(initialValue: biometricAvailable)
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        if showPassword {
                            TextField("输入电脑锁屏 / 开机密码", text: $password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField("输入电脑锁屏 / 开机密码", text: $password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Button(showPassword ? "隐藏" : "显示") {
                            showPassword.toggle()
                        }
                        .font(.caption)
                    }

                    if biometricAvailable {
                        Toggle(isOn: $saveForBiometric) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("解锁成功后启用\(biometricLabel)一键解锁")
                                    .font(.subheadline)
                                Text("凭据使用 iOS 钥匙串加密保存在本机，绝不上传云端")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("解锁电脑\(hostName.isEmpty ? "" : " · \(hostName)")")
                } footer: {
                    Text("密码仅通过端到端加密 P2P 通道发往电脑端完成系统解锁。")
                }

                if let feedback, !feedback.isEmpty {
                    Section {
                        Text(feedback)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        let pwd = password
                        let save = biometricAvailable && saveForBiometric
                        dismiss()
                        onSubmit(pwd, save)
                    } label: {
                        HStack {
                            Spacer()
                            Text(isUnlocking ? "正在解锁…" : "立即解锁")
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .disabled(password.isEmpty || isUnlocking)

                    Button("仅唤醒电脑屏幕") {
                        dismiss()
                        onWakeOnly()
                    }

                    if hasSavedCredential {
                        Button("清除本机已保存的\(biometricLabel)密码", role: .destructive) {
                            onClearSaved()
                        }
                    }
                }
            }
            .navigationTitle("远程解锁")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
