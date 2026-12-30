//! Filters and ranks hosts for the sidebar.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Host = struct {
    alias: []const u8,
    hostname: ?[]const u8 = null,
    user: ?[]const u8 = null,
    folder: ?[]const u8 = null,
    tags: []const []const u8 = &.{},
};

pub const Request = struct {
    query: []const u8 = "",
    /// Hosts must carry all of these.
    tags: []const []const u8 = &.{},
    hosts: []const Host,
};

pub fn run(arena: Allocator, req: Request) ![]const usize {
    const Match = struct { index: usize, score: usize };
    var matches: std.ArrayList(Match) = .empty;
    for (req.hosts, 0..) |host, index| {
        if (!hasTags(host, req.tags)) continue;
        if (score(host, req.query)) |s| try matches.append(arena, .{ .index = index, .score = s });
    }
    // Stable, so equal matches keep config order.
    std.mem.sort(Match, matches.items, {}, struct {
        fn lt(_: void, a: Match, b: Match) bool {
            return a.score < b.score;
        }
    }.lt);
    const out = try arena.alloc(usize, matches.items.len);
    for (matches.items, out) |m, *o| o.* = m.index;
    return out;
}

fn hasTags(host: Host, wanted: []const []const u8) bool {
    outer: for (wanted) |want| {
        for (host.tags) |tag| if (std.ascii.eqlIgnoreCase(tag, want)) continue :outer;
        return false;
    }
    return true;
}

/// Every word must match somewhere. Lower is better; null is no match.
fn score(host: Host, query: []const u8) ?usize {
    var total: usize = 0;
    var words = std.mem.tokenizeAny(u8, query, " \t");
    outer: while (words.next()) |word| {
        if (std.ascii.startsWithIgnoreCase(host.alias, word)) continue;
        if (contains(host.alias, word)) {
            total += 1;
            continue;
        }
        for ([_]?[]const u8{ host.hostname, host.user, host.folder }) |field| {
            if (field) |f| if (contains(f, word)) {
                total += 2;
                continue :outer;
            };
        }
        for (host.tags) |tag| if (contains(tag, word)) {
            total += 2;
            continue :outer;
        };
        return null;
    }
    return total;
}

fn contains(haystack: []const u8, needle: []const u8) bool {
    return std.ascii.findIgnoreCase(haystack, needle) != null;
}

test "ranking, words across fields and tag filter" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const hosts = [_]Host{
        .{ .alias = "db", .hostname = "web.internal" },
        .{ .alias = "acme-web", .tags = &.{ "prod", "eu" } },
        .{ .alias = "Web1", .folder = "Acme", .tags = &.{"prod"} },
    };
    const a = arena.allocator();
    try std.testing.expectEqualSlices(usize, &.{ 2, 1, 0 }, try run(a, .{ .query = "web", .hosts = &hosts }));
    try std.testing.expectEqualSlices(usize, &.{ 1, 2 }, try run(a, .{ .query = "acme  WEB", .hosts = &hosts }));
    try std.testing.expectEqualSlices(usize, &.{1}, try run(a, .{ .tags = &.{ "PROD", "eu" }, .hosts = &hosts }));
    try std.testing.expectEqual(3, (try run(a, .{ .hosts = &hosts })).len);
}
