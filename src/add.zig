//! Adds a host to a config file, leaving everything already there untouched.
const std = @import("std");
const config = @import("config.zig");
const inventory = @import("inventory.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Request = struct {
    home: []const u8,
    file: []const u8,
    alias: []const u8,
    hostname: []const u8 = "",
    user: []const u8 = "",
    port: []const u8 = "",
    identity_file: []const u8 = "",
    proxy_jump: []const u8 = "",
    folder: []const u8 = "",
    /// Separated by commas or spaces.
    tags: []const u8 = "",
};

pub const max_file_size = 4 * 1024 * 1024;

/// Returns the line number of the new Host line.
pub fn run(arena: Allocator, io: Io, req: Request) !usize {
    var block = try render(arena, req);
    const cwd = Io.Dir.cwd();
    const path = try inventory.expandHome(arena, req.home, req.file);
    if (!std.fs.path.isAbsolute(path)) return error.InvalidFile;

    // Write through symlinks: configs often live in a dotfiles repo.
    const real: ?[]const u8 = cwd.realPathFileAlloc(io, path, arena) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    const target = real orelse path;
    var old: []const u8 = "";
    var permissions: Io.File.Permissions = .fromMode(0o600);
    if (real != null) {
        old = try cwd.readFileAlloc(io, target, arena, .limited(max_file_size));
        permissions = (try cwd.statFile(io, target, .{})).permissions;
        if (inventory.isGenerated(old)) return error.GeneratedFile;
        const known = try inventory.load(arena, io, req.home, &.{target});
        for (known.hosts) |h| if (std.mem.eql(u8, h.alias, req.alias)) return error.HostExists;
    }

    const at = try insertionPoint(arena, old);
    const before = old[0..at];
    const after = old[at..];
    // Follow the file's own line endings.
    const first = std.mem.indexOfScalar(u8, old, '\n') orelse 0;
    const crlf = first > 0 and old[first - 1] == '\r';
    const newline = if (crlf) "\r\n" else "\n";
    if (crlf) block = try std.mem.replaceOwned(u8, arena, block, "\n", newline);
    const spaced = before.len == 0 or std.mem.endsWith(u8, before, "\n\n") or std.mem.endsWith(u8, before, "\n\r\n");
    const lead = if (spaced) "" else if (std.mem.endsWith(u8, before, "\n")) newline else try std.mem.concat(arena, u8, &.{ newline, newline });
    const new = try std.mem.concat(arena, u8, &.{ before, lead, block, if (after.len > 0) newline else "", after });

    try writeFile(io, target, permissions, new);

    const host_line = std.mem.indexOf(u8, block, "Host ").?;
    return 1 + std.mem.countScalar(u8, new[0 .. before.len + lead.len + host_line], '\n');
}

/// Replaces the file in one step, so a crash can't leave half a config. Folders
/// it has to create, such as ~/.ssh, are private.
pub fn writeFile(io: Io, target: []const u8, permissions: Io.File.Permissions, data: []const u8) !void {
    const cwd = Io.Dir.cwd();
    if (std.fs.path.dirname(target)) |dir| _ = try cwd.createDirPathStatus(io, dir, .fromMode(0o700));
    var file = try cwd.createFileAtomic(io, target, .{ .permissions = permissions, .replace = true });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, data);
    // Creation applies the umask; restore the exact mode.
    try file.file.setPermissions(io, permissions);
    try file.replace(io);
}

/// ssh uses the first value it finds, so a host placed after `Host *` would
/// lose to it. Go before the catch-all block and the comments attached to it,
/// or else to the end of the file.
fn insertionPoint(arena: Allocator, text: []const u8) !usize {
    var comments: ?usize = null;
    var pos: usize = 0;
    while (pos < text.len) {
        const end = std.mem.indexOfScalarPos(u8, text, pos, '\n') orelse text.len;
        const raw = text[pos..end];
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (trimmed.len > 0 and trimmed[0] == '#') {
            if (comments == null) comments = pos;
        } else {
            const line = config.parseLine(arena, raw) catch |err| switch (err) {
                error.OutOfMemory => return err,
                error.UnterminatedQuote => .blank,
            };
            if (line == .directive) {
                const d = line.directive;
                const catch_all = (d.is("Host") and hasArg(d.args, "*")) or (d.is("Match") and hasArg(d.args, "all"));
                if (catch_all) return comments orelse pos;
            }
            comments = null;
        }
        pos = @min(end + 1, text.len);
    }
    return text.len;
}

