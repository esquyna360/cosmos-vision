import Foundation

typealias JSON = [String: Any]

struct AgentError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }

final class SocketServer {
    let path: String
    let handle: (String, JSON) throws -> Any
    private let work = DispatchQueue(label: "cosmosvision.work")

    init(path: String, handle: @escaping (String, JSON) throws -> Any) {
        self.path = path
        self.handle = handle
    }

    func start() throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir, 0o700)
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AgentError("socket falhou") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw AgentError("caminho do socket longo demais") }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else { throw AgentError("bind falhou: \(String(cString: strerror(errno)))") }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0 else { throw AgentError("listen falhou") }

        Thread.detachNewThread { [self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { continue }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                Thread.detachNewThread { self.serve(client) }
            }
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var buffer = Data()
        var seenHalt = Halt.generation
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(client, &chunk, chunk.count)
            if n <= 0 { return }
            buffer.append(chunk, count: n)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                let reply = respond(to: line, seenHalt: &seenHalt)
                var out = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{\"ok\":false,\"error\":\"resposta inválida\"}".utf8)
                out.append(0x0A)
                let written = out.withUnsafeBytes { write(client, $0.baseAddress, out.count) }
                if written < 0 { return }
            }
        }
    }

    private func respond(to line: Data, seenHalt: inout Int) -> JSON {
        guard let request = (try? JSONSerialization.jsonObject(with: line)) as? JSON,
              let cmd = request["cmd"] as? String else {
            return ["ok": false, "error": "pedido inválido"]
        }
        let id = request["id"] ?? NSNull()
        let args = request["args"] as? JSON ?? [:]
        let started = now()
        if cmd == "utterance" || cmd == "halt" {
            do {
                let result = try handle(cmd, args)
                return ["id": id, "ok": true, "result": result, "ms": round((now() - started) * 10) / 10]
            } catch {
                return ["id": id, "ok": false, "error": "\(error)"]
            }
        }
        let turn = Halt.generation
        if cmd == "resume" {
            seenHalt = turn
            return ["id": id, "ok": true, "result": ["resumed": true], "ms": 0]
        }
        if cmd == "act", seenHalt != turn {
            seenHalt = turn
            if Halt.recent { return ["id": id, "ok": false, "error": "\(HaltError())", "ms": 0] }
        }
        return work.sync {
            Halt.begin(cmd, generation: turn)
            defer { Halt.end(cmd) }
            do {
                let result = try handle(cmd, args)
                return ["id": id, "ok": true, "result": result, "ms": round((now() - started) * 10) / 10]
            } catch {
                if error is HaltError { seenHalt = Halt.generation }
                return ["id": id, "ok": false, "error": "\(error)", "ms": round((now() - started) * 10) / 10]
            }
        }
    }
}
