import SwiftUI

struct InitialSyncView: View {
    @EnvironmentObject private var sync: SyncCoordinator

    var body: some View {
        ZStack {
            PaperangColors.canvas.ignoresSafeArea()
            VStack(spacing: 16) {
                ProgressView()
                    .controlSize(.large)
                Text("正在准备今日收据")
                    .font(.headline)
                Button("取消并退出登录", role: .destructive) {
                    Task { await sync.logout() }
                }
                .font(.footnote)
            }
            .padding(28)
            .background(PaperangColors.paper)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
        }
    }
}

struct SyncLoginView: View {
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
            PaperangColors.canvas.ignoresSafeArea()
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Text("THE LIFE STORE")
                        .font(.system(size: 32, weight: .black, design: .rounded))
                    Text("TODAY · SYNCED")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .tracking(3)
                        .foregroundStyle(PaperangColors.mutedInk)
                }
                .padding(.bottom, 28)

                VStack(spacing: 14) {
                    TextField("用户名", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .username)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .password }
                    SecureField("密码", text: $password)
                        .textContentType(.password)
                        .focused($focusedField, equals: .password)
                        .submitLabel(.go)
                        .onSubmit { submit() }
                }
                .textFieldStyle(.roundedBorder)

                Button(action: submit) {
                    Group {
                        if isSubmitting {
                            ProgressView().tint(.white)
                        } else {
                            Text("登录并开始同步")
                                .font(.headline.weight(.semibold))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(PaperangColors.ink)
                .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.count < 8 || isSubmitting)
                .padding(.top, 20)

                Text("登录后，本机收据会切换为服务器上的共享收据。打印历史仍只保存在这台 iPhone。")
                    .font(.footnote)
                    .foregroundStyle(PaperangColors.mutedInk)
                    .multilineTextAlignment(.center)
                    .padding(.top, 16)
            }
            .padding(26)
            .background(PaperangColors.paper)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
            .padding(.horizontal, 24)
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

struct SyncAccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var sync: SyncCoordinator
    @State private var devices: [DevicePayload] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var revokeTarget: DevicePayload?
    @State private var showLogoutConfirmation = false

    var body: some View {
        NavigationStack {
            List {
                Section("账号") {
                    LabeledContent("用户名", value: sync.username ?? "—")
                    Button("退出登录", role: .destructive) {
                        showLogoutConfirmation = true
                    }
                }

                Section("已授权设备") {
                    if isLoading {
                        HStack {
                            ProgressView()
                            Text("正在读取设备…")
                        }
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
                                    Text(device.isCurrent ? "当前设备" : "最近同步：\(shortDate(device.lastSeenAt))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if !device.isCurrent {
                                    Button("撤销", role: .destructive) {
                                        revokeTarget = device
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("同步账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await loadDevices() }
            .refreshable { await loadDevices() }
            .alert("撤销这台设备？", isPresented: Binding(
                get: { revokeTarget != nil },
                set: { if !$0 { revokeTarget = nil } }
            ), presenting: revokeTarget) { device in
                Button("撤销", role: .destructive) {
                    Task { await revoke(device) }
                }
                Button("取消", role: .cancel) {}
            } message: { device in
                Text("\(device.deviceName) 将无法继续访问服务器上的收据；设备上已有的本地内容不会被远程删除。")
            }
            .alert("退出登录？", isPresented: $showLogoutConfirmation) {
                Button("退出并清除本地收据", role: .destructive) {
                    Task { await sync.logout() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("服务器数据不会删除；本机收据副本和待上传修改会被清除。")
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
