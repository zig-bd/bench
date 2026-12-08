const std = @import("std");
const shared = @import("shared_mod");
const Io = std.Io;
const http = std.http;

pub fn main(init: std.process.Init) !void {
    var threaded: Io.Threaded = .init(init.gpa, .{
        .async_limit = .limited(shared.thread_count - 1),
        .concurrent_limit = .limited(shared.connection_count),
    });
    defer threaded.deinit();
    const io = threaded.io();

    const address = try Io.net.IpAddress.parse("0.0.0.0", shared.port);
    var server = try address.listen(io, .{ .reuse_address = true, .kernel_backlog = shared.connection_count });
    defer server.deinit(io);

    var connections: Io.Group = .init;
    defer connections.cancel(io);

    std.debug.print("Started on port {d}\n", .{shared.port});
    while (true) {
        const stream = server.accept(io) catch |err| switch (err) {
            error.Canceled => return err,
            else => continue,
        };
        connections.concurrent(io, serve, .{ io, stream }) catch stream.close(io);
    }
}

fn serve(io: Io, stream: Io.net.Stream) void {
    defer stream.close(io);
    var recv_buffer: [4096]u8 = undefined;
    var send_buffer: [4096]u8 = undefined;
    var reader = stream.reader(io, &recv_buffer);
    var writer = stream.writer(io, &send_buffer);
    var server: http.Server = .init(&reader.interface, &writer.interface);

    while (true) {
        var req = server.receiveHead() catch return;
        handle(&req) catch return;
        if (!req.head.keep_alive) return;
    }
}

fn handle(req: *http.Server.Request) !void {
    const target = req.head.target;
    const path = target[0 .. std.mem.indexOfScalar(u8, target, '?') orelse target.len];
    const users = shared.response.users;

    if (req.head.method == .GET) {
        if (eql(path, "/")) return req.respond(shared.response.hello_world, .{});
        if (eql(path, "/httpz")) return req.respond("OK", .{});
        if (eql(path, "/api/users")) return json(req, .ok, users);
        if (std.mem.startsWith(u8, path, "/api/users/")) {
            const id = std.fmt.parseInt(usize, path["/api/users/".len..], 10) catch 0;
            if (id == 0 or id > users.len) return json(req, .bad_request, .{ .message = "Invalid ID" });
            return json(req, .ok, users[id - 1]);
        }
    }
    return req.respond("Not Found", .{ .status = .not_found });
}

fn json(req: *http.Server.Request, status: http.Status, value: anytype) !void {
    var buf: [256]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try std.json.Stringify.value(value, .{}, &w);
    try req.respond(w.buffered(), .{
        .status = status,
        .extra_headers = &.{.{ .name = "content-type", .value = "application/json" }},
    });
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
