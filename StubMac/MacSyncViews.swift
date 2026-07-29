import SwiftUI

struct MacPreparingView: View {
    @EnvironmentObject private var sync: SyncCoordinator

    var body: some View {
        VStack(spacing: 18) {
            ProgressView()
                .controlSize(.large)
            Text("正在准备今日收据")
                .font(.headline)
            Button("取消并退出登录", role: .destructive) {
                Task { await sync.logout() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MacReceiptColors.canvas)
    }
}

struct MacLoginView: View {
    @EnvironmentObject private var sync: SyncCoordinator
    @State private var username = ""
    @State private var password = ""
    @State private var isSubmitting = false
    @FocusState private var focusedField: Field?

    private enum Field {
        case username
        case password
    }

    var body: some View {
        ZStack {
            MacReceiptColors.canvas.ignoresSafeArea()
            VStack(spacing: 0) {
                Text("THE LIFE STORE")
                    .font(.system(size: 36, weight: .black, design: .rounded))
                Text("TODAY")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .tracking(4)
                    .foregroundStyle(MacReceiptColors.mutedInk)
                    .padding(.top, 4)

                VStack(spacing: 14) {
                    TextField("用户名", text: $username)
                        .focused($focusedField, equals: .username)
                        .onSubmit { focusedField = .password }
                    SecureField("密码", text: $password)
                        .focused($focusedField, equals: .password)
                        .onSubmit { submit() }
                }
                .textFieldStyle(.roundedBorder)
                .padding(.top, 30)

                Button(action: submit) {
                    if isSubmitting {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("登录")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(MacReceiptColors.ink)
                .controlSize(.large)
                .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.count < 8 || isSubmitting)
                .padding(.top, 20)

                Text("登录后即可在这台 Mac 上安排今日任务。")
                    .font(.footnote)
                    .foregroundStyle(MacReceiptColors.mutedInk)
                    .padding(.top, 14)
            }
            .padding(34)
            .frame(width: 420)
            .background(MacReceiptColors.paper)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.08), radius: 18, y: 8)
        }
        .alert("无法登录", isPresented: Binding(
            get: { sync.lastErrorMessage != nil },
            set: { if !$0 { sync.lastErrorMessage = nil } }
        )) {
            Button("好") { sync.lastErrorMessage = nil }
        } message: {
            Text(sync.lastErrorMessage ?? "")
        }
        .onAppear { focusedField = .username }
    }

    private func submit() {
        guard !isSubmitting else { return }
        isSubmitting = true
        Task {
            _ = await sync.login(username: username, password: password)
            isSubmitting = false
        }
    }
}

struct MacAccountView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var sync: SyncCoordinator
    @State private var devices: [DevicePayload] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var revokeTarget: DevicePayload?
    @State private var showLogoutConfirmation = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("账号与设备")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)

            Divider()

            List {
                Section("账号") {
                    LabeledContent("用户名", value: sync.username ?? "—")
                    Button("退出登录", role: .destructive) {
                        showLogoutConfirmation = true
                    }
                }

                Section("已授权设备") {
                    if isLoading {
                        ProgressView()
                    } else if devices.isEmpty {
                        Text("暂无设备")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(devices) { device in
                            HStack(spacing: 12) {
                                Image(systemName: device.platform == "ios" ? "iphone" : "laptopcomputer")
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(device.deviceName)
                                    Text(device.isCurrent ? "当前设备" : "最近使用：\(shortDate(device.lastSeenAt))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if !device.isCurrent {
                                    Button("撤销", role: .destructive) {
                                        revokeTarget = device
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 540, height: 460)
        .task { await loadDevices() }
        .alert("撤销这台设备？", isPresented: Binding(
            get: { revokeTarget != nil },
            set: { if !$0 { revokeTarget = nil } }
        ), presenting: revokeTarget) { device in
            Button("撤销", role: .destructive) { Task { await revoke(device) } }
            Button("取消", role: .cancel) {}
        } message: { device in
            Text("\(device.deviceName) 将无法继续访问共享收据；已有的本地内容不会被远程删除。")
        }
        .alert("退出登录？", isPresented: $showLogoutConfirmation) {
            Button("退出并清除本地收据", role: .destructive) {
                Task { await sync.logout() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("其他设备和服务器上的收据不会删除。")
        }
        .alert("设备操作失败", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func loadDevices() async {
        isLoading = true
        defer { isLoading = false }
        do {
            devices = try await sync.fetchDevices()
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func revoke(_ device: DevicePayload) async {
        do {
            try await sync.revoke(deviceID: device.id)
            revokeTarget = nil
            await loadDevices()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func shortDate(_ value: String) -> String {
        guard let date = SyncAPIClient.date(fromISO8601: value) else { return value }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
