const std = @import("std");

const Feature = struct {
    name: []const u8,
    deps: []const []const u8 = &.{},
    sdl: bool = false,
    /// Imports FreeType and HarfBuzz as `fonts`.
    fonts: bool = false,
    /// Links stb_image and libwebp, which it decodes images with.
    codecs: bool = false,
    /// Links md4c, which it parses Markdown with.
    md4c: bool = false,
};

/// Ordered: a feature may only depend on features listed before it.
const features = [_]Feature{
    .{ .name = "trace" },
    .{ .name = "core" },
    .{ .name = "anim", .deps = &.{"core"} },
    .{ .name = "reactive", .deps = &.{"core"} },
    .{ .name = "scene", .deps = &.{"core"} },
    .{ .name = "image", .deps = &.{"core"}, .codecs = true },
    .{ .name = "markdown", .deps = &.{"core"}, .md4c = true },
    .{ .name = "syntax" },
    .{ .name = "platform", .deps = &.{"core"}, .sdl = true },
    .{ .name = "render", .deps = &.{ "trace", "core", "scene", "platform" }, .sdl = true },
    .{ .name = "text", .deps = &.{ "core", "scene" }, .fonts = true },
    .{ .name = "style", .deps = &.{ "core", "anim", "scene", "text" } },
    .{ .name = "layout", .deps = &.{ "trace", "core", "style", "text" } },
    .{ .name = "element", .deps = &.{ "trace", "core", "anim", "scene", "text", "style", "layout", "image" }, .fonts = true },
    .{ .name = "input", .deps = &.{ "core", "scene", "text", "style", "element" } },
    .{ .name = "a11y", .deps = &.{ "core", "scene", "platform", "text", "style", "element", "input" } },
    .{ .name = "app", .deps = &.{ "trace", "core", "anim", "reactive", "scene", "platform", "render", "text", "style", "element", "input", "image", "a11y" }, .fonts = true },
    .{ .name = "kit", .deps = &.{ "core", "reactive", "scene", "text", "style", "element", "input", "a11y", "app", "image", "markdown", "syntax" } },
    .{ .name = "charts", .deps = &.{ "core", "scene", "style", "element", "app", "kit" } },
};

const shader_dir = "src/render/shaders";
const shader_programs = [_][]const u8{ "quad", "shadow", "mono_sprite", "poly_sprite", "cover", "blur" };
/// Shaders as apps have them, for `ui.surface`.
const surface_shaders = [_]struct { src: []const u8, out: []const u8 }{
    .{ .src = shader_dir ++ "/probe.hlsl", .out = shader_dir ++ "/bin/probe" },
    .{ .src = "brand/banner.hlsl", .out = "brand/bin/banner" },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const tracy = b.option(bool, "tracy", "Profile with Tracy (fetches its client)") orelse false;
    const tsan = b.option(bool, "tsan", "Check for data races with ThreadSanitizer");
    const test_step = b.step("test", "Run every feature's tests");
    const zui = b.addModule("zui", .{ .root_source_file = b.path("src/zui.zig"), .target = target, .optimize = optimize });
    const modules = addFeatures(b, zui, .{ .tracy = tracy, .tsan = tsan });
    for (features, modules) |f, mod| {
        const run_tests = &b.addRunArtifact(b.addTest(.{ .name = f.name, .root_module = mod })).step;
        test_step.dependOn(run_tests);
        b.step(b.fmt("test-{s}", .{f.name}), b.fmt("Run the {s} feature's tests", .{f.name})).dependOn(run_tests);
    }
    // What an app's own drawing on a surface needs, without the rest.
    if (!isWeb(target)) b.modules.put(b.graph.arena, "sdl3", sdl(b, target, optimize)) catch @panic("OOM");
    addLibraries(b.step("libraries", "Build the C libraries, which change less than the rest"), &modules);
    // The public API as an app uses it: examples are kept out of the repository, so this is
    // what catches a change that breaks them.
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "zui", .root_module = zui })).step);
    const web = addWeb(b, zui, optimize);

    addExample(b, "hello", zui, target, optimize);
    addExample(b, "card", zui, target, optimize);
    addExample(b, "sprites", zui, target, optimize);
    addExample(b, "effects", zui, target, optimize);
    addExample(b, "text", zui, target, optimize);
    addExample(b, "demo", zui, target, optimize);
    addExample(b, "windows", zui, target, optimize);
    addExample(b, "kit", zui, target, optimize);
    addExample(b, "extras", zui, target, optimize);
    addExample(b, "board", zui, target, optimize);
    addExample(b, "surface", zui, target, optimize);
    addExample(b, "editor", zui, target, optimize);
    addExample(b, "bigtext", zui, target, optimize);
    addExample(b, "gallery", zui, target, optimize);
    addExample(b, "files", zui, target, optimize);
    addExample(b, "settings", zui, target, optimize);
    addExample(b, "bidi", zui, target, optimize);
    addExample(b, "tray", zui, target, optimize);
    addExample(b, "scroll", zui, target, optimize);
    addSite(b, zui, target, optimize, test_step, web);
    addExtensionMaker(b, test_step);
    addProgram(b, "banner", "brand/banner.zig", zui, target, optimize);
    addShaderStep(b);
    addLayouts(b, zui, target, optimize);
    addDesktop(b, zui, target, optimize);
    addFuzz(b, zui, target, optimize);
    const csszig = addCsszig(b, zui, target, optimize, test_step);
    addStyledExample(b, "shell", zui, target, optimize, csszig, &.{ "tokens", "layout", "primitives", "views", "agent", "theme-pack-menu" });
}

