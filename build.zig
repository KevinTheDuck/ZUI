const std = @import("std");

const Feature = struct {
    name: []const u8,
    deps: []const []const u8 = &.{},
};

/// Ordered: a feature may only depend on features listed before it.
const features = [_]Feature{
    .{ .name = "core" },
    .{ .name = "anim", .deps = &.{"core"} },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_step = b.step("test", "Run every feature's tests");

    var modules: [features.len]*std.Build.Module = undefined;
    for (features, 0..) |f, i| {
        const mod = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{s}/root.zig", .{f.name})),
            .target = target,
            .optimize = optimize,
        });
        for (f.deps) |dep| mod.addImport(dep, modules[indexOf(dep, i)]);
        modules[i] = mod;
        const tests = b.addTest(.{ .name = f.name, .root_module = mod });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }

    const zui = b.addModule("zui", .{
        .root_source_file = b.path("src/zui.zig"),
        .target = target,
        .optimize = optimize,
    });
    for (features, modules) |f, mod| zui.addImport(f.name, mod);
}

fn indexOf(name: []const u8, before: usize) usize {
    for (features[0..before], 0..) |f, i| {
        if (std.mem.eql(u8, f.name, name)) return i;
    }
    std.debug.panic("feature dependency '{s}' must be listed earlier in build.zig", .{name});
}
