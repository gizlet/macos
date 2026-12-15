import Darwin
import Foundation
import GizletCore
import Testing

@Suite("LanClient")
struct LanClientTests {
    @Test("decodes GizletAccount id alongside existing fields")
    func accountDecodesOptionalID() throws {
        let withID = Data(#"{"user":{"id":"u_42","name":"Alice","handle":"alice"}}"#.utf8)
        let a = try JSONDecoder().decode(GizletAccount.self, from: withID)
        #expect(a.id == "u_42")
        #expect(a.handle == "alice")

        let withoutID = Data(#"{"user":{"name":"Bob","handle":"bob"}}"#.utf8)
        let b = try JSONDecoder().decode(GizletAccount.self, from: withoutID)
        #expect(b.id == nil)
        #expect(b.name == "Bob")
    }

    @Test("talks NDJSON over a Unix domain socket and maps peer lan_key -> IPv4")
    func talksOverUnixSocket() throws {
        // Keep socket path well under Darwin's 104-byte sockaddr_un.sun_path limit.
        let dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("gl-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockPath = dir.appendingPathComponent("l.sock").path

        let srv = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(srv >= 0)
        defer { Darwin.close(srv) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(sockPath.utf8)
        let maxSunPath = MemoryLayout.size(ofValue: addr.sun_path) - 1
        #expect(bytes.count <= maxSunPath)
        guard bytes.count <= maxSunPath else { return }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(srv, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        #expect(bindRes == 0)
        #expect(Darwin.listen(srv, 4) == 0)

        let ready = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            ready.signal()
            for _ in 0..<2 {
                let conn = Darwin.accept(srv, nil, nil)
                guard conn >= 0 else { break }
                defer { Darwin.close(conn) }
                var buf = [UInt8](repeating: 0, count: 4096)
                let n = Darwin.read(conn, &buf, buf.count)
                let req = String(decoding: buf[0..<max(0, n)], as: UTF8.self)
                let reply: String
                if req.contains("\"auth_sync\"") {
                    reply = #"{"ok":true,"signed_in":true,"dashboard_port":7780,"mode":"host","state":"running","gateway_id":"gw_1","gateway_name":"Club","ipv4":"10.199.0.1","shared":true,"peers":[{"ip":"10.199.0.4","hostname":"r36s","user_id":"u_1","lan_key":"deadbeef","path":"p2p","rtt_ms":12,"is_host":false}]}"# + "\n"
                } else {
                    reply = #"{"ok":true,"token":"tok123","port":7780,"url":"http://127.0.0.1:7780/auth/launch?token=tok123"}"# + "\n"
                }
                _ = reply.utf8.withContiguousStorageIfAvailable { ptr in
                    Darwin.write(conn, ptr.baseAddress, ptr.count)
                }
            }
        }
        ready.wait()

        let client = LanClient(socketPath: sockPath, timeoutSeconds: 3)
        let st = try client.authSync(token: "secret", apiBase: "https://gizlet.io", userID: "u_1", handle: "alice")
        #expect(st.signedIn)
        #expect(st.mode == "host")
        #expect(st.gatewayName == "Club")
        #expect(st.peerAddressesByLanKey == ["deadbeef": "10.199.0.4"])

        let launch = try client.dashboardToken()
        #expect(launch.token == "tok123")
        #expect(launch.url == "http://127.0.0.1:7780/auth/launch?token=tok123")
    }
}
