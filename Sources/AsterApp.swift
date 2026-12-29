import SwiftUI
import UniformTypeIdentifiers

@main
struct AsterApp: App {
    var body: some Scene {
        WindowGroup { ConnectionView().tint(Color.aster) }
    }
}

struct ConnectionView: View {
    @State private var address = ""
    @State private var token = ""
    @State private var passphrase = ""
    @State private var host: RemoteHost?
    @State private var ca: Data?
    @State private var device: Data?
    @State private var importing = false
    @State private var choosingRoot = false
    @State private var error = ""
    @State private var link = ""
    @State private var name = ""
    @State private var pairing = false
    @State private var certificates = false
    @State private var invitation: Pairing?
    @State private var confirm = false
    @State private var fingerprint = ""
    @State private var saved = [String]()

    private func login(_ origin: String, savedKey: Bool) {
        Task {
            do {
                let bearer = savedKey ? try Devices.read(origin) : token
                let client = try RemoteHost(address: origin, token: bearer, ca: savedKey ? nil : ca,
                                            device: savedKey ? nil : device, passphrase: savedKey ? "" : passphrase)
                let _: HostStatus = try await client.call("status")
                host = client
                passphrase = ""
                token = ""
                device = nil
                ca = nil
                error = ""
                link = ""
                fingerprint = ""
            } catch { self.error = error.localizedDescription }
        }
    }
    private func pair() {
        guard let invite = invitation else { return }
        Task {
            do {
                let client = try RemoteHost(address: invite.origin, token: "", ca: nil, device: nil, passphrase: "")
                let key = try await client.enroll(invite, name: name)
                try Devices.save(invite.origin, token: key.token)
                saved = Devices.list()
                pairing = false
                fingerprint = key.fingerprint
                invitation = nil
                link = ""
                error = ""
            } catch { self.error = error.localizedDescription }
        }
    }
    var body: some View {
        NavigationStack {
            if let host {
                SessionsView(host: host).toolbar {
                    Button("断开") { self.host = nil }
                }
            } else {
                Form {
                    Section {
                        VStack(alignment: .leading, spacing: 22) {
                            AsterHeader()
                            Picker("连接方式", selection: $pairing) {
                                Text("令牌登录").tag(false)
                                Text("邀请配对").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: pairing) { _, _ in
                                link = ""
                                token = ""
                                error = ""
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    }.listRowBackground(Color.clear)
                    if !error.isEmpty { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                    if !fingerprint.isEmpty {
                        Section("请在桌面核对指纹并授权") {
                            Text(fingerprint).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    if !saved.isEmpty && !pairing {
                        Section("已配对主机") {
                            ForEach(saved, id: \.self) { origin in
                                Button { login(origin, savedKey: true) } label: { Label(origin, systemImage: "server.rack") }
                                    .swipeActions {
                                        Button("移除本地凭据", role: .destructive) {
                                            Devices.remove(origin)
                                            saved = Devices.list()
                                        }
                                    }
                            }
                        }
                    }
                    Section {
                        Label {
                            TextField(pairing ? "备用 HTTPS 地址（可选）" : "HTTPS 服务器或中继地址", text: $address)
                                .accessibilityIdentifier("origin").keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        } icon: { Image(systemName: "server.rack").foregroundStyle(.tint) }
                        if pairing {
                            SecureField("粘贴 aster://pair 邀请", text: $link)
                            TextField("设备名称", text: $name)
                            Button("申请配对") {
                                do {
                                    invitation = try Pairing(link: link, fallback: address)
                                    confirm = true
                                } catch { self.error = "请检查邀请链接" }
                            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || link.isEmpty)
                        } else {
                            Label {
                                SecureField("访问令牌", text: $token).accessibilityIdentifier("bearer")
                            } icon: { Image(systemName: "key").foregroundStyle(.tint) }
                            Button { login(address, savedKey: false) } label: {
                                Text("连接工作区").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(address.isEmpty || token.isEmpty).accessibilityIdentifier("connect")
                        }
                    } footer: {
                        Text(pairing ? "先在桌面生成邀请。只有邀请中缺少主机时才需要填写备用地址。" : "没有访问令牌？可以使用桌面生成的邀请配对。")
                    }
                    if !pairing {
                        Section {
                            DisclosureGroup(isExpanded: $certificates) {
                                Button(ca == nil ? "选择服务器 CA（DER）" : "更换服务器 CA") {
                                    choosingRoot = true
                                    importing = true
                                }
                                Button(device == nil ? "选择设备证书（PKCS#12）" : "更换设备证书") {
                                    choosingRoot = false
                                    importing = true
                                }
                                SecureField("证书密码", text: $passphrase)
                                if ca != nil || device != nil {
                                    Button("清除当前证书", role: .destructive) {
                                        ca = nil
                                        device = nil
                                        passphrase = ""
                                    }
                                }
                            } label: { Label("证书中继", systemImage: "lock.shield") }
                        }
                    }
                }.navigationBarTitleDisplayMode(.inline).task { saved = Devices.list() }
                .onChange(of: address) { _, _ in
                    token = ""
                    ca = nil
                    device = nil
                    passphrase = ""
                    error = ""
                }
                .alert("确认配对主机", isPresented: $confirm) {
                    Button("取消", role: .cancel) {}
                    Button("提交") { pair() }
                } message: { Text(invitation?.origin ?? "") }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                    let requestedOrigin = address
                    let root = choosingRoot
                    Task {
                        do {
                            let file = try result.get()
                            let data = try await NativeFile.read(file, limit: 1_048_576)
                            guard requestedOrigin == address else { return }
                            if root { ca = data } else { device = data }
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
    }
}
