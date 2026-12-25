# Background work

Event handlers run on the main thread, which also renders the interface. Run work that takes more than a few milliseconds in a job. A job is a struct with a `run` function that is called on a worker thread:

```example
jobs.zig job
```

`zui.Job` starts, tracks and cancels a job. Store it in the view:

```example
jobs.zig view
```

- `run` operates on a copy of the struct. When it returns, the copy is passed to the completion handler (`counted` in this example) on the main thread. No locking is required.
- `running(cx)` and `progress(cx)` subscribe the view to the state of the job.
- Starting a job that is already running cancels the previous run.
- `io` is the `std.Io` of the app.

Use `cx.spawn` to start a job without tracking it. The progress parameter of `run` is optional.

## Timers

`cx.after(ms, self, function)` calls a function of the view once after a delay. To repeat it, call `cx.after` again from the function. See the clock in [Child views](views.html#child-views).
