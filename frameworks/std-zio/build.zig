const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const shared_mod = b.addModule("shared_mod", .{
        .root_source_file = b.path("../shared/shared_mod.zig"),
        .target = target,
        .optimize = optimize,
    });
    const std_server = b.addModule("std_server", .{
        .root_source_file = b.path("../shared/std_server.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "shared_mod", .module = shared_mod }},
    });

    const exe = b.addExecutable(.{
        .name = "bench_std_zio",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "shared_mod", .module = shared_mod },
                .{ .name = "std_server", .module = std_server },
            },
        }),
    });
    const zio = b.dependency("zio", .{ .target = target, .optimize = optimize });
    exe.root_module.addImport("zio", zio.module("zio"));
    b.installArtifact(exe);
}