/// Adds extensions to `app`, a module that imports `zui`, for the `build.zig` of an app:
///
///   @import("zui").addExtensions(app, &.{"candles"});
///
/// "candles" is the module of that name in the package `zui_candles`. It uses the ZUI of `app`.
pub fn addExtensions(app: *std.Build.Module, names: []const []const u8) void {
    const b = app.owner;
    const zui = app.import_table.get("zui") orelse @panic("add the import \"zui\" before the extensions that use it");
    for (names) |name| {
        const dep = b.dependency(b.fmt("zui_{s}", .{name}), .{
            .target = app.resolved_target orelse b.graph.host,
            .optimize = app.optimize orelse .debug,
        });
        const extension = dep.module(name);
        extension.addImport("zui", zui);
        app.addImport(name, extension);
    }
}

/// `zig build extension -- maps ../zui-maps` starts an extension from `site/extension`.
fn addExtensionMaker(b: *std.Build, test_step: *std.Build.Step) void {
    if (!exists(b, "site/extension")) return;
    const mod = b.createModule(.{ .root_source_file = b.path("tools/extension.zig"), .target = b.graph.host });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "extension", .root_module = mod })).step);
    const run = b.addRunArtifact(b.addExecutable(.{ .name = "extension", .root_module = mod }));
    run.has_side_effects = true;
    run.addArg(b.graph.zig_exe);
    run.addDirectoryArg(b.path("."));
    run.addArg(@import("build.zig.zon").version);
    run.addPassthruArgs();
    b.step("extension", "Start an extension: zig build extension -- maps ../zui-maps").dependOn(&run.step);
}

/// Gives `zui` the features it is made of, built for its target.
fn addFeatures(b: *std.Build, zui: *std.Build.Module, opts: struct { tracy: bool = false, tsan: ?bool = null }) [features.len]*std.Build.Module {
    const target = zui.resolved_target.?;
    const optimize = zui.optimize.?;
    const fonts = addFontLibraries(b, target, optimize);
    const codecs = addCodecs(b, target, optimize);
    const md4c = addMd4c(b, target, optimize);
    const bundled_fonts = b.createModule(.{ .root_source_file = b.path("assets/fonts/fonts.zig") });
    const trace_options = b.addOptions();
    trace_options.addOption(bool, "tracy", opts.tracy);

    var modules: [features.len]*std.Build.Module = undefined;
    for (features, 0..) |f, i| {
        const mod = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{s}/root.zig", .{f.name})),
            .target = target,
            .optimize = optimize,
            .sanitize_thread = opts.tsan,
        });
        for (f.deps) |dep| mod.addImport(dep, modules[indexOf(dep, i)]);
        // The page is the window and the GPU there.
        if (f.sdl and !isWeb(target)) mod.addImport("sdl3", sdl(b, target, optimize));
        if (std.mem.eql(u8, f.name, "trace")) {
            mod.addImport("trace_options", trace_options.createModule());
            if (opts.tracy) if (b.lazyDependency("tracy", .{})) |dep| {
                mod.addCSourceFile(.{ .file = dep.path("public/TracyClient.cpp"), .flags = &.{ "-DTRACY_ENABLE=1", "-fno-sanitize=undefined" } });
                mod.link_libcpp = true;
                if (target.result.os.tag == .windows) {
                    mod.linkSystemLibrary("ws2_32", .{});
                    mod.linkSystemLibrary("dbghelp", .{});
                }
            };
        }
        if (f.codecs) mod.linkLibrary(codecs);
        if (f.md4c) mod.linkLibrary(md4c);
        if (f.fonts) {
            mod.addImport("fonts", fonts);
            mod.addImport("bundled_fonts", bundled_fonts);
        }
        modules[i] = mod;
        zui.addImport(f.name, mod);
    }
    zui.addImport("bundled_fonts", bundled_fonts);
    return modules;
}

/// SDL with its Vulkan backend altered: see `tools/sdl_vulkan.zig`.
fn sdl(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const name = "gpu/vulkan/SDL_gpu_vulkan.c";
    const dep = b.dependency("sdl", .{ .target = target, .optimize = optimize });
    const lib = dep.artifact("SDL3").root_module;
    for (lib.link_objects.items) |object| {
        const sources = if (object == .c_source_files) object.c_source_files else continue;
        // Gone once it was replaced: features share the dependency.
        const at = for (sources.files, 0..) |file, i| {
            if (std.mem.eql(u8, file, name)) break i;
        } else continue;
        const from = sources.root.path(b, name);
        const run = b.addRunArtifact(b.addExecutable(.{ .name = "sdl_vulkan", .root_module = b.createModule(.{
            .root_source_file = b.path("tools/sdl_vulkan.zig"),
            .target = b.graph.host,
        }) }));
        run.addFileArg(from);
        lib.addCSourceFile(.{ .file = run.addOutputFileArg("SDL_gpu_vulkan.c"), .flags = sources.flags });
        lib.addIncludePath(sources.root.path(b, "gpu/vulkan"));
        sources.files = std.mem.concat(b.allocator, []const u8, &.{ sources.files[0..at], sources.files[at + 1 ..] }) catch @panic("OOM");
        break;
    }
    return dep.module("sdl3");
}

/// Has `step` build the libraries that `modules` link, and those they import.
fn addLibraries(step: *std.Build.Step, modules: []const *std.Build.Module) void {
    for (modules) |mod| {
        for (mod.link_objects.items) |object| if (object == .other_step) step.dependOn(&object.other_step.step);
        for (mod.import_table.values()) |import| for (import.link_objects.items) |object| {
            if (object == .other_step) step.dependOn(&object.other_step.step);
        };
    }
}

fn isWeb(target: std.Build.ResolvedTarget) bool {
    return target.result.cpu.arch.isWasm();
}

/// `zig build web`, the examples as WebAssembly, and `zig build test-web`, the tests that need no
/// window, run by Node.
/// What the site needs of it.
const Web = struct { script: std.Build.LazyPath, software: bool };

