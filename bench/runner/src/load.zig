const std = @import("std");
const Io = std.Io;
const zio = @import("zio");
const zrk = @import("zrk");
const fig = @import("benchfig.zon");
const docker = @import("docker.zig");
const results = @import("results.zig");
const Run = results.Run;

pub fn run(gpa: std.mem.Allocator, arena: std.mem.Allocator, repo: []const u8, platform: []const u8, framework: []const u8, scenarios: []const []const u8) !void {
    var rt = try zio.Runtime.init(gpa, .{ .executors = .exact(fig.threads) });
    defer rt.deinit();
    const io = rt.io();

    try waitHealthy(io, framework);

    var runs: std.ArrayList(Run) = .empty;
    inline for (@typeInfo(@TypeOf(fig.scenarios)).@"struct".field_names) |name| {
        const scenario = @field(fig.scenarios, name);
        for (scenarios) |id| if (std.mem.eql(u8, id, scenario.id)) {
            var sum: Run = .{ .framework = framework, .scenario = scenario.id, .platform = platform };
            for (0..fig.runs) |i| {
                const warmup = i < fig.warmup_runs;
                const one = try measure(arena, io, framework, scenario, fig.duration_s);
                std.log.info("{s} {s} {d}/{d}: rps={d:.0}{s}", .{ framework, scenario.id, i + 1, fig.runs, one.rps, if (warmup) " (warmup)" else "" });
                if (!warmup) sum.add(one);
            }
            sum.divide(fig.runs - fig.warmup_runs);
            sum.syscalls_per_request = syscallsPerRequest(arena, io, framework, scenario) catch |err| blk: {
                std.log.warn("{s} {s}: syscall count unavailable: {t}", .{ framework, scenario.id, err });
                break :blk 0;
            };
            std.log.info("done {s}/{s}: rps={d:.0} p99={d:.2}ms syscalls/req={d:.2}", .{ framework, scenario.id, sum.rps, sum.latency_p99 * 1000, sum.syscalls_per_request });
            try runs.append(arena, sum);
        };
    }
    try results.writePartial(arena, io, repo, runs.items);
}

/// A separate, shorter run with perf attached, so tracing never touches the throughput runs.
fn syscallsPerRequest(arena: std.mem.Allocator, io: Io, framework: []const u8, scenario: anytype) !f64 {
    try docker.traceSyscalls(arena, io, framework);
    try io.sleep(.fromSeconds(1), .awake);
    const traced = try measure(arena, io, framework, scenario, fig.syscall_trace_s);
    const count = try docker.syscallCount(arena, io);
    if (traced.requests == 0) return error.NoRequests;
    return @as(f64, @floatFromInt(count)) / @as(f64, @floatFromInt(traced.requests));
}

fn measure(arena: std.mem.Allocator, io: Io, host: []const u8, scenario: anytype, duration_s: u64) !Run {
    const url = try std.fmt.allocPrint(arena, "http://{s}:{d}{s}", .{ host, fig.port, scenario.path });
    const headers: []const zrk.cli.Header = if (scenario.content_type.len == 0)
        &.{}
    else
        &.{.{ .name = "Content-Type", .value = scenario.content_type }};

    var cfg: zrk.cli.Config = .{
        .threads = fig.threads,
        .connections = fig.connections,
        .duration_ns = duration_s * std.time.ns_per_s,
        .rate = fig.rate,
        .closed = fig.closed,
        .timeout_ns = fig.timeout_s * std.time.ns_per_s,
        .interval_ns = std.time.ns_per_s,
        .method = scenario.method,
        .body = scenario.body,
        .headers = headers,
        .url = try zrk.cli.parseUrl(url),
    };
    const report = try zrk.runner.run(arena, io, &cfg, 0, null, null, null);
    const snap = report.snapshot;
    const completed = snap.counters.completed;
    const attempts = completed + snap.counters.socketErrors() + snap.counters.deadline_errors + snap.counters.status_errors;
    const rps = if (fig.closed and report.end_rate > 0)
        report.end_rate
    else if (report.elapsed_s > 0)
        @as(f64, @floatFromInt(completed)) / report.elapsed_s
    else
        0;
    const us = 1_000_000.0;
    return .{
        .rps = rps,
        .average = snap.hist.mean() / us,
        .fastest = @as(f64, @floatFromInt(snap.hist.min())) / us,
        .slowest = @as(f64, @floatFromInt(snap.hist.max())) / us,
        .success_rate = if (attempts == 0) 0 else @as(f64, @floatFromInt(completed)) / @as(f64, @floatFromInt(attempts)),
        .latency_p50 = @as(f64, @floatFromInt(snap.hist.valueAtPercentile(50))) / us,
        .latency_p95 = @as(f64, @floatFromInt(snap.hist.valueAtPercentile(95))) / us,
        .latency_p99 = @as(f64, @floatFromInt(snap.hist.valueAtPercentile(99))) / us,
        .achieved_rate = rps,
        .target_rate = if (fig.closed) rps else @floatFromInt(fig.rate),
        .error_rate = zrk.report.errorRate(snap.counters),
        .requests = completed,
    };
}

fn waitHealthy(io: Io, host: []const u8) !void {
    for (0..90) |_| {
        if (probe(io, host)) return;
        try io.sleep(.fromMilliseconds(200), .awake);
    }
    return error.FrameworkNotHealthy;
}

fn probe(io: Io, host: []const u8) bool {
    const address = zrk.runner.resolveAddress(io, host, fig.port) catch return false;
    const stream = address.connect(io, .{
        .mode = .stream,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(1), .clock = .awake } },
    }) catch return false;
    defer stream.close(io);

    var wbuf: [128]u8 = undefined;
    var rbuf: [128]u8 = undefined;
    var w = stream.writer(io, &wbuf);
    var r = stream.reader(io, &rbuf);
    w.interface.writeAll("GET /httpz HTTP/1.1\r\nHost: bench\r\nConnection: close\r\n\r\n") catch return false;
    w.interface.flush() catch return false;

    // A server that accepts but never answers must not hang the suite.
    var pfd = [_]std.posix.pollfd{.{ .fd = stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
    if ((std.posix.poll(&pfd, 2000) catch return false) == 0) return false;
    const line = r.interface.takeDelimiterInclusive('\n') catch return false;
    return std.mem.startsWith(u8, line, "HTTP/1.") and std.mem.indexOf(u8, line, " 200") != null;
}
