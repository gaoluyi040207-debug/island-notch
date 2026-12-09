import Darwin
import Foundation
import IslandShared

/// Unix-domain socket listener. Each connection carries one newline-terminated WireEnvelope.
/// Blocking envelopes keep the connection open until `respond` is called or the bridge disconnects.
final class SocketServer {
    final class Connection {
        let fd: Int32
        private var closed = false
        private let lock = NSLock()
        fileprivate var hangupSource: DispatchSourceRead?
        var onHangup: (() -> Void)?

        init(fd: Int32) { self.fd = fd }

        func respond(stdout: String) {
            lock.lock(); defer { lock.unlock() }
            guard !closed else { return }
            var data = (try? JSONEncoder().encode(WireResponse(stdout: stdout))) ?? Data("{}".utf8)
            data.append(0x0A)
            data.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = write(fd, raw.baseAddress! + off, raw.count - off)
                    if n <= 0 { break }
                    off += n
                }
            }
            closeLocked()
        }

        func close() { lock.lock(); closeLocked(); lock.unlock() }

        private func closeLocked() {
            guard !closed else { return }
            closed = true
            if let src = hangupSource {
                // Dispatch requires the fd to stay open until the source's cancel handler runs.
                src.cancel()
            } else {
                Darwin.close(fd)
            }
        }

        var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }
    }

    private var listenFD: Int32 = -1
    private let queue = DispatchQueue(label: "island.socket", attributes: .concurrent)
    var onEnvelope: ((WireEnvelope, Connection) -> Void)?

    func start() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: IslandPaths.runDir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let path = IslandPaths.socket.path
        unlink(path)

        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            _ = path.withCString { strncpy(buf.baseAddress!.assumingMemoryBound(to: CChar.self), $0, buf.count - 1) }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(listenFD, 64) == 0 else { throw POSIXError(.EADDRINUSE) }
        chmod(path, 0o600)

        let fd = listenFD
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { if errno == EINTR { continue }; break }
                var nosig: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
                self?.queue.async { self?.handle(client) }
            }
        }
    }

    private func handle(_ fd: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16384)
        while !buffer.contains(0x0A) {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.count > 8 * 1024 * 1024 { break }
        }
        let lineEnd = buffer.firstIndex(of: 0x0A) ?? buffer.endIndex
        guard let env = try? JSONDecoder().decode(WireEnvelope.self, from: buffer[..<lineEnd]) else {
            Darwin.close(fd); return
        }
        let conn = Connection(fd: fd)
        if env.expectsResponse {
            // Detect the bridge going away (user answered in the terminal, agent interrupted…).
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            src.setEventHandler { [weak conn] in
                guard let conn else { return }
                var probe: UInt8 = 0
                let n = recv(fd, &probe, 1, MSG_PEEK | MSG_DONTWAIT)
                if n == 0 || (n < 0 && errno != EAGAIN) {
                    let cb = conn.onHangup
                    conn.close()
                    DispatchQueue.main.async { cb?() }
                }
            }
            src.setCancelHandler { Darwin.close(fd) }
            conn.hangupSource = src
            src.resume()
        }
        DispatchQueue.main.async { [weak self] in
            self?.onEnvelope?(env, conn)
            if !env.expectsResponse { conn.close() }
        }
    }

    func stop() {
        if listenFD >= 0 { Darwin.close(listenFD); listenFD = -1 }
        unlink(IslandPaths.socket.path)
    }
}
