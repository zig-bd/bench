const std = @import("std");
const Io = std.Io;
const fig = @import("benchfig.zon");
const Catalog = @import("Catalog.zig");

pub const Run = struct {
    framework: []const u8 = "",
    scenario: []const u8 = "",
    platform: []const u8 = "",
    rps: f64 = 0,
    average: f64 = 0,
    fastest: f64 = 0,
    slowest: f64 = 0,
    success_rate: f64 = 0,
    latency_p50: f64 = 0,
    latency_p95: f64 = 0,
    latency_p99: f64 = 0,
    achieved_rate: f64 = 0,
    target_rate: f64 = 0,
    error_rate: f64 = 0,
    requests: u64 = 0,
    syscalls_per_request: f64 = 0,

    const info = @typeInfo(Run).@"struct";

    pub fn add(self: *Run, other: Run) void {
        inline for (info.field_names, info.field_types) |name, T| switch (T) {
            f64, u64 => @field(self, name) += @field(other, name),
            else => {},
        };
    }

    pub fn divide(self: *Run, n: u32) void {
        inline for (info.field_names, info.field_types) |name, T| switch (T) {
            f64 => @field(self, name) /= @floatFromInt(n),
            u64 => @field(self, name) /= n,
            else => {},
        };
    }
};

const Partial = struct { runs: []const Run = &.{} };

const Platform = struct { id: []const u8, os: []const u8, arch: []const u8, label: []const u8 };

const platforms = [_]Platform{
    .{ .id = "linux-x86_64", .os = "linux", .arch = "x86_64", .label = "Linux x86_64" },
    .{ .id = "linux-aarch64", .os = "linux", .arch = "aarch64", .label = "Linux aarch64" },
    .{ .id = "macos-x86_64", .os = "macos", .arch = "x86_64", .label = "macOS x86_64" },
    .{ .id = "macos-aarch64", .os = "macos", .arch = "aarch64", .label = "macOS aarch64" },
    .{ .id = "windows-x86_64", .os = "windows", .arch = "x86_64", .label = "Windows x86_64" },
    .{ .id = "windows-aarch64", .os = "windows", .arch = "aarch64", .label = "Windows aarch64" },
};

pub fn platformId(arena: std.mem.Allocator, env: *const std.process.Environ.Map) ![]const u8 {
    if (env.get("BENCH_PLATFORM")) |id| if (id.len > 0) return id;
    const uname = std.posix.uname();
    const os = try std.ascii.allocLowerString(arena, std.mem.sliceTo(&uname.sysname, 0));
    const arch = std.mem.sliceTo(&uname.machine, 0);
    return std.fmt.allocPrint(arena, "{s}-{s}", .{
        if (std.mem.eql(u8, os, "darwin")) "macos" else os,
        if (std.mem.eql(u8, arch, "arm64")) "aarch64" else if (std.mem.eql(u8, arch, "amd64")) "x86_64" else arch,
    });
}

fn partialPath(arena: std.mem.Allocator, repo: []const u8, framework: []const u8, platform: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s}/app/.bench-{s}-{s}.zon", .{ repo, framework, platform });
}

fn readZon(comptime T: type, arena: std.mem.Allocator, io: Io, path: []const u8) !T {
    const source = try Io.Dir.cwd().readFileAllocOptions(io, path, arena, .limited(1 << 20), .of(u8), 0);
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(T, .{ .gpa = arena, .arena = arena, .source = source, .diagnostics = &diagnostics, .ignore_unknown_fields = true });
}

fn writeZon(io: Io, path: []const u8, value: anytype) !void {
    const file = try Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var fw = file.writer(io, &buf);
    try std.zon.stringify.serialize(value, .{}, &fw.interface);
    try fw.interface.writeByte('\n');
    try fw.interface.flush();
}

/// Writes `fresh` as the framework's partial, keeping earlier runs of scenarios not re-run.
pub fn writePartial(arena: std.mem.Allocator, io: Io, repo: []const u8, fresh: []const Run) !void {
    if (fresh.len == 0) return;
    const path = try partialPath(arena, repo, fresh[0].framework, fresh[0].platform);

    var runs: std.ArrayList(Run) = .empty;
    if (readZon(Partial, arena, io, path)) |prev| {
        for (prev.runs) |r| {
            if (!contains(fresh, r.scenario)) try runs.append(arena, r);
        }
    } else |_| {}
    try runs.appendSlice(arena, fresh);
    try writeZon(io, path, Partial{ .runs = runs.items });
}

fn contains(runs: []const Run, scenario: []const u8) bool {
    for (runs) |r| {
        if (std.mem.eql(u8, r.scenario, scenario)) return true;
    }
    return false;
}

pub fn merge(arena: std.mem.Allocator, io: Io, repo: []const u8, catalog: Catalog) !void {
    var runs: std.ArrayList(Run) = .empty;
    var seen: [platforms.len]bool = @splat(false);
    for (catalog.frameworks) |fw| {
        for (platforms, &seen) |pl, *pl_seen| {
            const partial = readZon(Partial, arena, io, try partialPath(arena, repo, fw.name, pl.id)) catch continue;
            for (partial.runs) |r| {
                if (!fw.supports(r.scenario)) continue;
                try runs.append(arena, r);
                pl_seen.* = true;
            }
        }
    }
    if (runs.items.len == 0) return error.NoResults;

    var scenarios: std.ArrayList(Scenario) = .empty;
    inline for (@typeInfo(@TypeOf(fig.scenarios)).@"struct".field_names) |name| {
        const s = @field(fig.scenarios, name);
        try scenarios.append(arena, .{ .id = s.id, .label = s.label, .description = s.description, .path = s.path, .method = s.method });
    }

    var ordered: std.ArrayList(Platform) = .empty;
    for ([_]bool{ true, false }) |with_runs| {
        for (platforms, seen) |pl, s| if (s == with_runs) try ordered.append(arena, pl);
    }

    const meta_platform = platformInfo(runs.items[0].platform);
    const uname = std.posix.uname();
    const path = try std.fmt.allocPrint(arena, "{s}/app/results.zon", .{repo});
    try writeZon(io, path, .{
        .meta = .{
            .generated_at = try std.fmt.allocPrint(arena, "{d}", .{Io.Timestamp.now(io, .real).toSeconds()}),
            .tool = "zrk",
            .mode = "docker",
            .config = .{
                .runs = fig.runs,
                .warmup_runs = fig.warmup_runs,
                .connections = fig.connections,
                .threads = fig.threads,
                .duration_s = fig.duration_s,
                .closed = fig.closed,
                .rate = fig.rate,
                .port = fig.port,
            },
            .platform = .{
                .id = meta_platform.id,
                .os = meta_platform.os,
                .os_version = std.mem.sliceTo(&uname.release, 0),
                .arch = meta_platform.arch,
                .label = meta_platform.label,
                .hostname = "bench",
            },
        },
        .scenarios = scenarios.items,
        .platforms = ordered.items,
        .runs = runs.items,
    });
    std.log.info("merged {d} runs → {s}", .{ runs.items.len, path });
}

const Scenario = struct { id: []const u8, label: []const u8, description: []const u8, path: []const u8, method: []const u8 };

fn platformInfo(id: []const u8) Platform {
    for (platforms) |pl| {
        if (std.mem.eql(u8, pl.id, id)) return pl;
    }
    return .{ .id = id, .os = "linux", .arch = "x86_64", .label = id };
}
