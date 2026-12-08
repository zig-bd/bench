const std = @import("std");
const shared = @import("shared_mod");
const server = @import("std_server");

pub fn main(init: std.process.Init) !void {
    var threaded: std.Io.Threaded = .init(init.gpa, .{
        .async_limit = .limited(shared.thread_count - 1),
        .concurrent_limit = .limited(shared.connection_count),
    });
    defer threaded.deinit();
    try server.run(threaded.io());
}
