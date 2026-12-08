//! Benchmarks every enabled framework in Docker and writes `app/results.zon`.
//!
//!   bencher [framework...]              build, start and load-test each framework, then merge
//!   bencher --merge                     merge existing partials only
//!   bencher --load <framework> <a,b>    (internal) load-test a running framework
//!
//! Env: BENCH_REPO (default /repo), BENCH_NETWORK, BENCH_SCENARIOS, BENCH_PLATFORM, BENCH_SKIP_BUILD.

const std = @import("std");
const Catalog = @import("Catalog.zig");
const docker = @import("docker.zig");
const load = @import("load.zig");
const results = @import("results.zig");

const max_attempts = 3;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const env = init.environ_map;
    const args = (try init.minimal.args.toSlice(arena))[1..];
    const repo = env.get("BENCH_REPO") orelse "/repo";
    const platform = try results.platformId(arena, env);

    if (args.len == 3 and std.mem.eql(u8, args[0], "--load")) {
        return load.run(init.gpa, arena, repo, platform, args[1], try splitCsv(arena, args[2]));
    }

    const catalog = try Catalog.load(arena, io, repo);
    if (args.len == 1 and std.mem.eql(u8, args[0], "--merge")) {
        return results.merge(arena, io, repo, catalog);
    }

    const frameworks = try catalog.select(arena, args);
    const wanted = if (env.get("BENCH_SCENARIOS")) |raw| try splitCsv(arena, raw) else null;
    const network = env.get("BENCH_NETWORK") orelse "zig_web_bench";

    if (!isSet(env.get("BENCH_SKIP_BUILD"))) {
        for (frameworks) |fw| try docker.build(arena, io, repo, fw);
    }
    for (frameworks) |fw| {
        const scenarios = try fw.scenarios(arena, wanted);
        if (scenarios.len == 0) {
            std.log.info("skip {s}: no supported scenarios selected", .{fw.name});
            continue;
        }
        std.log.info("── {s}: {s}", .{ fw.name, try std.mem.join(arena, ",", scenarios) });
        try benchFramework(arena, io, network, fw, scenarios);
    }
    try results.merge(arena, io, repo, catalog);
}

/// A child process, so a crashed load run (io_uring under some VMs) can be retried.
fn benchFramework(arena: std.mem.Allocator, io: std.Io, network: []const u8, fw: Catalog.Framework, scenarios: []const []const u8) !void {
    const self = try std.process.executablePathAlloc(io, arena);
    defer docker.stop(arena, io, fw);
    for (1..max_attempts + 1) |attempt| {
        try docker.start(arena, io, network, fw);
        var child = try std.process.spawn(io, .{ .argv = &.{ self, "--load", fw.name, try std.mem.join(arena, ",", scenarios) } });
        const term = try child.wait(io);
        if (term.success()) return;
        std.log.warn("{s}: load run {f} (attempt {d}/{d})", .{ fw.name, term, attempt, max_attempts });
    }
    return error.BenchFailed;
}

fn splitCsv(arena: std.mem.Allocator, raw: []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, raw, ", \t\r\n");
    while (it.next()) |item| try list.append(arena, item);
    return list.items;
}

fn isSet(value: ?[]const u8) bool {
    const v = value orelse return false;
    return v.len > 0 and !std.mem.eql(u8, v, "0") and !std.mem.eql(u8, v, "false");
}
