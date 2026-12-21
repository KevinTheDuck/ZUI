//! Values addressed by generational ids: removing a value retires its id, so a stale id is
//! detected instead of reaching whatever reuses the slot.

const std = @import("std");

/// A slot index and the generation it was issued in. Generations start at 1, so `none` is never
/// issued.
pub const Id = enum(u64) {
    none = 0,
    _,

    pub fn index(id: Id) u32 {
        return @truncate(@backingInt(id));
    }

    fn generation(id: Id) u32 {
        return @intCast(@backingInt(id) >> 32);
    }

    fn of(i: u32, gen: u32) Id {
        return @fromBackingInt(@as(u64, gen) << 32 | i);
    }
};

pub fn SlotMap(comptime T: type) type {
    return struct {
        const Self = @This();

        slots: std.ArrayList(Slot) = .empty,
        free: std.ArrayList(u32) = .empty,
        len: u32 = 0,

        const Slot = struct { gen: u32, live: bool, value: T };

        pub const empty: Self = .{};

        pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
            self.slots.deinit(gpa);
            self.free.deinit(gpa);
        }

        /// Pointers from `get` stay valid until the next insert.
        pub fn insert(self: *Self, gpa: std.mem.Allocator, value: T) error{OutOfMemory}!Id {
            // Room for every slot to be freed, so `remove` cannot fail.
            try self.free.ensureTotalCapacity(gpa, self.slots.items.len + 1);
            if (self.free.pop()) |i| {
                const slot = &self.slots.items[i];
                slot.value = value;
                slot.live = true;
                self.len += 1;
                return .of(i, slot.gen);
            }
            const i: u32 = @intCast(self.slots.items.len);
            try self.slots.append(gpa, .{ .gen = 1, .live = true, .value = value });
            self.len += 1;
            return .of(i, 1);
        }

        pub fn get(self: *Self, id: Id) ?*T {
            if (id == .none or id.index() >= self.slots.items.len) return null;
            const slot = &self.slots.items[id.index()];
            return if (slot.live and slot.gen == id.generation()) &slot.value else null;
        }

        pub fn remove(self: *Self, id: Id) ?T {
            const value = (self.get(id) orelse return null).*;
            const slot = &self.slots.items[id.index()];
            // A slot whose generation would wrap is retired instead of reused.
            slot.gen +%= 1;
            slot.live = false;
            if (slot.gen != 0) self.free.appendAssumeCapacity(id.index());
            self.len -= 1;
            return value;
        }

        /// The ids of the values present, for visiting or removing them all.
        pub fn iterator(self: *const Self) Iterator {
            return .{ .map = self };
        }

        pub const Iterator = struct {
            map: *const Self,
            i: u32 = 0,

            pub fn next(it: *Iterator) ?Id {
                while (it.i < it.map.slots.items.len) {
                    const i = it.i;
                    it.i += 1;
                    const slot = it.map.slots.items[i];
                    if (slot.live) return .of(i, slot.gen);
                }
                return null;
            }
        };
    };
}

test "a removed id stays dead when its slot is reused" {
    const gpa = std.testing.allocator;
    var map: SlotMap(u32) = .empty;
    defer map.deinit(gpa);
    const a = try map.insert(gpa, 1);
    try std.testing.expectEqual(@as(u32, 1), map.get(a).?.*);
    try std.testing.expectEqual(@as(?u32, 1), map.remove(a));
    const b = try map.insert(gpa, 2);
    try std.testing.expectEqual(a.index(), b.index());
    try std.testing.expectEqual(null, map.get(a));
    try std.testing.expectEqual(@as(u32, 2), map.get(b).?.*);
    try std.testing.expectEqual(null, map.get(.none));
    try std.testing.expectEqual(@as(u32, 1), map.len);
}
