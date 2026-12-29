import SwiftUI
import UniformTypeIdentifiers
import CryptoKit
import ImageIO
import CoreTransferable

struct AttachmentInfo: Decodable {
    let name: String
    let mime: String
    let bytes: Int
    let sha256: String
}

struct Download: Decodable {
    let base64: String
    let sha256: String

    func verified(_ expected: String? = nil) throws -> Data {
        guard let data = Data(base64Encoded: base64), NativeFile.digest(data) == sha256,
              expected == nil || sha256 == expected else {
            throw RemoteError("文件校验失败。")
        }
        return data
    }
}

struct ExportFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var content: Data
    init(_ content: Data) { self.content = content }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw URLError(.cannotOpenFile) }
        content = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: content)
    }
}

struct NativeFile: Identifiable {
    let name: String
    let data: Data
    let hash: String
    let preview: CGImage?
    let excerpt: String
    var id: String { hash + name }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func read(_ url: URL, limit: Int = 4_194_304) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var data = Data()
            while let buffer = try handle.read(upToCount: 32_768), !buffer.isEmpty {
                guard data.count + buffer.count <= limit else {
                    throw RemoteError("文件过大，上限 \(limit / 1_048_576) MiB。")
                }
                data.append(buffer)
            }
            return data
        }.value
    }

    static func inspect(name: String, data: Data) throws -> NativeFile {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf8.count <= 240,
              ![".", ".."].contains(name),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil,
              !data.isEmpty, data.count <= 4_194_304 else {
            throw RemoteError("请检查文件名和大小，支持 4 MiB 以内的非空文件。")
        }
        var image: CGImage?
        var text = ""
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let type = CGImageSourceGetType(source) as String?,
           [UTType.png.identifier, UTType.jpeg.identifier].contains(type) {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int,
                  (1...8192).contains(w), (1...8192).contains(h), w * h <= 16_777_216 else {
                throw RemoteError("图片像素超限。")
            }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 520]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            guard image != nil else { throw RemoteError("图片无法解码。") }
        } else {
            guard data.count <= 262_144, !data.contains(0), let value = String(data: data, encoding: .utf8)
                else { throw RemoteError("请选择 PNG、JPEG 或不超过 256 KiB 的 UTF-8 文本。") }
            text = String(value.prefix(2600))
        }
        return NativeFile(name: name, data: data, hash: digest(data), preview: image, excerpt: text)
    }
}

struct PickedPhoto: Transferable {
    let file: NativeFile
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let data = try await NativeFile.read(received.file)
            let name = data.starts(with: [0x89, 0x50, 0x4e, 0x47]) ? "photo.png" : "photo.jpg"
            return try PickedPhoto(file: NativeFile.inspect(name: name, data: data))
        }
    }
}

struct NoteRef: Decodable, Equatable {
    let id: String
    let revision: Int64
    var json: [String: Any] { ["id": id, "revision": revision] }
}

struct Note: Identifiable, Decodable {
    let id: String
    let revision: Int64
    let scope: String
    let title: String
    let text: String
    var ref: NoteRef { NoteRef(id: id, revision: revision) }
    static func scopeName(_ value: String) -> String {
        ["session": "此会话", "project": "同项目", "host": "整台主机"][value] ?? value
    }
}

struct TurnDraft {
    var text = "" { didSet { if oldValue != text { key = UUID() } } }
    var files = [NativeFile]() { didSet { key = UUID() } }
    var notes = [Note]() { didSet { key = UUID() } }
    private(set) var key = UUID()
    var hasMaterial: Bool { !files.isEmpty || !notes.isEmpty }
    mutating func add(_ file: NativeFile) throws {
        guard !files.contains(where: { $0.id == file.id }) else { return }
        guard files.count < 8, files.reduce(file.data.count, { $0 + $1.data.count }) <= 4_194_304 else {
            throw RemoteError("每轮最多 8 个文件，合计不超过 4 MiB。")
        }
        if file.preview == nil {
            let size = files.filter { $0.preview == nil }.reduce(file.data.count) { $0 + $1.data.count }
            guard size <= 262_144 else { throw RemoteError("文本合计上限 256 KiB。") }
        }
        files.append(file)
    }
    func send(_ host: RemoteHost, session: String) async throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 65536 else {
            throw RemoteError("任务内容须在 1 到 65536 字节之间。")
        }
        var args: [String: Any] = ["session": session, "prompt": text, "id": key.uuidString.lowercased()]
        if hasMaterial {
            args["files"] = files.map { ["name": $0.name, "base64": $0.data.base64EncodedString(), "sha256": $0.hash] }
            args["memories"] = notes.map(\.ref.json)
        }
        _ = try await host.send(hasMaterial ? "compose" : "submit", args)
    }
}
