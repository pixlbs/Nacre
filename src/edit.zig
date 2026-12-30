//! Changes one Host block in place. Lines that don't change stay as they are,
//! byte for byte, including comments and settings Nacre doesn't know.
const std = @import("std");
const config = @import("config.zig");
const inventory = @import("inventory.zig");
const add = @import("add.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Target = struct {
    home: []const u8,
    file: []const u8,
    line: usize,
    alias: []const u8,
};

pub const Fields = struct {
    alias: []const u8,
    hostname: []const u8 = "",
    user: []const u8 = "",
    port: []const u8 = "",
    identity_file: []const u8 = "",
    proxy_jump: []const u8 = "",
    folder: []const u8 = "",
    tags: []const u8 = "",
};

pub const Request = struct { target: Target, before: Fields, after: Fields };

const field_names = .{ "alias", "hostname", "user", "port", "identity_file", "proxy_jump", "folder", "tags" };

const directives = .{
    .{ "hostname", "HostName" },
    .{ "user", "User" },
    .{ "port", "Port" },
    .{ "identity_file", "IdentityFile" },
    .{ "proxy_jump", "ProxyJump" },
};

pub fn read(arena: Allocator, io: Io, target: Target) !struct { fields: Fields, names: []const []const u8 } {
    const doc = try Document.open(arena, io, target);
    return .{ .fields = try doc.fields(target.alias), .names = try displayAll(arena, doc.parse(doc.host).directive.args) };
}

pub fn run(arena: Allocator, io: Io, req: Request) !struct { jump_users: []const []const u8 } {
    var doc = try Document.open(arena, io, req.target);
    const current = try doc.fields(req.target.alias);
    inline for (field_names) |f| {
        if (!std.mem.eql(u8, @field(current, f), @field(req.before, f))) return error.HostChanged;
    }
    var after = req.after;
    after.folder = std.mem.trim(u8, after.folder, "/ ");
    after.tags = try add.normalizeTags(arena, after.tags);
    // Only what changes: an unusual value already in the file is fine.
    inline for (field_names) |f| {
        if (!std.mem.eql(u8, @field(current, f), @field(after, f)))
            try add.validate(f, @field(after, f));
    }

    const renamed = !std.mem.eql(u8, current.alias, after.alias);
    if (renamed) {
        if (doc.parse(doc.host).directive.args.len != 1) return error.SharedHost;
        const known = try inventory.load(arena, io, req.target.home, &.{doc.path});
        for (known.hosts) |h| if (std.mem.eql(u8, h.alias, after.alias)) return error.HostExists;
    }

    // From the bottom up, so `doc.host` keeps pointing at the Host line.
    inline for (directives) |d| {
        const new = @field(after, d[0]);
        if (!std.mem.eql(u8, @field(current, d[0]), new)) try doc.setDirective(d[1], new);
    }
    if (renamed) try doc.setValue(doc.host, after.alias);
    if (!std.mem.eql(u8, current.folder, after.folder)) try doc.setAnnotation(.folder, after.folder);
    if (!std.mem.eql(u8, current.tags, after.tags)) try doc.setAnnotation(.tags, after.tags);

    const new = try std.mem.join(arena, "\n", doc.lines.items);
    if (!std.mem.eql(u8, new, doc.original)) try add.writeFile(io, doc.path, doc.permissions, new);
    return .{ .jump_users = if (renamed) try displayAll(arena, try doc.jumpUsers(current.alias)) else &.{} };
}

fn displayAll(arena: Allocator, texts: []const []const u8) ![]const []const u8 {
    const out = try arena.dupe([]const u8, texts);
    for (out) |*text| text.* = try config.displayText(arena, text.*);
    return out;
}

