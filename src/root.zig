//! libnacre: C API over the inventory. See include/nacre.h.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
pub const config = @import("config.zig");
pub const inventory = @import("inventory.zig");
pub const command = @import("command.zig");
pub const search = @import("search.zig");
pub const add = @import("add.zig");
pub const edit = @import("edit.zig");

const LoadRequest = struct { home: []const u8, sources: []const []const u8 };

fn load(arena: Allocator, io: Io, req: LoadRequest) !inventory.Inventory {
    return inventory.load(arena, io, req.home, req.sources);
}

fn commandFor(arena: Allocator, io: Io, req: command.Request) !command.Command {
    return command.build(arena, io, req);
}

fn searchFor(arena: Allocator, _: Io, req: search.Request) !struct { matches: []const usize } {
    return .{ .matches = try search.run(arena, req) };
}

fn addHost(arena: Allocator, io: Io, req: add.Request) !struct { line: usize } {
    return .{ .line = try add.run(arena, io, req) };
}

export fn nacre_add_host(request: [*:0]const u8) ?[*:0]u8 {
    return call(add.Request, addHost, request);
}

export fn nacre_read_host(request: [*:0]const u8) ?[*:0]u8 {
    return call(edit.Target, edit.read, request);
}

export fn nacre_edit_host(request: [*:0]const u8) ?[*:0]u8 {
    return call(edit.Request, edit.run, request);
}

export fn nacre_load(request: [*:0]const u8) ?[*:0]u8 {
    return call(LoadRequest, load, request);
}

export fn nacre_command(request: [*:0]const u8) ?[*:0]u8 {
    return call(command.Request, commandFor, request);
}

export fn nacre_search(request: [*:0]const u8) ?[*:0]u8 {
    return call(search.Request, searchFor, request);
}

export fn nacre_free(string: ?[*:0]u8) void {
    if (string) |s| std.heap.c_allocator.free(std.mem.span(s));
}

fn call(comptime Req: type, comptime f: anytype, request: [*:0]const u8) ?[*:0]u8 {
    var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: Io.Threaded = .init_single_threaded;

    const json = respond(Req, f, a, threaded.io(), std.mem.span(request)) catch |err|
        std.fmt.allocPrint(a, "{{\"error\":\"{t}\"}}", .{err}) catch return null;
    return std.heap.c_allocator.dupeSentinel(u8, json, 0) catch null;
}

fn respond(comptime Req: type, comptime f: anytype, a: Allocator, io: Io, request: []const u8) ![]const u8 {
    const req = try std.json.parseFromSliceLeaky(Req, a, request, .{ .ignore_unknown_fields = true });
    return std.json.Stringify.valueAlloc(a, try f(a, io, req), .{});
}

test {
    _ = config;
    _ = inventory;
    _ = command;
    _ = search;
    _ = add;
    _ = edit;
}

test "C API round trip and errors" {
    const ok = nacre_load("{\"home\":\"/nonexistent\",\"sources\":[\"/nonexistent/x\"]}").?;
    defer nacre_free(ok);
    try std.testing.expect(std.mem.startsWith(u8, std.mem.span(ok), "{\"hosts\":[]"));
    const bad = nacre_load("nope").?;
    defer nacre_free(bad);
    try std.testing.expect(std.mem.startsWith(u8, std.mem.span(bad), "{\"error\":"));
}
