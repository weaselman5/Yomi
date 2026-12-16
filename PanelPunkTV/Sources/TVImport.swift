import SwiftUI
import CryptoKit
import Network
import CoreImage
import ImageIO

// Short-lived local receiver. A different key is displayed for every session.
// Nothing on the TV can be downloaded through the listener.
@MainActor final class TVReceiver: ObservableObject {
    @Published var qr: UIImage?
    @Published var message = ""
    @Published var pending: Data?
    private var listener: NWListener?
    private var clients: [UUID:NWConnection] = [:]
    private var key = SymmetricKey(size: .bits256)
    private var path = ""
    private var page = Data()
    private var expiry: Task<Void,Never>?
    static let limit = 16 * 1024 * 1024 + 28

    static func address() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return nil }
        defer { freeifaddrs(first) }
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let addr = item.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: item.pointee.ifa_name).hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }

    static func makeQR(_ text: String) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        guard let result = filter.outputImage,
              let cg = CIContext().createCGImage(result, from: result.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    func start(cover: Bool) {
        stop()
        pending = nil
        key = SymmetricKey(size: .bits256)
        path = cover ? "/cover" : "/library"
        message = "Starting local import…"
        guard let address = Self.address(),
              let resource = Bundle.main.url(forResource: "transfer", withExtension: "txt"),
              let script = try? String(contentsOf: resource, encoding: .utf8),
              let server = try? NWListener(using: .tcp) else {
            message = "Connect Apple TV to your home network and try again."
            return
        }
        let description = cover ? "Choose a cover image." : "Choose your Yomi Backup JSON. Only BatCave and XOXO titles, categories and reading history will be sent to the TV."
        page = Data("""
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>PanelPunk TV</title><style>body{background:#101114;color:white;font:18px system-ui;max-width:28rem;margin:12vh auto;padding:1.6rem}input,button{font:inherit;padding:16px 0;max-width:100%}button{display:block;background:#c91636;color:white;border:0;border-radius:18px;padding:16px 24px;margin-top:20px;font-weight:bold}</style>
        <h1>PanelPunk TV</h1><p>\(description)</p>
        <input type="file" accept="\(cover ? "image/png,image/jpeg,image/webp" : ".json,application/json")">
        <button>Send to Apple TV</button><script>\(script)</script>
        """.utf8)
        listener = server
        server.stateUpdateHandler = { [weak self, weak server] state in
            Task { @MainActor in
                guard let self, let server, server === self.listener else { return }
                switch state {
                case .ready:
                    guard let port = server.port else { return }
                    let fragment = self.key.withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
                    self.qr = Self.makeQR("http://\(address):\(port.rawValue)\(self.path)#\(fragment)")
                    self.message = self.qr == nil ? "Could not display the QR code." : "Scan with iPhone Camera on the same trusted network. The code expires in five minutes."
                case .failed:
                    self.stop()
                    self.message = "Check Local Network permission for PanelPunk."
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self, weak server] client in
            Task { @MainActor in
                guard let self, let server, server === self.listener, self.clients.count < 3 else { client.cancel(); return }
                let id = UUID()
                self.clients[id] = client
                client.start(queue: .main)
                self.read(id)
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(45))
                    self?.clients.removeValue(forKey: id)?.cancel()
                }
            }
        }
        server.start(queue: .main)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            self?.stop()
            self?.message = "Code expired. Restart to generate another."
        }
    }

    private func read(_ id: UUID, _ bytes: Data = Data(), body: Range<Int>? = nil) {
        guard let client = clients[id] else { return }
        client.receive(minimumIncompleteLength: 1, maximumLength: 131072) { [weak self] chunk,_,_,_ in
            Task { @MainActor in
                guard let self, self.clients[id] != nil else { return }
                guard let chunk, !chunk.isEmpty else { self.reply(id, ok: false); return }
                var data = bytes
                data.append(chunk)
                var range = body
                if range == nil {
                    guard let split = data.range(of: Data("\r\n\r\n".utf8)) else {
                        if data.count < 16384 { self.read(id, data) } else { self.reply(id, ok: false) }
                        return
                    }
                    let header = String(decoding: data[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                    if header.first == "GET \(self.path) HTTP/1.1" { self.reply(id, ok: true, bytes: self.page); return }
                    guard header.first == "POST \(self.path) HTTP/1.1",
                          let field = header.first(where: { $0.lowercased().hasPrefix("content-length:") }),
                          let n = Int(field.dropFirst(15).trimmingCharacters(in: .whitespaces)), (28...Self.limit).contains(n)
                    else { self.reply(id, ok: false); return }
                    range = split.upperBound..<(split.upperBound + n)
                }
                guard let range else { return }
                if data.count < range.upperBound { self.read(id, data, body: range); return }
                guard data.count == range.upperBound, let box = try? ChaChaPoly.SealedBox(combined: data.subdata(in: range)),
                      let opened = try? ChaChaPoly.open(box, using: self.key) else { self.reply(id, ok: false); return }
                self.reply(id, ok: true)
                self.stop()
                self.pending = opened
                self.message = "Transfer received. Review before saving on this TV."
            }
        }
    }

    private func reply(_ id: UUID, ok: Bool, bytes: Data = Data()) {
        guard let client = clients.removeValue(forKey: id) else { return }
        let result = ok ? "200 OK" : "400 Bad Request"
        let header = "HTTP/1.1 \(result)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\nCache-Control: no-store\r\nContent-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'\r\nConnection: close\r\n\r\n"
        client.send(content: Data(header.utf8) + bytes, completion: .contentProcessed { _ in client.cancel() })
    }
    func stop() {
        expiry?.cancel()
        listener?.cancel()
        listener = nil
        clients.values.forEach { $0.cancel() }
        clients.removeAll()
        qr = nil
    }
}

struct TVImportView: View {
    var cover = false
    var artworkName = "Cover"
    let apply: (Data) throws -> String
    @StateObject private var receiver = TVReceiver()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var result: String?
    var body: some View {
        HStack(spacing: 90) {
            VStack(alignment: .leading, spacing: 28) {
                Text(cover ? "Custom " + artworkName : "Import from iPhone").font(TVType.heading)
                if !cover {
                    Text("Use Backup → Export Backup → Yomi Backup on your phone and save the JSON to Files.")
                    Text("Merge BatCave and XOXO comics, categories and progress. Existing TV entries are kept. Your phone stays unchanged.")
                        .font(TVType.metadata).foregroundStyle(.secondary)
                }
                Text(result ?? receiver.message).foregroundStyle(.primary)
                HStack {
                    if let bytes = receiver.pending, result == nil {
                        Button(cover ? "Use " + artworkName : "Merge on TV") {
                            do { result = try apply(bytes) } catch { result = error.localizedDescription }
                        }
                    } else if receiver.qr == nil && result == nil {
                        Button("Restart") { receiver.start(cover: cover) }
                    }
                    Button(result == nil ? "Cancel" : "Done") { dismiss() }
                }.buttonStyle(TVActionStyle())
            }.frame(maxWidth: 890, alignment: .leading)
            if let qr = receiver.qr {
                Image(uiImage: qr).renderingMode(.original).resizable().interpolation(.none)
                    .frame(width: 470, height: 470).padding(40).background(.white)
            } else if cover, let bytes = receiver.pending, let img = UIImage(data: bytes) {
                Image(uiImage: img).resizable().scaledToFit().frame(width: 380, height: 540)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black.ignoresSafeArea())
        .onAppear { receiver.start(cover: cover) }.onDisappear { receiver.stop() }
        .onChange(of: phase) { _, phase in if phase == .background { receiver.stop() } }
    }
}
