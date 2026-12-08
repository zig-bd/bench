//! "Save as PNG" via html-to-image. Runs in a click handler, so sleeps and
//! awaits suspend through JSPI while the page keeps painting.
const std = @import("std");
const zx = @import("zx");

const web = zx.client.web;
const js = zx.client.js;
const gpa = zx.allocator;

const lib_url = "https://cdn.jsdelivr.net/npm/html-to-image@1.11.13/dist/html-to-image.js";
const lib_global = "htmlToImage";
const export_pad = "24px";

var busy = false;

pub fn save() void {
    if (busy) return;
    busy = true;
    defer busy = false;

    const doc = web.document();
    defer doc.deinit();
    const root = doc.getElementById("export-root") orelse return;
    defer root.deinit();
    const body = doc.body() orelse return;
    defer body.deinit();

    setButtonBusy(doc, true);
    defer setButtonBusy(doc, false);

    // Cover the page first so the layout tweaks for export are not visible.
    const overlay = doc.createElement("div", null);
    defer overlay.deinit();
    overlay.setClassName("export-loading-overlay");
    overlay.setAttribute("aria-live", "polite");
    overlay.setAttribute("aria-busy", "true");
    overlay.setInnerHTML(
        \\<div class="export-loading-card"><span class="export-loading-spin"></span><span>Generating image...</span></div>
    );
    body.appendChild(overlay).deinit();
    defer overlay.remove();
    classes(body.as(web.Element), "export-busy", true);
    defer classes(body.as(web.Element), "export-busy", false);

    sleepMs(50);

    var styles: Snapshots = .{};
    defer styles.restore();
    layoutForExport(&styles, root, doc);

    // A wrapper with padding (not padding on the card) keeps a transparent gutter
    // for the shadow: under border-box, padding on #export-root would inset content.
    const parent = root.parentNode() orelse return;
    defer parent.deinit();
    const next = root.nextSibling();
    defer if (next) |n| n.deinit();
    const shell = doc.createElement("div", null);
    defer shell.deinit();
    shell.setClassName("export-shell");
    shell.setAttribute("style", "display:block;padding:" ++ export_pad ++ ";background:transparent;box-sizing:content-box;width:max-content;");
    parent.insertBefore(shell, root).deinit();
    shell.appendChild(root).deinit();
    defer {
        if (next) |n| parent.insertBefore(root, n).deinit() else parent.appendChild(root).deinit();
        shell.remove();
    }

    sleepMs(100);

    const data_url = render(shell) catch |err| {
        zx.log.err("save chart failed: {s}", .{@errorName(err)});
        return;
    };
    defer gpa.free(data_url);
    download(doc, data_url);
}

/// Bars are snapped to their final height so no mid-animation frame is captured.
fn layoutForExport(styles: *Snapshots, root: web.Element, doc: web.Document) void {
    styles.take(root);
    setStyle(root, "width", "800px");
    setStyle(root, "overflow", "hidden");
    setStyle(root, "border-radius", "0.85rem");
    setStyle(root, "background", "#121820");
    setStyle(root, "box-shadow", "0 16px 40px -12px rgba(0, 0, 0, 0.55)");

    eachMatch(root, ".bar", styles, struct {
        fn f(el: web.Element) void {
            setStyle(el, "animation", "none");
            setStyle(el, "transform", "none");
            setStyle(el, "opacity", "0.92");
        }
    }.f);
    eachMatch(root, ".github-info, .export-chrome", styles, struct {
        fn f(el: web.Element) void {
            setStyle(el, "display", "none");
        }
    }.f);
    eachMatch(root, ".website-url", styles, struct {
        fn f(el: web.Element) void {
            setStyle(el, "display", "flex");
        }
    }.f);

    if (doc.getElementById("save-png-btn")) |btn| {
        defer btn.deinit();
        styles.take(btn);
        setStyle(btn, "visibility", "hidden");
    }
}

fn render(node: web.Element) ![]u8 {
    try ensureLib();
    const lib = try js.global.get(js.Object, lib_global);
    defer lib.deinit();
    const promise = try lib.call(js.Value, "toPng", .{ node, .{
        .cacheBust = true,
        .pixelRatio = 2,
        .backgroundColor = null,
    } });
    const result = try js.awaitValue(promise);
    defer result.deinit();
    return result.string(gpa);
}

