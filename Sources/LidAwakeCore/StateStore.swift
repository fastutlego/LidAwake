import Foundation

public struct StateStore: Sendable {
    private let paths: Paths

    public init(paths: Paths) { self.paths = paths }

    /// Lock-free read. Missing or corrupt file yields an empty `State`.
    public func read() -> State {
        guard let data = try? Data(contentsOf: paths.state) else { return State() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode(State.self, from: data)) ?? State()
    }

    /// Read-modify-write under an exclusive flock; the write is atomic via rename(2).
    public func update<T>(_ body: (inout State) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: paths.base, withIntermediateDirectories: true)

        let fd = open(paths.lock.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        let deadline = Date().addingTimeInterval(2)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            guard errno == EWOULDBLOCK else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if Date() >= deadline { throw POSIXError(.ETIMEDOUT) }
            usleep(5_000)
        }
        defer { flock(fd, LOCK_UN) }

        var state = read()
        let result = try body(&state)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(state)

        let tmp = paths.base.appendingPathComponent("state.json.tmp.\(UUID().uuidString)")
        do {
            try data.write(to: tmp)
            if rename(tmp.path, paths.state.path) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        return result
    }
}