fn hasArg(args: []const []const u8, want: []const u8) bool {
    for (args) |arg| if (std.ascii.eqlIgnoreCase(arg, want)) return true;
    return false;
}

fn render(arena: Allocator, req: Request) ![]const u8 {
    inline for (.{ "alias", "hostname", "user", "port", "identity_file", "proxy_jump", "folder", "tags" }) |field|
        try validate(field, @field(req, field));

    var out: std.ArrayList(u8) = .empty;
    const folder = std.mem.trim(u8, req.folder, "/ ");
    if (folder.len > 0) try out.print(arena, "# @folder {s}\n", .{folder});
    const tags = try normalizeTags(arena, req.tags);
    if (tags.len > 0) try out.print(arena, "# @tags {s}\n", .{tags});

    try out.print(arena, "Host {s}\n", .{req.alias});
    if (req.hostname.len > 0) try out.print(arena, "  HostName {s}\n", .{req.hostname});
    if (req.user.len > 0) try out.print(arena, "  User {s}\n", .{req.user});
    if (req.port.len > 0) try out.print(arena, "  Port {s}\n", .{req.port});
    if (req.identity_file.len > 0) try out.print(arena, "  IdentityFile {s}\n", .{try quotePath(arena, req.identity_file)});
    if (req.proxy_jump.len > 0) try out.print(arena, "  ProxyJump {s}\n", .{req.proxy_jump});
    return out.items;
}

pub fn validate(comptime field: []const u8, value: []const u8) !void {
    const eql = comptime struct {
        fn eql(name: []const u8) bool {
            return std.mem.eql(u8, field, name);
        }
    }.eql;
    if (comptime eql("alias")) {
        if (!config.isConcrete(value) or !isWord(value)) return error.InvalidAlias;
    } else if (value.len == 0) {
        return;
    } else if (comptime eql("hostname")) {
        if (!isWord(value)) return error.InvalidHostName;
    } else if (comptime eql("user")) {
        if (!isWord(value)) return error.InvalidUser;
    } else if (comptime eql("port")) {
        const port = std.fmt.parseInt(u16, value, 10) catch return error.InvalidPort;
        if (port == 0) return error.InvalidPort;
    } else if (comptime eql("identity_file")) {
        if (!isText(value) or std.mem.indexOfAny(u8, value, "\"\\") != null) return error.InvalidIdentityFile;
    } else if (comptime eql("proxy_jump")) {
        if (!isWord(value)) return error.InvalidProxyJump;
    } else if (comptime eql("folder")) {
        if (!isText(value)) return error.InvalidFolder;
    } else if (comptime eql("tags")) {
        if (!isText(value)) return error.InvalidTags;
    } else @compileError("unknown field " ++ field);
}

pub fn quotePath(arena: Allocator, path: []const u8) ![]const u8 {
    if (std.mem.indexOfAny(u8, path, " '#") == null) return path;
    return std.fmt.allocPrint(arena, "\"{s}\"", .{path});
}

/// "prod,web #eu" -> "prod, web, eu"
pub fn normalizeTags(arena: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var tags = std.mem.tokenizeAny(u8, text, ", #");
    while (tags.next()) |tag| {
        if (out.items.len > 0) try out.appendSlice(arena, ", ");
        try out.appendSlice(arena, tag);
    }
    return out.items;
}

/// One argument that needs no quoting and can't be read as an option.
fn isWord(s: []const u8) bool {
    return s[0] != '-' and isText(s) and std.mem.indexOfAny(u8, s, " \"'\\#=;`$|&<>(){}") == null;
}

/// No control characters: a newline would smuggle in extra directives.
fn isText(s: []const u8) bool {
    for (s) |c| if (c < 0x20 or c == 0x7f) return false;
    return true;
}

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    arena: std.heap.ArenaAllocator,
    home: []const u8,

    fn init() !Fixture {
        var f: Fixture = .{ .tmp = testing.tmpDir(.{}), .arena = .init(testing.allocator), .home = "" };
        f.home = try f.tmp.dir.realPathFileAlloc(testing.io, ".", f.arena.allocator());
        return f;
    }
    fn deinit(f: *Fixture) void {
        f.tmp.cleanup();
        f.arena.deinit();
    }
    fn write(f: *Fixture, data: []const u8) !void {
        try f.tmp.dir.writeFile(testing.io, .{ .sub_path = "config", .data = data });
    }
    fn read(f: *Fixture) ![]const u8 {
        return f.tmp.dir.readFileAlloc(testing.io, "config", f.arena.allocator(), .limited(4096));
    }
    fn add(f: *Fixture, req: Request) !usize {
        var r = req;
        r.home = f.home;
        return run(f.arena.allocator(), testing.io, r);
    }
};