fn libLoaded() bool {
    const v = js.global.get(js.Value, lib_global) catch return false;
    defer v.deinit();
    return v.typeOf() == .object;
}

var lib_requested = false;

fn ensureLib() !void {
    if (libLoaded()) return;
    if (!lib_requested) {
        lib_requested = true;
        const doc = web.document();
        defer doc.deinit();
        const script = doc.createElement("script", null);
        defer script.deinit();
        script.as(web.HTMLScriptElement).setSrc(lib_url);
        const head = doc.head() orelse return error.NoHead;
        defer head.deinit();
        head.appendChild(script).deinit();
    }
    var waited: u32 = 0;
    while (!libLoaded()) : (waited += 50) {
        if (waited >= 15_000) {
            lib_requested = false;
            return error.LibraryLoadTimeout;
        }
        sleepMs(50);
    }
}

fn download(doc: web.Document, data_url: []const u8) void {
    var date_buf: [16]u8 = undefined;
    var name_buf: [64]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "zig-web-frameworks-benchmark-{s}.png", .{todayIso(&date_buf)}) catch "zig-web-frameworks-benchmark.png";
    const link = doc.createElement("a", null);
    defer link.deinit();
    const a = link.as(web.HTMLAnchorElement);
    a.setDownload(name);
    a.setHref(data_url);
    a.click();
}

fn todayIso(buf: *[16]u8) []const u8 {
    const now = std.Io.Timestamp.now(zx.io.Web.io(), .real).toSeconds();
    const secs: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(now, 0)) };
    const yd = secs.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{ yd.year, md.month.numeric(), md.day_index + 1 }) catch "";
}

fn setButtonBusy(doc: web.Document, on: bool) void {
    const btn = doc.getElementById("save-png-btn") orelse return;
    defer btn.deinit();
    btn.as(web.HTMLButtonElement).setDisabled(on);
    classes(btn, "save-png-btn-busy", on);
    toggleHidden(btn, "[data-save-idle]", on);
    toggleHidden(btn, "[data-save-busy]", !on);
}

fn toggleHidden(root: web.Element, selector: []const u8, hidden: bool) void {
    const el = root.querySelector(selector) orelse return;
    defer el.deinit();
    if (hidden) el.setAttribute("hidden", "") else el.removeAttribute("hidden");
}

fn classes(el: web.Element, name: []const u8, on: bool) void {
    const list = el.classList();
    defer list.deinit();
    _ = list.toggle(name, on);
}

fn setStyle(el: web.Element, property: []const u8, value: []const u8) void {
    const style = el.as(web.HTMLElement).style();
    defer style.deinit();
    style.setProperty(property, value, null);
}

fn sleepMs(ms: i64) void {
    zx.io.Web.io().sleep(.fromMilliseconds(ms), .awake) catch {};
}

fn eachMatch(root: web.Element, selector: []const u8, styles: *Snapshots, comptime apply: fn (web.Element) void) void {
    const list = root.querySelectorAll(selector);
    defer list.deinit();
    for (0..list.length()) |i| {
        const node = list.item(@intCast(i)) orelse continue;
        const el = node.as(web.Element);
        defer el.deinit();
        styles.take(el);
        apply(el);
    }
}

const Snapshots = struct {
    items: std.ArrayList(Item) = .empty,

    const Item = struct { el: web.Element, style: ?[]u8 };

    fn take(self: *Snapshots, el: web.Element) void {
        const style = el.getAttribute(gpa, "style") catch return;
        self.items.append(gpa, .{ .el = .{ .h = el.h.dup() }, .style = style }) catch {
            if (style) |s| gpa.free(s);
        };
    }

    fn restore(self: *Snapshots) void {
        for (self.items.items) |item| {
            if (item.style) |s| {
                item.el.setAttribute("style", s);
                gpa.free(s);
            } else item.el.removeAttribute("style");
            item.el.deinit();
        }
        self.items.deinit(gpa);
    }
};
