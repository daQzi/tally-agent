import Darwin
import Foundation

package enum AgentHookSocketReader {
    package static func readLine(from clientFD: Int32, timeout: DispatchTimeInterval = .milliseconds(150)) -> Data {
        // The helper may already have closed the socket. Drain buffered data even on POLLHUP;
        // changing socket options after the peer exits can fail before our first read on Darwin.
        var client = pollfd(fd: clientFD, events: Int16(POLLIN), revents: 0)
        let deadline = DispatchTime.now() + timeout
        // A 64 KiB stdin payload is escaped again in the NDJSON envelope.
        let maxBytes = 6 * 65_536 + 4096
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while data.count < maxBytes {
            let now = DispatchTime.now().uptimeNanoseconds
            // Limit time spent waiting, not time draining bytes that already arrived.
            let remaining = now < deadline.uptimeNanoseconds
                ? Int32((deadline.uptimeNanoseconds - now + 999_999) / 1_000_000) : 0
            let ready = Darwin.poll(&client, 1, remaining)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { break }
            let chunk = Darwin.recv(clientFD, &buf, min(buf.count, maxBytes - data.count), MSG_DONTWAIT)
            if chunk > 0 {
                data.append(contentsOf: buf[0..<chunk])
                if buf[0..<chunk].contains(0x0a) { break }
            } else if chunk < 0 && remaining > 0 && (errno == EAGAIN || errno == EINTR) {
                continue
            } else {
                break
            }
        }
        return data
    }
}
