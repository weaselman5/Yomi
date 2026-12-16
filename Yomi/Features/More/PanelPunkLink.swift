import SwiftUI
import Network
import CryptoKit
#if os(iOS)
import GRDB
#endif

// Wire format uses the extension's source number and original path on both
// platforms. Device-local database IDs and file paths must never be reused.
nonisolated struct PunkTransfer: Codable, Sendable {
    struct Book: Codable, Sendable {
        let source, path, title: String
        let cover: String?
        let saved, favorite: Bool
        let categories: [String]
        let status, notes: String?
        var customCover: Data?
        var logo: Data?
        var chapters: [Position]
    }
    struct Position: Codable, Sendable {
        let path, name: String
        let number: Double?
        let page: Int
        let completed: Bool
        let when: Date
        var fraction: Double?
    }
    var books: [Book] = []
    var tokens: [String: String] = [:]
    var preferences: [String: String] = [:]
    var skipped = 0
    var wantsProgress = false
    var notice = ""
}

@MainActor final class PunkLink: ObservableObject {
    @Published var status = ""
    @Published var code = ""
    @Published var ready = false
    @Published var peers: [NWEndpoint] = []
    var receive: ((PunkTransfer) async throws -> PunkTransfer)?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var timeout: Task<Void, Never>?
    private var secret: SymmetricKey?
    private var generation = UUID()
    private var server = false
    private var approved = false
    static let service = "_ppbooks._tcp"
    static let maximum = 64 * 1024 * 1024
    enum LinkError: Error { case invalid, tooLarge }

    func stop(_ message: String = "") {
        generation = UUID()
        timeout?.cancel()
        listener?.cancel()
        browser?.cancel()
        connection?.cancel()
        listener = nil
        browser = nil
        connection = nil
        peers = []
        code = ""
        secret = nil
        ready = false
        approved = false
        status = message
    }

    func start(server: Bool) {
        stop()
        self.server = server
        let session = generation
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            self?.stop("Pairing expired. Start again.")
        }
        if server {
            do {
                let host = try NWListener(using: .tcp)
                listener = host
                host.service = NWListener.Service(name: "PanelPunk TV " + String(Int.random(in: 1000...9999)), type: Self.service)
                status = "On your phone, open Settings → Apple TV and select " + (host.service?.name ?? "PanelPunk TV") + "."
                host.newConnectionHandler = { [weak self] client in
                    Task { @MainActor in
                        guard let self, self.generation == session, self.connection == nil else { client.cancel(); return }
                        self.connect(client)
                    }
                }
                host.stateUpdateHandler = { [weak self] state in
                    if case .failed = state {
                        Task { @MainActor in
                            if self?.generation == session { self?.stop("Could not advertise. Check Local Network access.") }
                        }
                    }
                }
                host.start(queue: .main)
            } catch { stop("Unable to start local pairing.") }
        } else {
            status = "Open Settings → Connect iPhone on your Apple TV. Use the same network and allow Local Network access."
            let scan = NWBrowser(for: .bonjour(type: Self.service, domain: nil), using: .tcp)
            browser = scan
            scan.browseResultsChangedHandler = { [weak self] results, _ in
                let devices = results.map(\.endpoint)
                Task { @MainActor in
                    guard self?.generation == session, self?.connection == nil else { return }
                    self?.peers = devices
                }
            }
            scan.start(queue: .main)
        }
    }

    func connect(_ client: NWConnection) {
        guard connection == nil else { return }
        connection = client
        browser?.cancel()
        peers = []
        status = "Connecting…"
        client.start(queue: .main)
        run {
            // A new key for every attempt. Both users must compare a code
            // derived independently from the shared secret before any upload.
            let own = Curve25519.KeyAgreement.PrivateKey()
            try await self.send(own.publicKey.rawRepresentation)
            let other = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: await self.read(32))
            let shared = try own.sharedSecretFromKeyAgreement(with: other)
            let salt = Data("PanelPunk LAN v1".utf8)
            self.secret = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("data".utf8), outputByteCount: 32)
            let check = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("compare".utf8), outputByteCount: 6)
            self.code = check.withUnsafeBytes { bytes in
                bytes.map { String(format: "%02X", $0) }.joined().enumerated().map { i,c in
                    (i > 0 && i % 4 == 0 ? " " : "") + String(c)
                }.joined()
            }
            self.status = "Check that both screens show this code. Cancel if different."
            if self.server {
                self.ready = true
            } else {
                _ = try await self.packet("approved")
                self.ready = true
            }
        }
    }

    func accept() {
        guard server, ready, !approved else { return }
        approved = true
        ready = false
        status = "Confirm Send on your iPhone."
        run {
            try await self.write(PunkTransfer(), "approved")
            let request = try await self.packet("library")
            guard let receive = self.receive else { throw LinkError.invalid }
            self.status = "Merging library…"
            let reply = try await receive(request)
            try await self.write(reply, "receipt")
            self.stop(reply.notice)
        }
    }

    func submit(_ prepare: @escaping () async throws -> PunkTransfer) {
        guard !server, ready, !approved else { return }
        approved = true
        ready = false
        status = "Sending library…"
        run {
            let request = try await prepare()
            try await self.write(request, "library")
            let reply = try await self.packet("receipt")
            var message = reply.notice
            if request.wantsProgress, let receive = self.receive {
                message += " " + (try await receive(reply)).notice
            }
            self.stop(message)
        }
    }

    private func run(_ body: @escaping @MainActor () async throws -> Void) {
        let current = generation
        Task {
            do { try await body() }
            catch {
                guard current == generation else { return }
                stop((error as? LinkError) == .tooLarge ? "Transfer exceeds 64 MB. Turn off custom artwork and try again." :
                     "Transfer interrupted. Check both devices, then reconnect.")
            }
        }
    }

    private func send(_ bytes: Data) async throws {
        guard let client = connection else { throw LinkError.invalid }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            client.send(content: bytes, completion: .contentProcessed { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            })
        }
        guard client === connection else { throw LinkError.invalid }
    }

    private func read(_ count: Int) async throws -> Data {
        guard let client = connection, count > 0, count <= Self.maximum else { throw LinkError.invalid }
        var bytes = Data()
        while bytes.count < count {
            let limit = min(count - bytes.count, 128 * 1024)
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                client.receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, _, _ in
                    if let data, !data.isEmpty { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: LinkError.invalid) }
                }
            }
            guard client === connection else { throw LinkError.invalid }
            bytes.append(chunk)
        }
        return bytes
    }

    private func write(_ payload: PunkTransfer, _ label: String) async throws {
        guard let secret else { throw LinkError.invalid }
        let bytes = try JSONEncoder().encode(payload)
        guard bytes.count < Self.maximum - 32 else { throw LinkError.tooLarge }
        let sealed = try ChaChaPoly.seal(bytes, using: secret, authenticating: Data(label.utf8)).combined
        try await send(withUnsafeBytes(of: UInt32(sealed.count).bigEndian) { Data($0) })
        try await send(sealed)
    }

    private func packet(_ label: String) async throws -> PunkTransfer {
        guard let secret else { throw LinkError.invalid }
        let size = try await read(4).reduce(0) { $0 * 256 + Int($1) }
        let box = try ChaChaPoly.SealedBox(combined: await read(size))
        let data = try ChaChaPoly.open(box, using: secret, authenticating: Data(label.utf8))
        return try JSONDecoder().decode(PunkTransfer.self, from: data)
    }
}
