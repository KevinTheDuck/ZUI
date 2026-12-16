//! The process environment can't be read on one thread while another changes it. ZUI changes
//! it only around creating a GPU device on Linux; its own threads that read it (the startup
//! font lookup) hold this lock while they run.

const std = @import("std");
const builtin = @import("builtin");

const guarded = builtin.os.tag == .linux and builtin.link_libc;

var mutex: if (guarded) std.c.pthread_mutex_t else void = if (guarded) std.c.PTHREAD_MUTEX_INITIALIZER else {};

pub fn lock() void {
    if (guarded) _ = std.c.pthread_mutex_lock(&mutex);
}

pub fn unlock() void {
    if (guarded) _ = std.c.pthread_mutex_unlock(&mutex);
}