fn addWeb(b: *std.Build, native: *std.Build.Module, optimize: std.builtin.OptimizeMode) Web {
    const target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi });
    const zui = b.createModule(.{ .root_source_file = b.path("src/zui.zig"), .target = target, .optimize = optimize });
    const modules = addFeatures(b, zui, .{});
    addLibraries(b.step("libraries-web", "Build the C libraries for the browser"), &modules);
    const page = addPage(b);
    const step = b.step("web", "Build the examples for the browser, in zig-out/web");
    const test_step = b.step("test-web", "Run the features' tests as WebAssembly and start the examples, with Node");
    const starts = b.addSystemCommand(&.{ "node", "--no-warnings" });
    starts.setName("start the examples (web)");
    starts.addFileArg(b.path("tools/web/start.mjs"));
    starts.expectExitCode(0);
    const software = b.option(bool, "software", "Have the tests in a browser draw without a GPU") orelse false;
    const webgpu = b.option(bool, "webgpu", "Have the tests in a browser draw with WebGPU, not WebGL 2") orelse false;
    const drive = b.addSystemCommand(&.{ "node", "--no-warnings" });
    drive.setName("use the examples in a browser");
    drive.addFileArg(b.path("tools/web/drive.mjs"));
    if (software) drive.addArg("--software");
    if (webgpu) drive.addArg("--webgpu");
    drive.addArg("--out");
    _ = drive.addOutputDirectoryArg("driven");
    drive.addArg("--packed");
    drive.addFileArg(page.script);
    drive.has_side_effects = true;
    const steps = b.addExecutable(.{ .name = "steps", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/web/steps.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zui", .module = zui }},
    }) });
    steps.rdynamic = true;
    drive.addArtifactArg(steps);
    for ([_][]const u8{ "heard", "typed", "parts" }) |name| {
        const exe = b.addExecutable(.{ .name = name, .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("tools/web/{s}.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }) });
        exe.rdynamic = true;
        steps.root_module.addImport(name, exe.root_module);
        drive.addArtifactArg(exe);
    }
    const all = webExamples(b, zui);
    const examples = &all.root_module.import_table;
    for (examples.keys(), examples.values()) |name, mod| steps.root_module.addImport(name, mod);
    // One is built alone too, as apps are, for the page that comes with ZUI.
    const alone = b.addExecutable(.{ .name = "example-forms", .root_module = examples.get("forms").? });
    alone.rdynamic = true;
    drive.addArtifactArg(alone);
    starts.addArtifactArg(all);
    drive.addArtifactArg(all);
    test_step.dependOn(&starts.step);
    test_step.dependOn(&page.tests.step);
    for ([_]struct { std.Build.LazyPath, []const u8 }{
        .{ all.getEmittedBin(), "examples.wasm" },
        .{ page.script, "zui.js" },
        .{ b.path("tools/web/examples.html"), "index.html" },
    }) |file| step.dependOn(&b.addInstallFileWithDir(file[0], .{ .custom = "web" }, file[1]).step);

    const size = b.addSystemCommand(&.{"node"});
    size.setName("weigh what a page loads");
    size.addFileArg(b.path("tools/web/size.mjs"));
    size.addFileArg(page.script);
    size.addArtifactArg(all);
    const speed = b.addSystemCommand(&.{ "node", "--no-warnings" });
    speed.setName("time the examples");
    speed.addFileArg(b.path("tools/web/speed.mjs"));
    speed.addArtifactArg(all);
    const limits = b.step("test-limits", "Check how large and how slow the examples are, with -Doptimize=ReleaseSmall");
    limits.dependOn(&size.step);
    limits.dependOn(&speed.step);

    const drawn = b.addSystemCommand(&.{"node"});
    drawn.setName("run the tests that draw in a browser");
    drawn.addFileArg(b.path("tools/web/browser.mjs"));
    if (software) drawn.addArg("--software");
    if (webgpu) drawn.addArg("--webgpu");
    drawn.has_side_effects = true;
    const browser_step = b.step("test-browser", "Run the renderer's tests and use the examples in Chromium");
    browser_step.dependOn(&drawn.step);
    browser_step.dependOn(&drive.step);
    b.step("test-driven", "Use the examples in Chromium, with its mouse, fingers and keys").dependOn(&drive.step);

    const wanted = b.addRunArtifact(addPictures(b, native));
    const got = b.addSystemCommand(&.{"node"});
    got.setName("draw the pictures in a browser");
    got.addFileArg(b.path("tools/web/browser.mjs"));
    if (software) got.addArg("--software");
    if (webgpu) got.addArg("--webgpu");
    got.addArg("--out");
    const compare = b.addRunArtifact(b.addExecutable(.{ .name = "compare", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/web/compare.zig"),
        .target = native.resolved_target,
        .optimize = .safe,
        .imports = &.{.{ .name = "core", .module = native.import_table.get("core").? }},
    }) }));
    compare.addDirectoryArg(wanted.addOutputDirectoryArg("native"));
    compare.addDirectoryArg(got.addOutputDirectoryArg("browser"));
    got.addArtifactArg(addPictures(b, zui));
    if (software) compare.addArg("--software");
    // They depend on the machine's GPU.
    for ([_]*std.Build.Step.Run{ wanted, got, compare }) |run| run.has_side_effects = true;
    b.step("test-pictures", "Compare what Chromium draws with the desktop").dependOn(&compare.step);

    for (features, modules) |f, mod| {
        const tests = b.addTest(.{ .name = f.name, .root_module = mod });
        if (std.mem.eql(u8, f.name, "render")) drawn.addArtifactArg(tests);
        const run = b.addSystemCommand(&.{ "node", "--no-warnings" });
        run.setName(b.fmt("run test {s} (web)", .{f.name}));
        run.addFileArg(b.path("tools/web/test.mjs"));
        run.addArtifactArg(tests);
        run.expectExitCode(0);
        test_step.dependOn(&run.step);
        b.step(b.fmt("test-web-{s}", .{f.name}), b.fmt("Run the {s} feature's tests as WebAssembly", .{f.name})).dependOn(&run.step);
    }
    return .{ .script = page.script, .software = software };
}

