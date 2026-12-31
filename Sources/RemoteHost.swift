import Foundation
import Security

struct Session: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let agent: String
    let archived: Bool
    let project: String?
}

struct HostProject: Decodable, Identifiable {
    let id, title: String
    let agents: [String]
}

struct SteeringReceipt: Decodable, Identifiable {
    let id, text, state: String
}

struct Turn: Decodable, Identifiable {
    let steerable: Bool?
    let steering: [SteeringReceipt]?
    let questions: [AgentQuestion]?
    let progress: TurnProgress?
    let id: String
    let state: String
    let prompt: String
    let output: String
    let error: String?
    let approval: String?
    let approval_details: String?
    let decision: Bool?
    let files: [AttachmentInfo]?
    let memories: [NoteRef]?
}

struct Event: Decodable { let seq: Int64; let kind: String; let text: String }
struct Approval: Decodable, Identifiable {
    let id: String
    let state: String
    let details: String
    let kind: String
}
struct Entry: Decodable { let name: String; let directory: Bool }
struct Access: Decodable {
    let files, write_files, git, git_write, worktrees, terminal: Bool
}
struct HostStatus: Decodable {
    let agents: [String]
    let agent_details: [AgentProfile]?
    let role: String
    let cursor: Int64
    let access: [String: Access]
    let projects: [HostProject]?
    let project_access: [String: Access]?
    let managed_project_access: Bool?
    let configured_projects: [String]?

    func workspaceAvailable(_ session: Session) -> Bool {
        guard let id = session.project, !id.isEmpty else { return true }
        return projects?.contains { $0.id == id && $0.agents.contains(session.agent) } == true
    }

    func workspaceAccess(_ session: Session) -> Access? {
        guard workspaceAvailable(session) else { return nil }
        guard let id = session.project, !id.isEmpty else { return access[session.agent] }
        if configured_projects?.contains(id) ?? (managed_project_access == true) {
            return project_access?[id]
        }
        return access[session.agent]
    }
}
struct RemoteError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
private struct Envelope<T: Decodable>: Decodable { let data: T }

private final class Trust: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let anchor: SecCertificate?
    let identity: SecIdentity?

    init(ca: Data?, device: Data?, passphrase: String) throws {
        if let ca, let device {
            guard let root = SecCertificateCreateWithData(nil, ca as CFData) else {
                throw URLError(.serverCertificateUntrusted)
            }
            var items: CFArray?
            let options = [kSecImportExportPassphrase as String: passphrase] as CFDictionary
            guard SecPKCS12Import(device as CFData, options, &items) == errSecSuccess,
                  let item = (items as? [[String: Any]])?.first,
                  let value = item[kSecImportItemIdentity as String] else {
                throw URLError(.clientCertificateRejected)
            }
            identity = (value as! SecIdentity)
            anchor = root
        } else {
            guard ca == nil && device == nil else { throw URLError(.clientCertificateRequired) }
            identity = nil
            anchor = nil
        }
        super.init()
    }

    // A pair ticket and bearer may only go to the exact origin the user chose.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let anchor {
            guard let trust = space.serverTrust,
                  SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
                  SecTrustEvaluateWithError(trust, nil) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else if space.authenticationMethod == NSURLAuthenticationMethodClientCertificate,
                  let identity, challenge.previousFailureCount == 0 {
            completionHandler(.useCredential, URLCredential(identity: identity, certificates: nil, persistence: .forSession))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

final class RemoteHost {
    private let url: URL
    private let token: String
    private let client: URLSession
    var addressLabel: String { (url.host ?? "") + (url.port.map { ":" + String($0) } ?? "") }

    init(address: String, token: String, ca: Data?, device: Data?, passphrase: String) throws {
        guard let origin = URL(string: address), origin.scheme == "https", origin.host != nil,
              origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil,
              ["", "/"].contains(origin.path) else { throw URLError(.badURL) }
        self.url = origin.appendingPathComponent("v1/call")
        self.token = token
        let trust = try Trust(ca: ca, device: device, passphrase: passphrase)
        client = URLSession(configuration: .ephemeral, delegate: trust, delegateQueue: nil)
    }

    deinit { client.invalidateAndCancel() }

    func send(_ method: String, _ values: [String: Any] = [:]) async throws -> Data {
        var body = values
        body["method"] = method
        return try await post(body, pair: false)
    }

    func enroll(_ invite: Pairing, name: String) async throws -> DeviceKey {
        let data = try await post(["id": invite.id, "code": invite.code, "name": name], pair: true)
        return try JSONDecoder().decode(Envelope<DeviceKey>.self, from: data).data
    }

    private func post(_ body: [String: Any], pair: Bool) async throws -> Data {
        let endpoint = pair ? url.deletingLastPathComponent().appendingPathComponent("pair") : url
        var request = URLRequest(url: endpoint, timeoutInterval: 35)
        request.httpMethod = "POST"
        if !pair { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch http.statusCode {
        case 200: break
        case 400: throw RemoteError("操作未被接受，请核对内容和当前版本。")
        case 401: throw RemoteError("设备尚未获准或凭据已失效。")
        case 403: throw RemoteError("此设备没有操作权限。")
        default: throw URLError(.badServerResponse)
        }
        return data
    }

    func call<T: Decodable>(_ method: String, _ values: [String: Any] = [:]) async throws -> T {
        let data = try await send(method, values)
        return try JSONDecoder().decode(Envelope<T>.self, from: data).data
    }
}
