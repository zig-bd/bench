const std = @import("std");
const Io = std.Io;
const Framework = @import("Catalog.zig").Framework;

const cpus = "2";
const memory = "2g";

pub fn build(arena: std.mem.Allocator, io: Io, repo: []const u8, fw: Framework) !void {
    const binary = try std.mem.replaceOwned(u8, arena, fw.name, "-", "_");
    try exec(io, &.{
        "docker",      "build",
        "--tag",       try image(arena, fw.name),
        "--file",      try std.fs.path.join(arena, &.{ repo, fw.dockerfile }),
        "--build-arg", try std.fmt.allocPrint(arena, "FRAMEWORK={s}", .{fw.name}),
        "--build-arg", try std.fmt.allocPrint(arena, "BINARY=bench_{s}", .{binary}),
        repo,
    }, .inherit, .inherit);
}

pub fn start(arena: std.mem.Allocator, io: Io, network: []const u8, fw: Framework) !void {
    stop(arena, io, fw);
    const name = try image(arena, fw.name);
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
    remove(io, image(arena, fw.name) catch return);
}

const tracer = "zig_web_bench-trace";

/// Counts syscalls of the framework's process (PID 1 in its container, every thread)
/// with perf until `syscallCount`.
pub fn traceSyscalls(arena: std.mem.Allocator, io: Io, framework: []const u8) !void {
    remove(io, tracer);
    try exec(io, &.{
        "docker",              "run",                            "--detach",              "--name",
        tracer,                "--privileged",                   "--pid",                 try std.fmt.allocPrint(arena, "container:{s}", .{try image(arena, framework)}),
        "--entrypoint",        "perf",                           "zig_web_bench-bencher", "stat",
        "--field-separator=,", "--event=raw_syscalls:sys_enter", "--pid=1",
    }, .ignore, .inherit);
}

pub fn syscallCount(arena: std.mem.Allocator, io: Io) !u64 {
    defer remove(io, tracer);
    try exec(io, &.{ "docker", "kill", "--signal", "INT", tracer }, .ignore, .inherit);
    try exec(io, &.{ "docker", "wait", tracer }, .ignore, .inherit);
    const logs = try std.process.run(arena, io, .{ .argv = &.{ "docker", "logs", tracer } });
    var lines = std.mem.splitScalar(u8, logs.stderr, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "raw_syscalls:sys_enter") == null) continue;
        const count = line[0 .. std.mem.indexOfScalar(u8, line, ',') orelse continue];
        return std.fmt.parseInt(u64, count, 10) catch 0;
    }
    return error.NoSyscallCount;
}

fn image(arena: std.mem.Allocator, framework: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "zig_web_bench-{s}", .{framework});
}

fn remove(io: Io, container: []const u8) void {
    exec(io, &.{ "docker", "rm", "--force", container }, .ignore, .ignore) catch {};
}

const StdIo = std.process.SpawnOptions.StdIo;

fn exec(io: Io, argv: []const []const u8, stdout: StdIo, stderr: StdIo) !void {
    var child = try std.process.spawn(io, .{ .argv = argv, .stdout = stdout, .stderr = stderr });
    if (!(try child.wait(io)).success()) return error.DockerFailed;
}
