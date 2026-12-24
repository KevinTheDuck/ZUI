# Background work

Handlers run on the main thread, which also draws. Anything that takes more than a few milliseconds belongs in a job: a struct with a `run` function, which ZUI calls on a worker thread.

```example
jobs.zig job
```

Keep a `zui.Job` in the view to start it, follow it and cancel it:

```example
jobs.zig view
```

- `run` works on its own copy of the struct. When it is done, the struct comes back to the view's handler, here `counted`, on the main thread. So results need no locks.
- `running(cx)` and `progress(cx)` in `render` keep the view up to date.
- Starting a job that is under way cancels it first. A view that is released leaves its jobs behind.
- `io` is the app's `std.Io`, for files, processes and the network.

`cx.spawn` starts a job you do not need to follow, and `run` may leave out the progress.

## Timers

`cx.after(ms, self, function)` calls a function of the view once. Call it again from there to repeat, as the clock in [Views](views.html#views-in-views) does.