/// The documentation's examples in one file for the browser.
fn webExamples(b: *std.Build, zui: *std.Build.Module) *std.Build.Step.Compile {
    const all = b.addExecutable(.{ .name = "examples", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/web/examples.zig"),
        .target = zui.resolved_target.?,
        .optimize = zui.optimize.?,
    }) });
    // What the page calls.
    all.rdynamic = true;
    for (site_examples ++ .{"counter"}) |name| {
        if (std.mem.eql(u8, name, "snippets")) continue;
        all.root_module.addImport(name, b.createModule(.{
            .root_source_file = b.path(if (std.mem.eql(u8, name, "counter")) "site/app/src/main.zig" else b.fmt("site/examples/{s}.zig", .{name})),
            .target = zui.resolved_target.?,
            .optimize = zui.optimize.?,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }));
    }
    return all;
}

/// What a page needs to run an app, for this build and those of apps.
fn addPage(b: *std.Build) struct { script: std.Build.LazyPath, tests: *std.Build.Step.Run } {
    const mod = b.createModule(.{ .root_source_file = b.path("tools/web/pack.zig"), .target = b.graph.host, .optimize = .debug });
    const run = b.addRunArtifact(b.addExecutable(.{ .name = "pack", .root_module = mod }));
    const script = run.addOutputFileArg("zui.js");
    // The main one last. `tools/web/scripts.mjs` finds the same.
    for ([_][]const u8{
        "src/platform/backend/web/input.js",
        "src/platform/backend/web/text.js",
        "src/platform/backend/web/clipboard.js",
        "src/platform/backend/web/disk.js",
        "src/platform/backend/web/files.js",
        "src/text/backend/web/fonts.js",
        "src/a11y/backend/web/tree.js",
        "src/render/backend/web/webgl.js",
        "src/render/backend/web/webgpu.js",
        "src/render/backend/web/graphics.js",
        "src/platform/backend/web/zui.js",
    }) |file| run.addFileArg(b.path(file));
    b.addNamedLazyPath("zui.js", script);
    b.addNamedLazyPath("page.html", b.path("tools/web/page.html"));
    return .{ .script = script, .tests = b.addRunArtifact(b.addTest(.{ .name = "pack", .root_module = mod })) };
}

/// Installs an app built for `wasm32-wasi` as a web page: a folder any web server can host, with the
/// app, `zui.js` and an `index.html` that starts it. Downstream `build.zig` files can call
/// `@import("zui").installPage`. `page` replaces the `index.html`; it finds the app as `app.wasm`.
pub fn installPage(
    b: *std.Build,
    zui_dep: *std.Build.Dependency,
    app: *std.Build.Step.Compile,
    opts: struct { folder: []const u8 = "web", page: ?std.Build.LazyPath = null },
) void {
    // What the page calls.
    app.rdynamic = true;
    const page = opts.page orelse zui_dep.namedLazyPath("page.html");
    for ([_]struct { std.Build.LazyPath, []const u8 }{
        .{ app.getEmittedBin(), "app.wasm" },
        .{ zui_dep.namedLazyPath("zui.js"), "zui.js" },
        .{ page, "index.html" },
    }) |file| b.getInstallStep().dependOn(&b.addInstallFileWithDir(file[0], .{ .custom = opts.folder }, file[1]).step);
}

/// `tools/layouts`, which compares random layouts with a browser's.
fn addFuzz(b: *std.Build, zui: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    const exe = b.addExecutable(.{ .name = "fuzz", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/fuzz/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zui", .module = zui }},
    }) });
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("fuzz", "Give ZUI damaged and random input for a while").dependOn(&run.step);
}

/// `tools/desktop`, which tests ZUI in a real window.
fn addDesktop(b: *std.Build, zui: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    const exe = b.addExecutable(.{ .name = "desktop", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/desktop/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zui", .module = zui }},
    }) });
    const run = b.addSystemCommand(&.{"node"});
    run.setName("run the desktop tests");
    run.addFileArg(b.path("tools/desktop/run.mjs"));
    run.addArtifactArg(exe);
    run.addPassthruArgs();
    run.has_side_effects = true;
    b.step("test-desktop", "Test ZUI in a real window: -- [--display wayland|x11]").dependOn(&run.step);
}

fn addLayouts(b: *std.Build, zui: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    const exe = b.addExecutable(.{ .name = "layouts", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/layouts/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zui", .module = zui }},
    }) });
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("layouts", "Compare random layouts with a browser's").dependOn(&run.step);
}

/// An example whose `styles` module csszig generates from `examples/<name>/css/<sheet>.css`.
fn addStyledExample(
    b: *std.Build,
    comptime name: []const u8,
    zui: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    csszig: *std.Build.Step.Compile,
    comptime sheets: []const []const u8,
) void {
    if (!exists(b, "examples/" ++ name ++ "/main.zig")) return;
    const gen = b.addRunArtifact(csszig);
    gen.addArg("-o");
    const styles = gen.addOutputFileArg("styles.zig");
    gen.addArg("--report");
    const report = gen.addOutputFileArg("report.txt");
    inline for (sheets) |s| gen.addFileArg(b.path("examples/" ++ name ++ "/css/" ++ s ++ ".css"));
    const exe = b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/" ++ name ++ "/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zui", .module = zui },
                .{ .name = "styles", .module = b.createModule(.{ .root_source_file = styles, .imports = &.{.{ .name = "zui", .module = zui }} }) },
            },
        }),
    });
    const install = b.addInstallArtifact(exe, .{});
    const step = b.step(name, "Build the " ++ name ++ " example");
    step.dependOn(&install.step);
    step.dependOn(&b.addInstallFile(report, name ++ "/css-report.txt").step);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    run.step.dependOn(&install.step);
    b.step("run-" ++ name, "Run the " ++ name ++ " example").dependOn(&run.step);
}

