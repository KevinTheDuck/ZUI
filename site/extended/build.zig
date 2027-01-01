const std = @import("std");
const zui = @import("zui");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const app = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    // [add]
    app.addImport("zui", b.dependency("zui", .{ .target = target, .optimize = optimize }).module("zui"));
    zui.addExtensions(app, &.{"template"});
    // [/add]

    b.installArtifact(b.addExecutable(.{ .name = "extended", .root_module = app }));
    b.step("test", "Run the tests").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = app })).step);
}
