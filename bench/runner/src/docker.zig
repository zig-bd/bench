const std = @import("std");
const Io = std.Io;
const Framework = @import("Catalog.zig").Framework;

const cpus = "2";
const memory = "2g";

pub fn build(arena: std.mem.Allocator, io: Io, repo: []const u8, fw: Framework) !void {
    const binary = try std.mem.replaceOwned(u8, arena, fw.name, "-", "_");
    try exec(io, &.{
        "docker",      "build",
        "--tag",       try image(arena, fw),
        "--file",      try std.fs.path.join(arena, &.{ repo, fw.dockerfile }),
        "--build-arg", try std.fmt.allocPrint(arena, "FRAMEWORK={s}", .{fw.name}),
        "--build-arg", try std.fmt.allocPrint(arena, "BINARY=bench_{s}", .{binary}),
        repo,
    }, .inherit, .inherit);
}

pub fn start(arena: std.mem.Allocator, io: Io, network: []const u8, fw: Framework) !void {
    stop(arena, io, fw);
    const name = try image(arena, fw);
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{
        "docker",          "run",   "--detach",  "--rm",
        "--name",          name,    "--network", network,
        "--network-alias", fw.name, "--cpus",    cpus,
        "--memory",        memory,
    });
    if (fw.privileged) try argv.append(arena, "--privileged");
    try argv.append(arena, name);
    try exec(io, argv.items, .ignore, .inherit);
}

pub fn stop(arena: std.mem.Allocator, io: Io, fw: Framework) void {
    const name = image(arena, fw) catch return;
    exec(io, &.{ "docker", "rm", "--force", name }, .ignore, .ignore) catch {};
}

fn image(arena: std.mem.Allocator, fw: Framework) ![]const u8 {
    return std.fmt.allocPrint(arena, "zig_web_bench-{s}", .{fw.name});
}

const StdIo = std.process.SpawnOptions.StdIo;

fn exec(io: Io, argv: []const []const u8, stdout: StdIo, stderr: StdIo) !void {
    var child = try std.process.spawn(io, .{ .argv = argv, .stdout = stdout, .stderr = stderr });
    if (!(try child.wait(io)).success()) return error.DockerFailed;
}
