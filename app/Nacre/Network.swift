import Network
import SwiftUI

/// Whether this Mac has any network at all. A dead server on a working
/// network is noticed by ssh instead.
@MainActor
final class NetworkStatus: ObservableObject {
    static let shared = NetworkStatus()

    @Published private(set) var isDown = false
    private let monitor = NWPathMonitor()
    private var pending: Task<Void, Never>?

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let down = path.status != .satisfied
            Task { @MainActor in self?.update(down) }
        }
        monitor.start(queue: .main)
    }

    private func update(_ down: Bool) {
        pending?.cancel()
        guard down else { return isDown = false }
        // Switching Wi-Fi or waking up drops the network for a moment.
        pending = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { isDown = true }
        }
    }
}

enum SessionState {
    case connecting
    /// ssh asks for a password, passphrase or code.
    case waitingForInput
    case connected
    /// ssh still runs, but this Mac has no network.
    case offline
    /// ssh gave up: server gone, refused or login failed.
    case lost
    /// The remote shell ended, for example with `exit`.
    case ended

    var isProgress: Bool { self == .connecting || self == .waitingForInput }
    var isProblem: Bool { self == .offline || self == .lost }

    var label: String {
        switch self {
        case .connecting: "Connecting"
        case .waitingForInput: "Waiting for your password or code"
        case .connected: "Connected"
        case .offline: "Offline"
        case .lost: "Connection lost"
        case .ended: "Disconnected"
        }
    }
}

/// How far a login is, read from the terminal's mode. ssh turns off line
/// editing once the remote shell takes over, and hides typing at a password
/// prompt. Works with any config, unlike hooks such as LocalCommand.
enum LoginProgress {
    case connecting, waitingForInput, done

    /// Nil if the terminal isn't there yet.
    init?(statusFile: URL) {
        guard let path = try? String(contentsOf: statusFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), path.hasPrefix("/dev/") else { return nil }
        // Closed again at once: an open one would delay the hang-up signal.
        let device = open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK)
        guard device >= 0 else { return nil }
        defer { Darwin.close(device) }
        var mode = termios()
        guard tcgetattr(device, &mode) == 0 else { return nil }
        if mode.c_lflag & tcflag_t(ICANON) == 0 {
            self = .done
        } else {
            self = mode.c_lflag & tcflag_t(ECHO) == 0 ? .waitingForInput : .connecting
        }
    }
}