const Document = struct {
    arena: Allocator,
    path: []const u8,
    original: []const u8,
    permissions: Io.File.Permissions,
    lines: std.ArrayList([]const u8),
    /// Index of the Host line.
    host: usize,

    fn open(arena: Allocator, io: Io, target: Target) !Document {
        const cwd = Io.Dir.cwd();
        const expanded = try inventory.expandHome(arena, target.home, target.file);
        if (!std.fs.path.isAbsolute(expanded)) return error.InvalidFile;
        // Write through symlinks: configs often live in a dotfiles repo.
        const path = try cwd.realPathFileAlloc(io, expanded, arena);
        const data = try cwd.readFileAlloc(io, path, arena, .limited(add.max_file_size));
        if (inventory.isGenerated(data)) return error.GeneratedFile;
        var doc: Document = .{
            .arena = arena,
            .path = path,
            .original = data,
            .permissions = (try cwd.statFile(io, path, .{})).permissions,
            .lines = .empty,
            .host = undefined,
        };
        var it = std.mem.splitScalar(u8, data, '\n');
        while (it.next()) |line| try doc.lines.append(arena, line);
        doc.host = target.line -| 1;
        if (doc.host >= doc.lines.items.len or !doc.declares(doc.host, target.alias)) return error.HostChanged;
        return doc;
    }

    /// Like the inventory, skips lines that don't parse.
    fn parse(doc: *const Document, index: usize) config.Line {
        return config.parseLine(doc.arena, doc.lines.items[index]) catch .blank;
    }

    fn declares(doc: *const Document, index: usize, alias: []const u8) bool {
        const line = doc.parse(index);
        if (line != .directive or !line.directive.is("Host")) return false;
        for (line.directive.args) |arg| if (std.mem.eql(u8, arg, alias)) return true;
        return false;
    }

    fn startsBlock(line: config.Line) bool {
        return line == .directive and (line.directive.is("Host") or line.directive.is("Match"));
    }

    fn blockEnd(doc: *const Document) usize {
        var i = doc.host + 1;
        while (i < doc.lines.items.len and !startsBlock(doc.parse(i))) i += 1;
        return i;
    }

    /// Annotations count from the previous Host or Match line onwards.
    fn annotationStart(doc: *const Document) usize {
        var i = doc.host;
        while (i > 0 and !startsBlock(doc.parse(i - 1))) i -= 1;
        return i;
    }

    /// The first one: ssh ignores later values.
    fn find(doc: *const Document, keyword: []const u8) ?usize {
        for (doc.host + 1..doc.blockEnd()) |i| {
            const line = doc.parse(i);
            if (line == .directive and line.directive.is(keyword) and line.directive.args.len > 0) return i;
        }
        return null;
    }

    fn fields(doc: *const Document, alias: []const u8) !Fields {
        var out: Fields = .{ .alias = alias };
        inline for (directives) |d| {
            if (doc.find(d[1])) |i| @field(out, d[0]) = doc.parse(i).directive.args[0];
        }
        var tags: std.ArrayList([]const u8) = .empty;
        for (doc.annotationStart()..doc.host) |i| switch (doc.parse(i)) {
            .folder => |v| out.folder = v,
            .tags => |v| try tags.appendSlice(doc.arena, v),
            else => {},
        };
        out.tags = try std.mem.join(doc.arena, ", ", tags.items);
        // Compared in this form too, so untouched values keep their bytes.
        inline for (field_names) |f| @field(out, f) = try config.displayText(doc.arena, @field(out, f));
        return out;
    }

    fn setDirective(doc: *Document, keyword: []const u8, value: []const u8) !void {
        const text = if (std.mem.eql(u8, keyword, "IdentityFile")) try add.quotePath(doc.arena, value) else value;
        if (doc.find(keyword)) |i| {
            if (value.len > 0) return doc.setValue(i, text);
            // A repeated value would take over once the first is gone.
            // IdentityFile adds up instead, so the others are meant to stay.
            _ = doc.lines.orderedRemove(i);
            if (!std.mem.eql(u8, keyword, "IdentityFile")) while (doc.find(keyword)) |next| {
                _ = doc.lines.orderedRemove(next);
            };
            return;
        }
        if (value.len == 0) return;
        // After the last related setting, indented like the block's first one.
        var at = doc.host + 1;
        var indent: []const u8 = "  ";
        var first = true;
        for (doc.host + 1..doc.blockEnd()) |i| {
            const line = doc.parse(i);
            if (line != .directive) continue;
            const raw = doc.lines.items[i];
            if (first) indent = raw[0 .. raw.len - std.mem.trimStart(u8, raw, " \t").len];
            first = false;
            inline for (directives) |d| if (line.directive.is(d[1])) {
                at = i + 1;
            };
        }
        try doc.insert(at, try std.fmt.allocPrint(doc.arena, "{s}{s} {s}", .{ indent, keyword, text }));
    }

    /// Swaps the value and keeps the indentation, keyword, separator and any
    /// trailing comment.
    fn setValue(doc: *Document, index: usize, value: []const u8) !void {
        const raw = doc.lines.items[index];
        if (doc.parse(index).directive.args.len != 1) return error.ComplexLine;
        const keyword = raw.len - std.mem.trimStart(u8, raw, " \t\r\x0c").len;
        var start = std.mem.indexOfAnyPos(u8, raw, keyword, " \t=\"") orelse return error.ComplexLine;
        var equals = false;
        while (start < raw.len) : (start += 1) switch (raw[start]) {
            ' ', '\t' => {},
            '=' => if (equals) break else {
                equals = true;
            },
            else => break,
        };
        // The shortest prefix that parses to the same single value.
        const old = doc.parse(index).directive.args[0];
        var end = start + 1;
        while (end <= raw.len) : (end += 1) {
            if (end < raw.len and std.mem.indexOfScalar(u8, " \t\r", raw[end]) == null) continue;
            const part = config.parseLine(doc.arena, raw[0..end]) catch continue;
            if (part.directive.args.len == 1 and std.mem.eql(u8, part.directive.args[0], old)) break;
        } else return error.ComplexLine;
        doc.lines.items[index] = try std.mem.concat(doc.arena, u8, &.{ raw[0..start], value, raw[end..] });
    }

    fn setAnnotation(doc: *Document, comptime kind: enum { folder, tags }, value: []const u8) !void {
        // Remove what is there, and put the new line in the same place.
        var at: ?usize = null;
        var i = doc.annotationStart();
        while (i < doc.host) {
            if (doc.parse(i) == @field(std.meta.Tag(config.Line), @tagName(kind))) {
                _ = doc.lines.orderedRemove(i);
                doc.host -= 1;
                if (at == null) at = i;
            } else i += 1;
        }
        if (value.len == 0) return;
        try doc.insert(at orelse doc.host, try std.fmt.allocPrint(doc.arena, "# @{t} {s}", .{ kind, value }));
        doc.host += 1;
    }

    fn insert(doc: *Document, at: usize, line: []const u8) !void {
        const crlf = std.mem.endsWith(u8, doc.lines.items[doc.host], "\r");
        try doc.lines.insert(doc.arena, at, if (crlf) try std.mem.concat(doc.arena, u8, &.{ line, "\r" }) else line);
    }

    /// Hosts in this file whose ProxyJump goes through `alias`.
    fn jumpUsers(doc: *const Document, alias: []const u8) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        var owner: []const u8 = "";
        for (0..doc.lines.items.len) |i| {
            const line = doc.parse(i);
            if (line != .directive or line.directive.args.len == 0) continue;
            if (startsBlock(line)) owner = line.directive.args[0];
            if (!line.directive.is("ProxyJump")) continue;
            var hops = std.mem.splitScalar(u8, line.directive.args[0], ',');
            while (hops.next()) |hop| {
                const name = hop[if (std.mem.lastIndexOfScalar(u8, hop, '@')) |at| at + 1 else 0..];
                if (std.mem.eql(u8, name[0 .. std.mem.indexOfScalar(u8, name, ':') orelse name.len], alias)) {
                    try out.append(doc.arena, owner);
                    break;
                }
            }
        }
        return out.items;
    }
};

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    arena: std.heap.ArenaAllocator,
    target: Target,

    fn init(data: []const u8, line: usize, alias: []const u8) !Fixture {
        var f: Fixture = .{ .tmp = testing.tmpDir(.{}), .arena = .init(testing.allocator), .target = undefined };
        try f.write(data);
        const home = try f.tmp.dir.realPathFileAlloc(testing.io, ".", f.arena.allocator());
        f.target = .{ .home = home, .file = "~/config", .line = line, .alias = alias };
        return f;
    }
    fn deinit(f: *Fixture) void {
        f.tmp.cleanup();
        f.arena.deinit();
    }
    fn write(f: *Fixture, data: []const u8) !void {
        try f.tmp.dir.writeFile(testing.io, .{ .sub_path = "config", .data = data });
    }
    fn fields(f: *Fixture) !Fields {
        return (try read(f.arena.allocator(), testing.io, f.target)).fields;
    }
    fn save(f: *Fixture, before: Fields, after: Fields) ![]const []const u8 {
        return (try run(f.arena.allocator(), testing.io, .{ .target = f.target, .before = before, .after = after })).jump_users;
    }
    fn expect(f: *Fixture, want: []const u8) !void {
        const got = try f.tmp.dir.readFileAlloc(testing.io, "config", f.arena.allocator(), .limited(8192));
        try testing.expectEqualStrings(want, got);
    }
};

