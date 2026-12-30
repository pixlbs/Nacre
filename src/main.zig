//! nacre-inventory [source...]: print the inventory as JSON.
const std = @import("std");
const nacre = @import("nacre");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const home = init.environ_map.get("HOME") orelse return error.HomeNotSet;
    var sources: std.ArrayList([]const u8) = .empty;
    for ((try init.minimal.args.toSlice(arena))[1..]) |arg| try sources.append(arena, arg);
    if (sources.items.len == 0) try sources.append(arena, "~/.ssh/config");

    const inv = try nacre.inventory.load(arena, init.io, home, sources.items);
    const json = try std.json.Stringify.valueAlloc(arena, inv, .{ .whitespace = .indent_2 });
    var buffer: [4096]u8 = undefined;
    var out: std.Io.File.Writer = .init(.stdout(), init.io, &buffer);
    try out.interface.print("{s}\n", .{json});
    try out.interface.flush();
}