/// `tools/csszig`, and `zig build check-css -Dcss=a.css,b.css`, which generates styles from
/// those files and compiles them against ZUI.
fn addCsszig(b: *std.Build, zui: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, test_step: *std.Build.Step) *std.Build.Step.Compile {
    // A build step runs it, so it is built for the machine building, whatever the target.
    const host = b.graph.host;
    const mod = b.createModule(.{ .root_source_file = b.path("tools/csszig/main.zig"), .target = host, .optimize = optimize });
    // To parse SVG data URLs as ZUI does.
    if (target.query.isNative()) {
        mod.addImport("scene", zui.import_table.get("scene").?);
        mod.addImport("core", zui.import_table.get("core").?);
    } else {
        const core = b.createModule(.{ .root_source_file = b.path("src/core/root.zig"), .target = host, .optimize = optimize });
        const scene = b.createModule(.{ .root_source_file = b.path("src/scene/root.zig"), .target = host, .optimize = optimize });
        scene.addImport("core", core);
        mod.addImport("scene", scene);
        mod.addImport("core", core);
    }
    const exe = b.addExecutable(.{ .name = "csszig", .root_module = mod });
    b.installArtifact(exe);
    b.step("csszig", "Build the CSS-to-ZUI compiler").dependOn(&b.addInstallArtifact(exe, .{}).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "csszig", .root_module = mod })).step);

    const inputs = b.option([]const u8, "css", "Comma-separated CSS files for check-css") orelse return exe;
    const run = b.addRunArtifact(exe);
    run.addArg("-o");
    const styles = run.addOutputFileArg("styles.zig");
    run.addArg("--report");
    const report = run.addOutputFileArg("report.txt");
    var it = std.mem.tokenizeScalar(u8, inputs, ',');
    while (it.next()) |path| run.addFileArg(.{ .cwd_relative = path });
    const styles_mod = b.createModule(.{ .root_source_file = styles, .imports = &.{.{ .name = "zui", .module = zui }} });
    const check = b.addTest(.{ .name = "check-css", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/csszig/check.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "zui", .module = zui }, .{ .name = "styles", .module = styles_mod } },
    }) });
    const step = b.step("check-css", "Generate styles from -Dcss and compile them");
    step.dependOn(&b.addRunArtifact(check).step);
    step.dependOn(&b.addInstallFile(styles, "csszig/styles.zig").step);
    step.dependOn(&b.addInstallFile(report, "csszig/report.txt").step);
    return exe;
}

/// Compiles CSS stylesheets using ZUI's `csszig` tool into a Zig module importing `zui`, along
/// with the translation report. Downstream `build.zig` files can call `@import("zui").compileCss`.
/// `root` is the class of the page's outermost box, whose variants the module's `rooted` styles take.
pub fn compileCss(
    b: *std.Build,
    zui_dep: *std.Build.Dependency,
    sheets: []const std.Build.LazyPath,
    opts: struct { root: []const u8 = "app" },
) struct { module: *std.Build.Module, report: std.Build.LazyPath } {
    const gen = b.addRunArtifact(zui_dep.artifact("csszig"));
    gen.addArgs(&.{ "--root", opts.root });
    gen.addArg("-o");
    const styles = gen.addOutputFileArg("styles.zig");
    gen.addArg("--report");
    const report = gen.addOutputFileArg("report.txt");
    for (sheets) |s| gen.addFileArg(s);
    return .{
        .module = b.createModule(.{
            .root_source_file = styles,
            .imports = &.{.{ .name = "zui", .module = zui_dep.module("zui") }},
        }),
        .report = report,
    };
}

const freetype_sources = [_][]const u8{
    "src/autofit/autofit.c", "src/base/ftbase.c",       "src/base/ftbbox.c",     "src/base/ftbitmap.c",
    "src/base/ftdebug.c",    "src/base/ftglyph.c",      "src/base/ftinit.c",     "src/base/ftmm.c",
    "src/base/ftsynth.c",    "src/base/ftsystem.c",     "src/cff/cff.c",         "src/gzip/ftgzip.c",
    "src/psaux/psaux.c",     "src/pshinter/pshinter.c", "src/psnames/psnames.c", "src/sfnt/sfnt.c",
    "src/smooth/smooth.c",   "src/truetype/truetype.c",
};

/// FreeType and HarfBuzz built from source, as one translated-C module.
fn addFontLibraries(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const ft = b.dependency("freetype", .{}).path("");
    const hb = b.dependency("harfbuzz", .{}).path("src");
    const config = b.path("src/text/c");
    // FreeType leaves a damaged table by longjmp, which WebAssembly does with exceptions.
    const jumps: []const []const u8 = if (isWeb(target)) &.{ "-mllvm", "-wasm-enable-sjlj" } else &.{};
    var query = target.query;
    if (isWeb(target)) query.cpu_features_add.addFeature(@backingInt(std.Target.wasm.Feature.exception_handling));
    const lib_target = if (isWeb(target)) b.resolveTargetQuery(query) else target;
    const lib_mod = b.createModule(.{ .target = lib_target, .optimize = optimize, .link_libc = true, .link_libcpp = true });
    if (isWeb(target)) lib_mod.addCSourceFile(.{ .file = config.path(b, "longjmp_wasm.c") });
    lib_mod.addIncludePath(config);
    lib_mod.addIncludePath(ft.path(b, "include"));
    lib_mod.addCSourceFiles(.{
        .root = ft,
        .files = &freetype_sources,
        .flags = std.mem.concat(b.allocator, []const u8, &.{ &.{ "-DFT2_BUILD_LIBRARY", "-DFT_CONFIG_MODULES_H=<zui_ftmodule.h>", "-fno-sanitize=undefined" }, jumps }) catch @panic("OOM"),
    });
    lib_mod.addCSourceFiles(.{
        .root = hb,
        // hb-raster paints COLRv1 glyphs.
        .files = &.{ "harfbuzz.cc", "hb-raster-image.cc", "hb-raster-draw.cc", "hb-raster-paint.cc" },
        .flags = std.mem.concat(b.allocator, []const u8, &.{ &.{
            "-DHAVE_FREETYPE=1",       "-DHAVE_FT_GET_VAR_BLEND_COORDINATES=1", "-DHAVE_FT_SET_VAR_BLEND_COORDINATES=1",
            "-DHAVE_FT_DONE_MM_VAR=1", "-DHAVE_FT_GET_TRANSFORM=1",             "-fno-exceptions",
            "-fno-rtti",               "-fno-sanitize=undefined",
        }, jumps, if (isWeb(target)) &.{"-DHB_NO_MT"} else &.{} }) catch @panic("OOM"),
    });
    const lib = b.addLibrary(.{ .name = "zui_fonts", .linkage = .static, .root_module = lib_mod });

    const tc = b.addTranslateC(.{ .root_source_file = config.path(b, "fonts.h"), .target = target, .optimize = optimize, .link_libc = true });
    tc.addIncludePath(ft.path(b, "include"));
    tc.addIncludePath(hb);
    if (isWeb(target)) tc.defineCMacro("__wasm_exception_handling__", "1");
    const mod = tc.createModule();
    mod.linkLibrary(lib);
    return mod;
}

