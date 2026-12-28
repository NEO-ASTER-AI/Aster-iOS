import Foundation
import Security

struct Session: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let agent: String
    let archived: Bool
}

struct Turn: Decodable, Identifiable {
    let id: String
    let state: String
    let prompt: String
    let output: String
    let error: String?
    let approval: String?
    let approval_details: String?
}

struct Event: Decodable { let seq: Int64 }
struct HostStatus: Decodable { let agents: [String] }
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

    init(address: String, token: String, ca: Data?, device: Data?, passphrase: String) throws {
        guard let origin = URL(string: address), origin.scheme == "https", origin.host != nil,
              origin.user == nil, origin.query == nil, origin.fragment == nil,
              ["", "/"].contains(origin.path) else { throw URLError(.badURL) }
        self.url = origin.appendingPathComponent("v1/call")
        self.token = token
        let trust = try Trust(ca: ca, device: device, passphrase: passphrase)
        client = URLSession(configuration: .ephemeral, delegate: trust, delegateQueue: nil)
    }

    deinit { client.invalidateAndCancel() }

    func send(_ method: String, _ values: [String: Any] = [:]) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 35)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = values
        body["method"] = method
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    func call<T: Decodable>(_ method: String, _ values: [String: Any] = [:]) async throws -> T {
        let data = try await send(method, values)
        return try JSONDecoder().decode(Envelope<T>.self, from: data).data
    }
}
