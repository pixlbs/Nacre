import CNacre
import Foundation

struct Host: Codable, Identifiable, Hashable {
    let alias: String
    let hostname: String?
    let user: String?
    let port: String?
    let folder: String?
    let tags: [String]
    let file: String
    let line: Int
    let root: String

    var id: String { root + "\n" + alias }

    /// Works without a network.
    var isThisMac: Bool {
        let address = hostname ?? alias
        return address == "localhost" || address == "::1" || address.hasPrefix("127.")
    }

    var detail: String? {
        guard hostname != nil || user != nil || port != nil else { return nil }
        return (user.map { $0 + "@" } ?? "") + (hostname ?? alias) + (port.map { ":" + $0 } ?? "")
    }
}

struct Inventory: Codable, Equatable {
    var hosts: [Host] = []
    var files: [String] = []
    /// Leaves out files that another tool generates.
    var editable: [String] = []
    var warnings: [String] = []
}

/// Typed wrapper around libnacre's JSON-over-C API.
enum Core {
    struct Failure: LocalizedError {
        let error: String
        var errorDescription: String? {
            switch error {
            case "HostExists": "This file already has a host with that name."
            case "InvalidAlias": "The name can't contain spaces, wildcards or special characters."
            case "InvalidHostName": "That address isn't valid."
            case "InvalidUser": "That user name isn't valid."
            case "InvalidPort": "The port must be a number from 1 to 65535."
            case "InvalidProxyJump": "That jump host isn't valid."
            case "InvalidIdentityFile": "That key file path isn't supported."
            case "GeneratedFile": "Another tool manages this file and would overwrite the change. Choose a different one."
            case "SharedHost": "This host shares its settings with others, so it can't be renamed here."
            case "HostChanged": "The file has changed in the meantime. Close this form and try again."
            case "ComplexLine": "One of these settings is written in a way Nacre can't change safely. Edit the config file instead."
            case "InvalidFolder": "That folder name isn't valid."
            case "InvalidTags": "Those tags aren't valid."
            case "FileNotFound": "The config file no longer exists."
            case "AccessDenied", "PermissionDenied", "ReadOnlyFileSystem": "Nacre isn't allowed to change this file."
            default: error
            }
        }
    }

    private struct ErrorReply: Decodable { let error: String }

    static func load(sources: [String]) throws -> Inventory {
        struct Request: Encodable { let home: String, sources: [String] }
        return try call(nacre_load, Request(home: NSHomeDirectory(), sources: sources))
    }

    static func search(_ hosts: [Host], query: String, tags: Set<String>) throws -> [Host] {
        struct Request: Encodable { let query: String, tags: [String], hosts: [Host] }
        struct Reply: Decodable { let matches: [Int] }
        let reply: Reply = try call(nacre_search, Request(query: query, tags: Array(tags), hosts: hosts))
        return reply.matches.map { hosts[$0] }
    }

    struct Command: Decodable {
        /// What a person would type.
        let display: String
        /// What the terminal runs.
        let launch: String
    }

    static func command(for host: Host, statusFile: String = "") throws -> Command {
        struct Request: Encodable { let home: String, state_dir: String, root: String, alias: String, status_file: String }
        // Not Application Support: for ProxyJump, ssh hands its -F path to a
        // shell unquoted, so a space in it breaks jump hosts. Files here are
        // rewritten on every connect, so losing the cache is harmless.
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return try call(nacre_command, Request(
            home: NSHomeDirectory(),
            state_dir: caches.appendingPathComponent("be.pixel-labs.nacre/ssh").path,
            root: host.root,
            alias: host.alias,
            status_file: statusFile))
    }

    struct NewHost: Encodable, Equatable {
        var home = NSHomeDirectory()
        var file = "", alias = "", hostname = "", user = "", port = ""
        var identity_file = "", proxy_jump = "", folder = "", tags = ""

        /// Pasted values often carry stray spaces.
        var trimmed: NewHost {
            var copy = self
            for path in [\NewHost.alias, \.hostname, \.user, \.port, \.identity_file, \.proxy_jump, \.folder, \.tags] {
                copy[keyPath: path] = self[keyPath: path].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return copy
        }
    }

    static func add(_ host: NewHost) throws {
        struct Reply: Decodable { let line: Int }
        let _: Reply = try call(nacre_add_host, host)
    }

    private struct Target: Encodable {
        let home = NSHomeDirectory()
        let file: String, line: Int, alias: String
        init(_ host: Host) { file = host.file; line = host.line; alias = host.alias }
    }

    /// The host's own settings, and every name its Host line declares.
    static func read(_ host: Host) throws -> (fields: NewHost, names: [String]) {
        struct Fields: Decodable {
            let alias, hostname, user, port, identity_file, proxy_jump, folder, tags: String
        }
        struct Reply: Decodable { let fields: Fields, names: [String] }
        let reply: Reply = try call(nacre_read_host, Target(host))
        let f = reply.fields
        return (NewHost(file: host.file, alias: f.alias, hostname: f.hostname, user: f.user, port: f.port,
                        identity_file: f.identity_file, proxy_jump: f.proxy_jump, folder: f.folder, tags: f.tags),
                reply.names)
    }

    /// Returns the hosts that still jump through the old name after a rename.
    static func edit(_ host: Host, from before: NewHost, to after: NewHost) throws -> [String] {
        struct Request: Encodable { let target: Target, before: NewHost, after: NewHost }
        struct Reply: Decodable { let jump_users: [String] }
        let reply: Reply = try call(nacre_edit_host, Request(target: Target(host), before: before, after: after))
        return reply.jump_users
    }

    private static func call<Reply: Decodable>(
        _ function: (UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?,
        _ request: some Encodable
    ) throws -> Reply {
        let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        guard let raw = json.withCString({ function($0) }) else { throw Failure(error: "Out of memory") }
        defer { nacre_free(raw) }
        let data = Data(bytes: raw, count: strlen(raw))
        if let failure = try? JSONDecoder().decode(ErrorReply.self, from: data) {
            throw Failure(error: failure.error)
        }
        return try JSONDecoder().decode(Reply.self, from: data)
    }
}
