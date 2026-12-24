const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const zui = b.dependency("zui", .{ .target = target, .optimize = optimize });

    const app = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zui", .module = zui.module("zui") }},
    });

    const exe = b.addExecutable(.{ .name = "counter", .root_module = app });
    b.installArtifact(exe);
    b.step("run", "Run the app").dependOn(&b.addRunArtifact(exe).step);

    const tests = b.addTest(.{ .root_module = app });
    b.step("test", "Run the tests").dependOn(&b.addRunArtifact(tests).step);
}
