//! Scenario tabs and OS / arch switch over the prerendered panels.
const std = @import("std");
const zx = @import("zx");

const web = zx.client.web;
const js = zx.client.js;
const gpa = zx.allocator;

const Selection = struct {
    scenario: []u8 = &.{},
    os: []u8 = &.{},
    arch: []u8 = &.{},
};

var sel: Selection = .{};

pub fn setup() void {
    const root = benchRoot() orelse return;
    defer root.deinit();

    sel.scenario = attrOr(root, "data-default-scenario", "text");
    sel.os = attrOr(root, "data-default-os", "linux");
    sel.arch = attrOr(root, "data-default-arch", "aarch64");

    root.addEventListener("click", .fromFn(onClick, .{}), null);
    // mouseleave doesn't bubble; drop focus so the hover menu closes.
    root.addEventListener("mouseout", .fromFn(onMouseOut, .{}), null);
    sync();
}

fn benchRoot() ?web.Element {
    const doc = web.document();
    defer doc.deinit();
    return doc.getElementById("bench-root");
}

fn attr(el: web.Element, name: []const u8) ?[]u8 {
    return (el.getAttribute(gpa, name) catch return null) orelse null;
}

fn attrOr(el: web.Element, name: []const u8, fallback: []const u8) []u8 {
    return attr(el, name) orelse gpa.dupe(u8, fallback) catch @panic("OOM");
}

fn replace(slot: *[]u8, value: []u8) void {
    gpa.free(slot.*);
    slot.* = value;
}

fn onClick(args: []const js.Value) void {
    if (args.len == 0) return;
    const ev: web.Event = .{ .h = args[0] };
    const target = ev.target() orelse return;
    defer target.deinit();
    const el = target.as(web.Element);

    if (el.closest("[data-scenario-tab]")) |tab| {
        defer tab.deinit();
        replace(&sel.scenario, attr(tab, "data-scenario-tab") orelse return);
        sync();
    } else if (el.closest("[data-os-btn]")) |btn| {
        defer btn.deinit();
        replace(&sel.os, attr(btn, "data-os-btn") orelse return);
        sync();
        btn.as(web.HTMLElement).blur();
    } else if (el.closest("[data-arch-btn]")) |btn| {
        defer btn.deinit();
        replace(&sel.arch, attr(btn, "data-arch-btn") orelse return);
        sync();
        btn.as(web.HTMLElement).blur();
    }
}

fn onMouseOut(args: []const js.Value) void {
    if (args.len == 0) return;
    const ev: web.MouseEvent = .{ .h = args[0] };
    const target = ev.target() orelse return;
    defer target.deinit();
    const side = target.as(web.Element).closest(".plat-side") orelse return;
    defer side.deinit();
    if (ev.relatedTarget()) |to| {
        defer to.deinit();
        if (side.contains(to)) return;
    }
    const focused = side.querySelector(":focus") orelse return;
    defer focused.deinit();
    focused.as(web.HTMLElement).blur();
}

fn markPressed(root: web.Element, comptime data_attr: []const u8, active: []const u8, active_class: []const u8) void {
    const list = root.querySelectorAll("[" ++ data_attr ++ "]");
    defer list.deinit();
    for (0..list.length()) |i| {
        const node = list.item(@intCast(i)) orelse continue;
        const el = node.as(web.Element);
        defer el.deinit();
        const id = attr(el, data_attr) orelse continue;
        defer gpa.free(id);
        const on = std.mem.eql(u8, id, active);
        const classes = el.classList();
        defer classes.deinit();
        _ = classes.toggle(active_class, on);
        el.setAttribute("aria-pressed", if (on) "true" else "false");
    }
}

fn showCurrent(root: web.Element, comptime data_attr: []const u8, comptime current_attr: []const u8, active: []const u8) void {
    const current = root.querySelector("[" ++ current_attr ++ "]") orelse return;
    defer current.deinit();
    const selector = std.fmt.allocPrint(gpa, "[" ++ data_attr ++ "=\"{s}\"]", .{active}) catch return;
    defer gpa.free(selector);
    const opt = root.querySelector(selector) orelse return;
    defer opt.deinit();
    const text = (opt.textContent(gpa) catch return) orelse return;
    defer gpa.free(text);
    current.setTextContent(std.mem.trim(u8, text, " \t\r\n"));
}

fn sync() void {
    const root = benchRoot() orelse return;
    defer root.deinit();

    markPressed(root, "data-scenario-tab", sel.scenario, "seg-btn-active");
    markPressed(root, "data-os-btn", sel.os, "plat-opt-active");
    markPressed(root, "data-arch-btn", sel.arch, "plat-opt-active");
    showCurrent(root, "data-os-btn", "data-os-current", sel.os);
    showCurrent(root, "data-arch-btn", "data-arch-current", sel.arch);

    const platform = std.fmt.allocPrint(gpa, "{s}-{s}", .{ sel.os, sel.arch }) catch return;
    defer gpa.free(platform);

    const panels = root.querySelectorAll(".chart-panel, .rank-panel");
    defer panels.deinit();
    for (0..panels.length()) |i| {
        const node = panels.item(@intCast(i)) orelse continue;
        const panel = node.as(web.Element);
        defer panel.deinit();
        const sc = attr(panel, "data-scenario") orelse continue;
        defer gpa.free(sc);
        const pl = attr(panel, "data-platform") orelse continue;
        defer gpa.free(pl);
        const match = std.mem.eql(u8, sc, sel.scenario) and std.mem.eql(u8, pl, platform);

        const classes = panel.classList();
        defer classes.deinit();
        _ = classes.toggle("chart-panel-active", match);
        _ = classes.toggle("rank-panel-active", match);
        if (match) panel.removeAttribute("hidden") else panel.setAttribute("hidden", "");
    }
}