fn request(alias: []const u8) Request {
    return .{ .home = "", .file = "~/config", .alias = alias };
}

test "appends a full block and reads back" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("Host old\n  User me");
    var req = request("web1");
    req.hostname = "10.0.0.1";
    req.user = "deploy";
    req.port = "2222";
    req.identity_file = "~/my keys/id";
    req.proxy_jump = "me@bastion";
    req.folder = "Clients/Acme/";
    req.tags = "prod,web  #eu";
    const line = try f.add(req);
    try testing.expectEqualStrings(
        \\Host old
        \\  User me
        \\
        \\# @folder Clients/Acme
        \\# @tags prod, web, eu
        \\Host web1
        \\  HostName 10.0.0.1
        \\  User deploy
        \\  Port 2222
        \\  IdentityFile "~/my keys/id"
        \\  ProxyJump me@bastion
        \\
    , try f.read());
    try testing.expectEqual(6, line);
    const inv = try inventory.load(f.arena.allocator(), testing.io, f.home, &.{"~/config"});
    try testing.expectEqual(line, inv.hosts[1].line);
    try testing.expectEqual(3, inv.hosts[1].tags.len);
    try testing.expectError(error.HostExists, f.add(req));
}

test "goes before the catch-all block and its comments" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("Host a\n  User x\n\n# Defaults\n# for all\nHost *\n  User y\n");
    _ = try f.add(request("b"));
    try testing.expectEqualStrings("Host a\n  User x\n\nHost b\n\n# Defaults\n# for all\nHost *\n  User y\n", try f.read());
}

test "keeps CRLF line endings" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.write("Host a\r\n  User x\r\n\r\nHost *\r\n  User y\r\n");
    var req = request("b");
    req.user = "me";
    req.tags = "prod";
    try testing.expectEqual(5, try f.add(req));
    try testing.expectEqualStrings("Host a\r\n  User x\r\n\r\n# @tags prod\r\nHost b\r\n  User me\r\n\r\nHost *\r\n  User y\r\n", try f.read());
    try f.write("Host a\r\n  User x");
    _ = try f.add(request("b"));
    try testing.expectEqualStrings("Host a\r\n  User x\r\n\r\nHost b\r\n", try f.read());
}

test "creates missing folders as private" {
    var f = try Fixture.init();
    defer f.deinit();
    var req = request("first");
    req.file = "~/.ssh/config";
    _ = try f.add(req);
    try testing.expectEqual(0o700, (try f.tmp.dir.statFile(testing.io, ".ssh", .{})).permissions.toMode() & 0o777);
    try testing.expectEqual(0o600, (try f.tmp.dir.statFile(testing.io, ".ssh/config", .{})).permissions.toMode() & 0o777);
}

test "creates a missing private file; keeps mode and symlink" {
    var f = try Fixture.init();
    defer f.deinit();
    _ = try f.add(request("first"));
    try testing.expectEqualStrings("Host first\n", try f.read());
    const mode = (try f.tmp.dir.statFile(testing.io, "config", .{})).permissions.toMode();
    try testing.expectEqual(0o600, mode & 0o777);

    try f.tmp.dir.symLink(testing.io, "config", "link", .{});
    var req = request("second");
    req.file = "~/link";
    _ = try f.add(req);
    try testing.expectEqualStrings("Host first\n\nHost second\n", try f.read());
    const link = try f.tmp.dir.statFile(testing.io, "link", .{ .follow_symlinks = false });
    try testing.expect(link.kind == .sym_link);
}

test "rejects injection, bad values and generated files" {
    var f = try Fixture.init();
    defer f.deinit();
    for ([_][]const u8{ "", "a b", "*", "-oX", "a\nProxyCommand x", "a#b" }) |alias|
        try testing.expectError(error.InvalidAlias, f.add(request(alias)));
    var req = request("ok");
    req.folder = "x\nHost evil";
    try testing.expectError(error.InvalidFolder, f.add(req));
    req = request("ok");
    req.port = "70000";
    try testing.expectError(error.InvalidPort, f.add(req));
    try f.write("# AUTO-GENERATED BY X. DO NOT EDIT.\n");
    try testing.expectError(error.GeneratedFile, f.add(request("ok")));
}
