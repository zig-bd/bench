//! Enabled frameworks from `frameworks/<name>/build.zig.zon` `.meta`.
const Catalog = @This();

const std = @import("std");
const Io = std.Io;
const fig = @import("benchfig.zon");

frameworks: []const Framework,

pub const Framework = struct {
    name: []const u8,
    /// Relative to the repo root.
    dockerfile: []const u8,
    privileged: bool,
    unsupported_scenarios: []const []const u8,

    pub fn supports(self: Framework, scenario: []const u8) bool {
        for (self.unsupported_scenarios) |id| {
            if (std.mem.eql(u8, id, scenario)) return false;
        }
        return true;
    }

    pub fn scenarios(self: Framework, arena: std.mem.Allocator, wanted: ?[]const []const u8) ![]const []const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        inline for (@typeInfo(@TypeOf(fig.scenarios)).@"struct".field_names) |name| {
            const id = @field(fig.scenarios, name).id;
            if (self.supports(id) and (wanted == null or has(wanted.?, id))) try list.append(arena, id);
        }
        return list.items;
    }
};

const Meta = struct {
    disabled: bool = false,
    privileged: bool = false,
    unsupported_scenarios: []const []const u8 = &.{},
};

pub fn load(arena: std.mem.Allocator, io: Io, repo: []const u8) !Catalog {
    const root = try std.fs.path.join(arena, &.{ repo, "frameworks" });
    var dir = try Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
    defer dir.close(io);

    var list: std.ArrayList(Framework) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        const name = try arena.dupe(u8, entry.name);
        const zon = dir.readFileAllocOptions(io, try std.fs.path.join(arena, &.{ name, "build.zig.zon" }), arena, .limited(1 << 20), .of(u8), 0) catch continue;
        var diagnostics: std.zon.parse.Diagnostics = undefined;
        const pkg = try std.zon.parse.fromSlice(struct { meta: Meta = .{} }, .{ .gpa = arena, .arena = arena, .source = zon, .diagnostics = &diagnostics, .ignore_unknown_fields = true });
        if (pkg.meta.disabled) continue;

        const own_dockerfile = try std.fs.path.join(arena, &.{ "frameworks", name, "Dockerfile" });
        const has_own = if (dir.access(io, try std.fs.path.join(arena, &.{ name, "Dockerfile" }), .{})) true else |_| false;
        try list.append(arena, .{
            .name = name,
            .dockerfile = if (has_own) own_dockerfile else "frameworks/Dockerfile",
            .privileged = pkg.meta.privileged,
            .unsupported_scenarios = pkg.meta.unsupported_scenarios,
        });
    }

    std.mem.sort(Framework, list.items, {}, struct {
        fn lessThan(_: void, a: Framework, b: Framework) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lessThan);
    return .{ .frameworks = list.items };
}

pub fn select(self: Catalog, arena: std.mem.Allocator, names: []const []const u8) ![]const Framework {
    if (names.len == 0) return self.frameworks;
    const out = try arena.alloc(Framework, names.len);
    for (names, out) |name, *fw| {
        fw.* = self.find(name) orelse {
            std.log.err("unknown or disabled framework '{s}'", .{name});
            return error.UnknownFramework;
        };
    }
    return out;
}

fn find(self: Catalog, name: []const u8) ?Framework {
    for (self.frameworks) |fw| {
        if (std.mem.eql(u8, fw.name, name)) return fw;
    }
    return null;
}

fn has(list: []const []const u8, id: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item, id)) return true;
    }
    return false;
}
