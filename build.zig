const std = @import("std");

const Feature = struct {
    name: []const u8,
    deps: []const []const u8 = &.{},
    sdl: bool = false,
};

/// Ordered: a feature may only depend on features listed before it.
const features = [_]Feature{
    .{ .name = "core" },
    .{ .name = "anim", .deps = &.{"core"} },
    .{ .name = "scene", .deps = &.{"core"} },
    .{ .name = "platform", .sdl = true },
    .{ .name = "render", .deps = &.{ "core", "scene", "platform" }, .sdl = true },
};

const shader_dir = "src/render/backend/sdl_gpu/shaders";
const shader_programs = [_][]const u8{ "quad", "shadow", "mono_sprite", "poly_sprite", "blur" };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const sdl = b.dependency("sdl", .{ .target = target, .optimize = optimize }).module("sdl3");
    const test_step = b.step("test", "Run every feature's tests");

    var modules: [features.len]*std.Build.Module = undefined;
    for (features, 0..) |f, i| {
        const mod = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{s}/root.zig", .{f.name})),
            .target = target,
            .optimize = optimize,
        });
        for (f.deps) |dep| mod.addImport(dep, modules[indexOf(dep, i)]);
        if (f.sdl) mod.addImport("sdl3", sdl);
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

    addExample(b, "hello", zui, target, optimize);
    addExample(b, "card", zui, target, optimize);
    addExample(b, "sprites", zui, target, optimize);
    addExample(b, "effects", zui, target, optimize);
    addShaderStep(b);
}

fn indexOf(name: []const u8, before: usize) usize {
    for (features[0..before], 0..) |f, i| {
        if (std.mem.eql(u8, f.name, name)) return i;
    }
    std.debug.panic("feature dependency '{s}' must be listed earlier in build.zig", .{name});
}

fn addExample(
    b: *std.Build,
    comptime name: []const u8,
    zui: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const exe = b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/" ++ name ++ "/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }),
    });
    const install = b.addInstallArtifact(exe, .{});
    b.step(name, "Build the " ++ name ++ " example").dependOn(&install.step);
    const run = b.addRunArtifact(exe);
    run.step.dependOn(&install.step);
    b.step("run-" ++ name, "Run the " ++ name ++ " example").dependOn(&run.step);
}

/// Regenerates the committed shader blobs. Needs glslc, spirv-cross and dxc on PATH.
fn addShaderStep(b: *std.Build) void {
    const Stage = struct { ext: []const u8, entry: []const u8, profile: []const u8 };
    const stages = [_]Stage{
        .{ .ext = "vert", .entry = "vs_main", .profile = "vs_6_0" },
        .{ .ext = "frag", .entry = "ps_main", .profile = "ps_6_0" },
    };
    const update = b.addUpdateSourceFiles();
    const common = b.path(shader_dir ++ "/common.hlsl");
    for (shader_programs) |program| {
        const src = b.path(b.fmt("{s}/{s}.hlsl", .{ shader_dir, program }));
        for (stages) |st| {
            const spv = b.addSystemCommand(&.{ "glslc", "-x", "hlsl", "--target-env=vulkan1.0", "-O", "-fauto-combined-image-sampler" });
            spv.addArgs(&.{ b.fmt("-fshader-stage={s}", .{st.ext}), b.fmt("-fentry-point={s}", .{st.entry}), "-o" });
            const spv_out = spv.addOutputFileArg("shader.spv");
            spv.addFileArg(src);
            spv.addFileInput(common);

            const msl = b.addSystemCommand(&.{ "spirv-cross", "--msl", "--msl-version", "20100", "--output" });
            const msl_out = msl.addOutputFileArg("shader.msl");
            msl.addFileArg(spv_out);

            const dxil = b.addSystemCommand(&.{ "dxc", "-Wno-ignored-attributes", "-T", st.profile, "-E", st.entry, "-Fo" });
            const dxil_out = dxil.addOutputFileArg("shader.dxil");
            dxil.addFileArg(src);
            dxil.addFileInput(common);

            const base = b.fmt("{s}/bin/{s}.{s}", .{ shader_dir, program, st.ext });
            update.addCopyFileToSource(spv_out, b.fmt("{s}.spv", .{base}));
            update.addCopyFileToSource(msl_out, b.fmt("{s}.msl", .{base}));
            update.addCopyFileToSource(dxil_out, b.fmt("{s}.dxil", .{base}));
        }
    }
    b.step("shaders", "Compile HLSL shaders to SPIR-V, MSL and DXIL").dependOn(&update.step);
}
