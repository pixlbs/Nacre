const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const core = b.addModule("nacre", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // Static library consumed by the Swift app.
    const lib = b.addLibrary(.{
        .name = "nacre",
        .linkage = .static,
        .root_module = core,
    });
    lib.bundle_compiler_rt = true;
    lib.installHeader(b.path("include/nacre.h"), "nacre.h");
    b.installArtifact(lib);

    // Small CLI to inspect an inventory without the app.
    const exe = b.addExecutable(.{
        .name = "nacre-inventory",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "nacre", .module = core }},
        }),
    });
    b.installArtifact(exe);

    const tests = b.addTest(.{ .root_module = core });
    b.step("test", "Run core tests").dependOn(&b.addRunArtifact(tests).step);
}