const webp_sources = [_][]const u8{
    "src/dec/alpha_dec.c",             "src/dec/buffer_dec.c",               "src/dec/frame_dec.c",
    "src/dec/idec_dec.c",              "src/dec/io_dec.c",                   "src/dec/quant_dec.c",
    "src/dec/tree_dec.c",              "src/dec/vp8_dec.c",                  "src/dec/vp8l_dec.c",
    "src/dec/webp_dec.c",              "src/demux/anim_decode.c",            "src/demux/demux.c",
    "src/dsp/alpha_processing.c",      "src/dsp/cpu.c",                      "src/dsp/dec.c",
    "src/dsp/dec_clip_tables.c",       "src/dsp/filters.c",                  "src/dsp/lossless.c",
    "src/dsp/rescaler.c",              "src/dsp/upsampling.c",               "src/dsp/yuv.c",
    "src/dsp/alpha_processing_sse2.c", "src/dsp/dec_sse2.c",                 "src/dsp/filters_sse2.c",
    "src/dsp/lossless_sse2.c",         "src/dsp/rescaler_sse2.c",            "src/dsp/upsampling_sse2.c",
    "src/dsp/yuv_sse2.c",              "src/dsp/alpha_processing_neon.c",    "src/dsp/dec_neon.c",
    "src/dsp/filters_neon.c",          "src/dsp/lossless_neon.c",            "src/dsp/rescaler_neon.c",
    "src/dsp/upsampling_neon.c",       "src/dsp/yuv_neon.c",                 "src/utils/bit_reader_utils.c",
    "src/utils/color_cache_utils.c",   "src/utils/filters_utils.c",          "src/utils/huffman_utils.c",
    "src/utils/palette.c",             "src/utils/quant_levels_dec_utils.c", "src/utils/rescaler_utils.c",
    "src/utils/random_utils.c",        "src/utils/thread_utils.c",           "src/utils/utils.c",
};
/// Faster paths libwebp picks at run time on CPUs that have them.
const webp_sse41_sources = [_][]const u8{ "src/dsp/alpha_processing_sse41.c", "src/dsp/dec_sse41.c", "src/dsp/lossless_sse41.c", "src/dsp/upsampling_sse41.c", "src/dsp/yuv_sse41.c" };

/// stb_image, for JPEG, PNG, GIF, BMP and TGA, and libwebp's decoder, for WebP.
fn addCodecs(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    const mod = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    mod.addIncludePath(b.dependency("stb", .{}).path(""));
    mod.addCSourceFile(.{ .file = b.path("src/image/c/stb_image.c"), .flags = &.{"-fno-sanitize=undefined"} });
    const webp = b.dependency("libwebp", .{}).path("");
    mod.addIncludePath(webp);
    const x86 = target.result.cpu.arch == .x86_64;
    // On x86-64 the SSE4.1 and AVX2 paths are built with their instructions, and chosen when
    // the CPU has them.
    const flags: []const []const u8 = if (x86) &.{ "-fno-sanitize=undefined", "-DWEBP_HAVE_SSE41", "-DWEBP_HAVE_AVX2" } else &.{"-fno-sanitize=undefined"};
    mod.addCSourceFiles(.{ .root = webp, .files = &webp_sources, .flags = flags });
    if (x86) {
        mod.addCSourceFiles(.{ .root = webp, .files = &webp_sse41_sources, .flags = &.{ "-fno-sanitize=undefined", "-DWEBP_HAVE_SSE41", "-DWEBP_HAVE_AVX2", "-msse4.1" } });
        mod.addCSourceFiles(.{ .root = webp, .files = &.{"src/dsp/lossless_avx2.c"}, .flags = &.{ "-fno-sanitize=undefined", "-DWEBP_HAVE_SSE41", "-DWEBP_HAVE_AVX2", "-mavx2" } });
    }
    mod.addCSourceFile(.{ .file = b.path("src/image/c/webp.c"), .flags = &.{"-fno-sanitize=undefined"} });
    return b.addLibrary(.{ .name = "zui_codecs", .linkage = .static, .root_module = mod });
}

/// md4c, a CommonMark parser with GitHub's extensions, and its HTML entity table.
fn addMd4c(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    const mod = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    const src = b.dependency("md4c", .{}).path("src");
    mod.addCSourceFiles(.{ .root = src, .files = &.{ "md4c.c", "entity.c" }, .flags = &.{"-fno-sanitize=undefined"} });
    return b.addLibrary(.{ .name = "zui_md4c", .linkage = .static, .root_module = mod });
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
    addProgram(b, name, "examples/" ++ name ++ "/main.zig", zui, target, optimize);
}

