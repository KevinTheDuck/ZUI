const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The module applications import: `.weft = .{ .path = "../weft" }` in build.zig.zon, then
    // `exe.root_module.addImport("weft", b.dependency("weft", .{}).module("weft"))`.
    const weft = b.addModule("weft", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const tests = b.addTest(.{ .root_module = weft });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run the library's unit tests");
    test_step.dependOn(&run_tests.step);
}
