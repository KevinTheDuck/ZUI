const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const template = b.addModule("template", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // An app gives the module its own ZUI. The rest is for working on the extension.
    if (!b.isRoot()) return;
    const dep = b.lazyDependency("zui", .{ .target = target, .optimize = optimize }) orelse return;
    template.addImport("zui", dep.module("zui"));

    const tests = b.addTest(.{ .root_module = template });
    b.step("test", "Run the tests").dependOn(&b.addRunArtifact(tests).step);

    const example = b.addExecutable(.{ .name = "example", .root_module = b.createModule(.{
        .root_source_file = b.path("example/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zui", .module = dep.module("zui") },
            .{ .name = "template", .module = template },
        },
    }) });
    b.installArtifact(example);
    b.step("run", "Run the example").dependOn(&b.addRunArtifact(example).step);
}