fn addProgram(
    b: *std.Build,
    comptime name: []const u8,
    comptime path: []const u8,
    zui: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    if (!exists(b, path)) return;
    const exe = b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(path),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }),
    });
    const install = b.addInstallArtifact(exe, .{});
    b.step(name, "Build " ++ name).dependOn(&install.step);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    run.step.dependOn(&install.step);
    b.step("run-" ++ name, "Run " ++ name).dependOn(&run.step);
}

const site_examples = [_][]const u8{ "tasks", "views", "styles", "actions", "forms", "lists", "motion", "drawing", "jobs", "windows", "title_bar", "board", "controls", "components", "layout", "plots", "pixels", "saved", "regions", "snippets" };

/// The documentation's examples, each built, run and tested as `zig build run-example-tasks`.
fn addSite(b: *std.Build, zui: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, test_step: *std.Build.Step, web: Web) void {
    if (!exists(b, "site/examples")) return;
    const step = b.step("examples", "Build the documentation's examples and run their tests");
    const run_tests = &b.addRunArtifact(b.addTest(.{ .name = "examples", .root_module = b.createModule(.{
        .root_source_file = b.path("site/examples/tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "zui", .module = zui }, .{ .name = "counter", .module = b.createModule(.{
            .root_source_file = b.path("site/app/src/main.zig"),
            .imports = &.{.{ .name = "zui", .module = zui }},
        }) } },
    }) })).step;
    test_step.dependOn(run_tests);
    step.dependOn(run_tests);
    b.step("test-examples", "Run the tests of the documentation's examples").dependOn(run_tests);
    for (site_examples) |name| {
        const mod = b.createModule(.{
            .root_source_file = b.path(b.fmt("site/examples/{s}.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zui", .module = zui }},
        });
        if (std.mem.eql(u8, name, "snippets")) continue;
        const exe = b.addExecutable(.{ .name = b.fmt("example-{s}", .{name}), .root_module = mod });
        step.dependOn(&b.addInstallArtifact(exe, .{}).step);
        const run = b.addRunArtifact(exe);
        run.addPassthruArgs();
        b.step(b.fmt("run-example-{s}", .{name}), b.fmt("Run the documentation's {s} example", .{name})).dependOn(&run.step);
    }
    const pictures = b.addExecutable(.{ .name = "pictures", .root_module = picturesModule(b, zui) });
    const take = b.addRunArtifact(pictures);
    take.has_side_effects = true;
    take.addDirectoryArg(b.path("site/images"));
    b.step("pictures", "Take the documentation's pictures").dependOn(&take.step);

    const maker = b.createModule(.{
        .root_source_file = b.path("tools/site/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "markdown", .module = zui.import_table.get("markdown").? },
            .{ .name = "syntax", .module = zui.import_table.get("syntax").? },
        },
    });
    const make = b.addRunArtifact(b.addExecutable(.{ .name = "site", .root_module = maker }));
    make.has_side_effects = true;
    make.addDirectoryArg(b.path("."));
    const made = make.addOutputDirectoryArg("site");
    make.addArg(@import("build.zig.zon").version);
    // Its examples run in the page, small whatever the rest is built as.
    const small = b.createModule(.{ .root_source_file = b.path("src/zui.zig"), .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi }), .optimize = .small });
    addLibraries(b.step("libraries-site", "Build the C libraries for the site's examples"), &addFeatures(b, small, .{}));
    const examples = webExamples(b, small);
    const site_step = b.step("site", "Make the documentation's site in zig-out/site");
    site_step.dependOn(&b.addInstallDirectory(.{ .source_dir = made, .install_dir = .prefix, .install_subdir = "site" }).step);
    site_step.dependOn(&b.addInstallFileWithDir(examples.getEmittedBin(), .{ .custom = "site" }, "examples.wasm").step);
    site_step.dependOn(&b.addInstallFileWithDir(web.script, .{ .custom = "site" }, "zui.js").step);

    const tour = b.addSystemCommand(&.{ "node", "--no-warnings" });
    tour.setName("run the examples on the site's pages");
    tour.addFileArg(b.path("tools/web/site.mjs"));
    if (web.software) tour.addArg("--software");
    tour.addDirectoryArg(made);
    tour.addArtifactArg(examples);
    tour.addFileArg(web.script);
    tour.has_side_effects = true;
    b.step("test-site", "Run the examples on the site's pages in Chromium").dependOn(&tour.step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "site", .root_module = maker })).step);
}

/// The pictures `zig build test-pictures` compares, drawn with `zui`.
fn addPictures(b: *std.Build, zui: *std.Build.Module) *std.Build.Step.Compile {
    const mod = b.createModule(.{
        .root_source_file = b.path("tools/web/pictures.zig"),
        .target = zui.resolved_target,
        .optimize = zui.optimize,
        .imports = &.{ .{ .name = "zui", .module = zui }, .{ .name = "examples", .module = picturesModule(b, zui) } },
    });
    mod.addAnonymousImport("font", .{ .root_source_file = b.path("assets/fonts/outfit/Outfit[wght].ttf") });
    for ([_][]const u8{ "spv", "msl", "dxil", "glsl", "wgsl" }) |ext| {
        mod.addAnonymousImport(b.fmt("probe.{s}", .{ext}), .{ .root_source_file = b.path(b.fmt("{s}/bin/probe.frag.{s}", .{ shader_dir, ext })) });
    }
    return b.addExecutable(.{ .name = "pictures", .root_module = mod });
}

/// The documentation's examples as pictures.
fn picturesModule(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("site/examples/pictures.zig"),
        .target = zui.resolved_target,
        .optimize = zui.optimize,
        .imports = &.{ .{ .name = "zui", .module = zui }, .{ .name = "counter", .module = b.createModule(.{
            .root_source_file = b.path("site/app/src/main.zig"),
            .imports = &.{.{ .name = "zui", .module = zui }},
        }) } },
    });
}

