const std = @import("std");
const shared = @import("shared_mod");
const server = @import("std_server");
const zio = @import("zio");

pub fn main(init: std.process.Init) !void {
    var rt = try zio.Runtime.init(init.gpa, .{ .executors = .exact(shared.thread_count) });
    defer rt.deinit();
    try server.run(rt.io());
}