const sample =
    \\Host first
    \\  User a
    \\
    \\# my note
    \\# @folder Old/Place
    \\# @tags prod
    \\# @tags web
    \\Host web1   # main box
    \\    hostname = 10.0.0.1  # moved in May
    \\    ForwardAgent yes
    \\    User "bob"
    \\
    \\    # keep me
    \\Host other
    \\  ProxyJump me@web1:22
    \\
;

test "changes only what differs, keeping comments and style" {
    var f = try Fixture.init(sample, 8, "web1");
    defer f.deinit();
    const before = try f.fields();
    try testing.expectEqualStrings("prod, web", before.tags);
    try testing.expectEqualStrings("bob", before.user);
    _ = try f.save(before, before);
    try f.expect(sample);

    var after = before;
    after.alias = "web2";
    after.hostname = "10.0.0.9";
    after.user = "";
    after.port = "2222";
    after.identity_file = "~/my keys/id";
    after.folder = "New/";
    after.tags = "stg,web";
    const users = try f.save(before, after);
    try testing.expectEqual(1, users.len);
    try testing.expectEqualStrings("other", users[0]);
    try f.expect(
        \\Host first
        \\  User a
        \\
        \\# my note
        \\# @folder New
        \\# @tags stg, web
        \\Host web2   # main box
        \\    hostname = 10.0.0.9  # moved in May
        \\    Port 2222
        \\    IdentityFile "~/my keys/id"
        \\    ForwardAgent yes
        \\
        \\    # keep me
        \\Host other
        \\  ProxyJump me@web1:22
        \\
    );
}

