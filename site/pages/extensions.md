# Extensions

Components for a special purpose, such as a map or a candlestick chart, belong in a package of their own instead of in ZUI. An app adds the ones it needs, and the others cost nothing.

## Add an extension

Fetch it like any package, and give its module the ZUI of the app in `build.zig`:

```zig
const zui = b.dependency("zui", .{ .target = target, .optimize = optimize }).module("zui");
const maps = b.dependency("maps", .{ .target = target, .optimize = optimize }).module("maps");
maps.addImport("zui", zui);
exe.root_module.addImport("zui", zui);
exe.root_module.addImport("maps", maps);
```

Both then use the same ZUI, so elements, styles and handlers pass between them.

## Write an extension

An extension is a module that imports `zui` and has functions that return elements, like the [components](components.html) of `kit`. Its `build.zig` declares the module without adding ZUI to it. For its own tests it can use a lazy dependency, which apps do not fetch:

```zig
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const maps = b.addModule("maps", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize });
    if (!b.isRoot()) return;
    const zui = b.lazyDependency("zui", .{ .target = target, .optimize = optimize }) orelse return;
    maps.addImport("zui", zui.module("zui"));
    b.step("test", "Run the tests").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = maps })).step);
}
```

- Take colors from `kit.look(cx)`, so that the extension follows the look and the appearance of the app.
- Draw with a [canvas](drawing.html), which works on every platform.
- Mount a view for state that changes often, such as the position of the pointer. Only that view renders when it changes.
- Accept `.class` and `.style`, and describe the content in `.a11y`.
