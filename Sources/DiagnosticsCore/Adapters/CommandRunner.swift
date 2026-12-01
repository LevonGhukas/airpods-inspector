import Foundation

public enum AdapterError: Error, LocalizedError, Sendable {
    case commandFailed(command: String, status: Int32, stderr: String)
    case timedOut(command: String, seconds: TimeInterval)
    case launchFailed(command: String, reason: String)
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case let .commandFailed(command, status, stderr):
            "\(command) exited with status \(status): \(stderr.prefix(300))"
        case let .timedOut(command, seconds):
            "\(command) did not finish within \(Int(seconds)) s"
        case let .launchFailed(command, reason):
            "Could not launch \(command): \(reason)"
        case let .unavailable(reason):
            reason
        }
    }
}

/// Abstraction over running a command-line tool, so adapters can be tested with canned output.
public protocol CommandRunning: Sendable {
    func run(_ executable: String, arguments: [String], timeout: TimeInterval) throws -> Data
}

/// Runs a process directly (no shell, so arguments are never re-interpreted) and returns stdout.
public struct ProcessCommandRunner: CommandRunning {
    public init() {}

    public func run(_ executable: String, arguments: [String], timeout: TimeInterval) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
        } catch {
            throw AdapterError.launchFailed(command: executable, reason: error.localizedDescription)
        }

        // Read both pipes concurrently: if either pipe buffer fills up while we wait on the other,
        // the child process blocks forever (a classic Process deadlock).
        let group = DispatchGroup()
        let output = DataBox()
        let errorOutput = DataBox()
        group.enter()
        DispatchQueue.global().async {
            output.set(stdout.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            errorOutput.set(stderr.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        if group.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            throw AdapterError.timedOut(command: executable, seconds: timeout)
        }
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw AdapterError.commandFailed(
                command: executable,
                status: process.terminationStatus,
                stderr: String(decoding: errorOutput.get(), as: UTF8.self)
            )
        }
        return output.get()
    }
}

/// Small lock-protected box so background readers can hand data back safely.
private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ value: Data) { lock.withLock { data = value } }
    func get() -> Data { lock.withLock { data } }
}
