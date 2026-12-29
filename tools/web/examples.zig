//! The documentation's examples in one file, which runs the one its argument names.

const std = @import("std");

const examples = .{
    .counter = @import("counter"),
    .tasks = @import("tasks"),
    .views = @import("views"),
    .styles = @import("styles"),
    .actions = @import("actions"),
    .forms = @import("forms"),
    .lists = @import("lists"),
    .motion = @import("motion"),
    .drawing = @import("drawing"),
    .controls = @import("controls"),
    .jobs = @import("jobs"),
    .windows = @import("windows"),
    .title_bar = @import("title_bar"),
    .board = @import("board"),
    .components = @import("components"),
    .layout = @import("layout"),
    .plots = @import("plots"),
    .pixels = @import("pixels"),
    .saved = @import("saved"),
    .regions = @import("regions"),
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    // `kit-button` is one of the components'.
    if (args.len > 1 and std.mem.startsWith(u8, args[1], "kit-")) return examples.components.run(init, args[1]["kit-".len..]);
    const wanted = std.meta.stringToEnum(std.meta.FieldEnum(@TypeOf(examples)), if (args.len > 1) args[1] else "tasks") orelse
        return error.NoSuchExample;
    switch (wanted) {
        inline else => |name| return @field(examples, @tagName(name)).main(init),
    }
}
