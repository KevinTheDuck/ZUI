//! Screenshots, taken with a program of the system's. On macOS `run.mjs` starts it: an app that was
//! opened needs a permission of its own to record the screen.

const std = @import("std");
const zui = @import("zui");
const System = @import("input.zig").System;

pub fn capture(gpa: std.mem.Allocator, io: std.Io, system: System, folder: []const u8, name: []const u8) !void {
    const path = try std.fs.path.join(gpa, &.{ folder, name });
    defer gpa.free(path);
    if (system == .macos) return request(gpa, io, path);
    const script = try std.fmt.allocPrint(gpa,
        \\Add-Type -AssemblyName System.Drawing, System.Windows.Forms
        \\$b = [System.Windows.Forms.SystemInformation]::VirtualScreen
        \\$i = New-Object System.Drawing.Bitmap $b.Width, $b.Height
        \\[System.Drawing.Graphics]::FromImage($i).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
        \\$i.Save('{s}')
    , .{path});
    defer gpa.free(script);
    const result = try std.process.run(gpa, io, .{ .argv = switch (system) {
        .macos => unreachable,
        .windows => &.{ "powershell", "-NoProfile", "-Command", script },
        .x11 => &.{ "import", "-window", "root", path },
        .wayland => &.{ "grim", path },
    } });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    if (result.term != .exited or result.term.exited != 0) return error.CaptureFailed;
}

/// Asks for a screenshot with a file beside it, which is removed once the screenshot is there.
fn request(gpa: std.mem.Allocator, io: std.Io, path: []const u8) !void {
    const wanted = try std.fmt.allocPrint(gpa, "{s}.wanted", .{path});
    defer gpa.free(wanted);
    const cwd = std.Io.Dir.cwd();
    try cwd.writeFile(io, .{ .sub_path = wanted, .data = "" });
    for (0..200) |_| {
        try io.sleep(.fromMilliseconds(50), .awake);
        cwd.access(io, wanted, .{}) catch return cwd.access(io, path, .{}) catch error.CaptureFailed;
    }
    return error.CaptureFailed;
}

/// How many pixels of the screen have about the color `wanted`; displays shift colors a little.
pub fn count(gpa: std.mem.Allocator, io: std.Io, system: System, folder: []const u8, wanted: [3]u8) !usize {
    const slack = 70;
    const name = "screen.png";
    try capture(gpa, io, system, folder, name);
    const path = try std.fs.path.join(gpa, &.{ folder, name });
    defer gpa.free(path);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 28));
    defer gpa.free(bytes);
    const image = try zui.Image.decode(gpa, bytes);
    defer image.destroy(gpa);
    const pixels = image.levels[0].pixels;
    var seen: usize = 0;
    var i: usize = 0;
    while (i < pixels.len) : (i += 4) {
        seen += for (wanted, pixels[i..][0..3]) |a, b| {
            if (@max(a, b) - @min(a, b) > slack) break 0;
        } else 1;
    }
    return seen;
}