/// Examples are kept out of the repository, so each is built only where it is on disk.
fn exists(b: *std.Build, sub_path: []const u8) bool {
    b.root.root_dir.handle.access(b.graph.io, b.pathJoin(&.{ b.root.sub_path, sub_path }), .{}) catch return false;
    return true;
}

/// The most values WebGL promises to pass between stages.
const max_passed = 15;

const Stage = struct { ext: []const u8, entry: []const u8, profile: []const u8 };

fn compileShader(b: *std.Build, update: *std.Build.Step.UpdateSourceFiles, src: std.Build.LazyPath, st: Stage, base: []const u8) void {
    const common = b.path(shader_dir ++ "/common.hlsl");
    const spv = b.addSystemCommand(&.{ "glslc", "-x", "hlsl", "--target-env=vulkan1.0", "-O", "-DSAMPLER=0", "-fauto-combined-image-sampler" });
    spv.addArgs(&.{ b.fmt("-fshader-stage={s}", .{st.ext}), b.fmt("-fentry-point={s}", .{st.entry}), "-o" });
    const spv_out = spv.addOutputFileArg("shader.spv");
    spv.addFileArg(src);
    spv.addFileInput(common);

    const metal = b.addSystemCommand(&.{ "glslc", "-x", "hlsl", "-DMETAL", "--target-env=vulkan1.0", "-O", "-DSAMPLER=0", "-fauto-combined-image-sampler" });
    metal.addArgs(&.{ b.fmt("-fshader-stage={s}", .{st.ext}), b.fmt("-fentry-point={s}", .{st.entry}), "-o" });
    const metal_out = metal.addOutputFileArg("shader.spv");
    metal.addFileArg(src);
    metal.addFileInput(common);
    // Else it numbers buffers in the order the code happens to use them.
    const msl = b.addSystemCommand(&.{ "spirv-cross", "--msl", "--msl-version", "20100", "--msl-decoration-binding", "--output" });
    const msl_out = msl.addOutputFileArg("shader.msl");
    msl.addFileArg(metal_out);

    const dxil = b.addSystemCommand(&.{ "dxc", "-Wno-ignored-attributes", "-DSAMPLER=0", "-T", st.profile, "-E", st.entry, "-Fo" });
    const dxil_out = dxil.addOutputFileArg("shader.dxil");
    dxil.addFileArg(src);
    dxil.addFileInput(common);

    // For WebGL, whose stages are joined by the names of what passes between them.
    const web = b.addSystemCommand(&.{ "glslc", "-x", "hlsl", "-DWEBGL", "--target-env=vulkan1.0", "-O", "-g", "-DSAMPLER=0", "-fauto-combined-image-sampler" });
    web.addArgs(&.{ b.fmt("-fshader-stage={s}", .{st.ext}), b.fmt("-fentry-point={s}", .{st.entry}), "-o" });
    const web_out = web.addOutputFileArg("shader.spv");
    web.addFileArg(src);
    web.addFileInput(common);
    const glsl = b.addSystemCommand(&.{ "spirv-cross", "--version", "300", "--es", "--no-support-nonzero-baseinstance" });
    for (0..max_passed) |i| glsl.addArgs(&.{ "--rename-interface-variable", if (std.mem.eql(u8, st.ext, "vert")) "out" else "in", b.fmt("{d}", .{i}), b.fmt("v{d}", .{i}) });
    glsl.addArg("--output");
    const glsl_out = glsl.addOutputFileArg("shader.glsl");
    glsl.addFileArg(web_out);

    // For WebGPU, which has textures and samplers apart.
    const apart = b.addSystemCommand(&.{ "glslc", "-x", "hlsl", "-DWEBGPU", "-DSAMPLER=1", "--target-env=vulkan1.0", "-O" });
    apart.addArgs(&.{ b.fmt("-fshader-stage={s}", .{st.ext}), b.fmt("-fentry-point={s}", .{st.entry}), "-o" });
    const apart_out = apart.addOutputFileArg("shader.spv");
    apart.addFileArg(src);
    apart.addFileInput(common);
    const wgsl = b.addSystemCommand(&.{ "naga", "--keep-coordinate-space", "--compact" });
    wgsl.addFileArg(apart_out);
    const wgsl_out = wgsl.addOutputFileArg("shader.wgsl");

    update.addCopyFileToSource(wgsl_out, b.fmt("{s}.wgsl", .{base}));
    update.addCopyFileToSource(glsl_out, b.fmt("{s}.glsl", .{base}));
    update.addCopyFileToSource(spv_out, b.fmt("{s}.spv", .{base}));
    update.addCopyFileToSource(msl_out, b.fmt("{s}.msl", .{base}));
    update.addCopyFileToSource(dxil_out, b.fmt("{s}.dxil", .{base}));
}

/// Regenerates the committed shader blobs. Needs glslc, spirv-cross, dxc and naga (of naga-cli) on PATH.
fn addShaderStep(b: *std.Build) void {
    const stages = [_]Stage{
        .{ .ext = "vert", .entry = "vs_main", .profile = "vs_6_0" },
        .{ .ext = "frag", .entry = "ps_main", .profile = "ps_6_0" },
    };
    const update = b.addUpdateSourceFiles();
    for (shader_programs) |program| {
        const src = b.path(b.fmt("{s}/{s}.hlsl", .{ shader_dir, program }));
        for (stages) |st| compileShader(b, update, src, st, b.fmt("{s}/bin/{s}.{s}", .{ shader_dir, program, st.ext }));
    }
    for (surface_shaders) |s| compileShader(b, update, b.path(s.src), stages[1], b.fmt("{s}.frag", .{s.out}));
    b.step("shaders", "Compile HLSL shaders to SPIR-V, MSL, DXIL, GLSL and WGSL").dependOn(&update.step);
}
