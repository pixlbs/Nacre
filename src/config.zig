//! Line-level parsing of ssh_config(5) plus Nacre's `# @...` annotations.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Line = union(enum) {
    blank,
    folder: []const u8,
    tags: []const []const u8,
    hidden,
    directive: Directive,
};

pub const Directive = struct {
    keyword: []const u8,
    args: []const []const u8,

    pub fn is(self: Directive, name: []const u8) bool {
        return std.ascii.eqlIgnoreCase(self.keyword, name);
    }
};

const ws = " \t\r\x0c";

pub fn parseLine(arena: Allocator, raw: []const u8) !Line {
    const line = std.mem.trim(u8, raw, ws);
    if (line.len == 0) return .blank;
    if (line[0] == '#') return parseAnnotation(arena, line[1..]);

    const end = std.mem.indexOfAny(u8, line, " \t=\"") orelse line.len;
    var rest = std.mem.trim(u8, line[end..], ws);
    // `Keyword=value` and `Keyword = value` are both valid.
    if (rest.len > 0 and rest[0] == '=') rest = std.mem.trim(u8, rest[1..], ws);
    return .{ .directive = .{ .keyword = line[0..end], .args = try splitArgs(arena, rest) } };
}

fn parseAnnotation(arena: Allocator, comment: []const u8) !Line {
    const text = std.mem.trim(u8, comment, ws);
    if (text.len == 0 or text[0] != '@') return .blank;
    const end = std.mem.indexOfAny(u8, text, " \t:") orelse text.len;
    const name = text[1..end];
    const value = std.mem.trim(u8, text[end..], ws ++ ":");

    if (std.ascii.eqlIgnoreCase(name, "hidden")) return .hidden;
    if (std.ascii.eqlIgnoreCase(name, "folder")) {
        const folder = std.mem.trim(u8, value, "/ ");
        return if (folder.len == 0) .blank else .{ .folder = folder };
    }
    if (std.ascii.eqlIgnoreCase(name, "tags") or std.ascii.eqlIgnoreCase(name, "tag")) {
        var tags: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeAny(u8, value, ", \t");
        while (it.next()) |tag| {
            const clean = std.mem.trim(u8, tag, "#");
            if (clean.len > 0) try tags.append(arena, clean);
        }
        return .{ .tags = tags.items };
    }
    return .blank;
}

/// Mirrors OpenSSH's argv_split: single and double quotes, backslash escapes
/// for quotes and backslashes, and `#` starting a trailing comment.
fn splitArgs(arena: Allocator, text: []const u8) ![]const []const u8 {
    var args: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == ' ' or text[i] == '\t') {
            i += 1;
            continue;
        }
        if (text[i] == '#') break;
        var arg: std.ArrayList(u8) = .empty;
        var quote: u8 = 0;
        while (i < text.len) : (i += 1) {
            const c = text[i];
            if (c == '\\' and i + 1 < text.len and
                (text[i + 1] == '"' or text[i + 1] == '\'' or text[i + 1] == '\\' or
                    (quote == 0 and text[i + 1] == ' ')))
            {
                i += 1;
                try arg.append(arena, text[i]);
            } else if (quote == 0 and (c == ' ' or c == '\t')) {
                break;
            } else if (quote == 0 and (c == '"' or c == '\'')) {
                quote = c;
            } else if (quote != 0 and c == quote) {
                quote = 0;
            } else {
                try arg.append(arena, c);
            }
        }
        if (quote != 0) return error.UnterminatedQuote;
        try args.append(arena, arg.items);
    }
    return args.items;
}

/// Config files can hold any bytes, but JSON strings can't: replaces what isn't
/// valid UTF-8 with U+FFFD. For display only, since it no longer matches the file.
pub fn displayText(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (std.unicode.utf8ValidateSlice(text)) return text;
    return std.fmt.allocPrint(arena, "{f}", .{std.unicode.fmtUtf8(text)});
}

/// Wildcards and negations match hosts; they aren't something to connect to.
pub fn isConcrete(pattern: []const u8) bool {
    return pattern.len > 0 and pattern[0] != '-' and
        std.mem.indexOfAny(u8, pattern, "*?!") == null;
}

/// Shell-style match for one path component: `*`, `?` and `[a-z]`.
pub fn globMatch(pattern: []const u8, name: []const u8) bool {
    if (pattern.len == 0) return name.len == 0;
    switch (pattern[0]) {
        '*' => {
            var i: usize = 0;
            while (i <= name.len) : (i += 1) {
                if (globMatch(pattern[1..], name[i..])) return true;
            }
            return false;
        },
        '?' => return name.len > 0 and globMatch(pattern[1..], name[1..]),
        '[' => {
            const close = std.mem.indexOfScalarPos(u8, pattern, @min(2, pattern.len), ']') orelse
                return name.len > 0 and name[0] == '[' and globMatch(pattern[1..], name[1..]);
            if (name.len == 0) return false;
            var set = pattern[1..close];
            const negate = set.len > 1 and (set[0] == '!' or set[0] == '^');
            if (negate) set = set[1..];
            var hit = false;
            var i: usize = 0;
            while (i < set.len) {
                if (i + 2 < set.len and set[i + 1] == '-') {
                    if (name[0] >= set[i] and name[0] <= set[i + 2]) hit = true;
                    i += 3;
                } else {
                    if (name[0] == set[i]) hit = true;
                    i += 1;
                }
            }
            return hit != negate and globMatch(pattern[close + 1 ..], name[1..]);
        },
        else => return name.len > 0 and name[0] == pattern[0] and globMatch(pattern[1..], name[1..]),
    }
}

const testing = std.testing;

fn expectArgs(line: []const u8, keyword: []const u8, args: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const parsed = try parseLine(arena.allocator(), line);
    try testing.expectEqualStrings(keyword, parsed.directive.keyword);
    try testing.expectEqual(args.len, parsed.directive.args.len);
    for (args, parsed.directive.args) |want, got| try testing.expectEqualStrings(want, got);
}

test "directives: separators, quotes and trailing comments" {
    try expectArgs("Host a b", "Host", &.{ "a", "b" });
    try expectArgs("  HostName=example.com\r", "HostName", &.{"example.com"});
    try expectArgs("Port = 22", "Port", &.{"22"});
    try expectArgs("Include \"~/my configs/*\" other", "Include", &.{ "~/my configs/*", "other" });
    try expectArgs("Host web # production", "Host", &.{"web"});
    try expectArgs("Include my\\ file", "Include", &.{"my file"});
}

test "unterminated quote is an error" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.UnterminatedQuote, parseLine(arena.allocator(), "Host \"a"));
}

test "annotations" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("Clients/Acme", (try parseLine(a, "# @folder Clients/Acme/")).folder);
    const tags = (try parseLine(a, "#@tags: prod, #web")).tags;
    try testing.expectEqual(2, tags.len);
    try testing.expectEqualStrings("web", tags[1]);
    try testing.expect((try parseLine(a, "# @hidden")) == .hidden);
    try testing.expect((try parseLine(a, "# mail me @home")) == .blank);
}

test "concrete aliases" {
    try testing.expect(isConcrete("web1"));
    for ([_][]const u8{ "*", "web?", "!web", "-oProxyCommand=x", "" }) |p| try testing.expect(!isConcrete(p));
}

test "glob" {
    try testing.expect(globMatch("*.conf", "a.conf"));
    try testing.expect(!globMatch("*.conf", "a.conf.bak"));
    try testing.expect(globMatch("h[0-9]?", "h1x"));
    try testing.expect(!globMatch("h[!0-9]", "h1"));
}