test "adds and clears everything on a bare block, with CRLF" {
    var f = try Fixture.init("Host a\r\nHost b\r\n", 1, "a");
    defer f.deinit();
    const before = try f.fields();
    var after = before;
    after.user = "me";
    after.tags = "x";
    after.folder = "F";
    _ = try f.save(before, after);
    try f.expect("# @folder F\r\n# @tags x\r\nHost a\r\n  User me\r\nHost b\r\n");
    f.target.line = 3;
    _ = try f.save(try f.fields(), before);
    try f.expect("Host a\r\nHost b\r\n");
}

test "keeps bytes that aren't UTF-8 when other settings change" {
    var f = try Fixture.init("# @folder Cl\xe9s\nHost a\n  User \xe9\n", 2, "a");
    defer f.deinit();
    const before = try f.fields();
    try testing.expectEqualStrings("Cl\u{fffd}s", before.folder);
    try testing.expectEqualStrings("\u{fffd}", before.user);
    var after = before;
    after.port = "22";
    _ = try f.save(before, after);
    try f.expect("# @folder Cl\xe9s\nHost a\n  User \xe9\n  Port 22\n");
}

test "refuses stale, shared, duplicate and invalid edits without writing" {
    const text = "Host a b\n  User x\n  User y\nHost c\n";
    var f = try Fixture.init(text, 1, "a");
    defer f.deinit();
    const before = try f.fields();
    var after = before;
    after.alias = "z";
    try testing.expectError(error.SharedHost, f.save(before, after));
    after = before;
    after.user = "x\nProxyCommand evil";
    try testing.expectError(error.InvalidUser, f.save(before, after));
    var stale = before;
    stale.user = "older";
    try testing.expectError(error.HostChanged, f.save(stale, before));
    f.target.line = 4;
    try testing.expectError(error.HostChanged, f.fields());
    f.target.alias = "c";
    const c = try f.fields();
    after = c;
    after.alias = "b";
    try testing.expectError(error.HostExists, f.save(c, after));
    try f.expect(text);
    // Clearing a repeated value must not bring the second one to life.
    f.target.line = 1;
    f.target.alias = "a";
    after = before;
    after.user = "";
    _ = try f.save(before, after);
    try f.expect("Host a b\nHost c\n");
}
