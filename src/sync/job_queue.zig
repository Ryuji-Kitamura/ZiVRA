const std = @import("std");

/// Worker execution state matching `specs/001-mvp/streaming.qnt`.
pub const WorkerState = enum {
    idle,
    running,
    cancelling,
};

/// Single-slot latest-only coalescing job queue with cooperative cancellation.
/// Matches the state variables, transitions, and invariants of `specs/001-mvp/streaming.qnt`.
pub fn JobQueue(comptime PosType: type, comptime ResultType: type) type {
    return struct {
        const Self = @This();

        pub const Job = struct {
            epoch: u64,
            pos: PosType,
        };

        pub const Snapshot = struct {
            latest_epoch: u64,
            slider_pos: PosType,
            pending_epoch: u64,
            pending_pos: PosType,
            worker_state: WorkerState,
            worker_epoch: u64,
            rendered_epoch: u64,
            rendered_pos: PosType,
        };

        pub const InvariantError = error{
            RenderedOutOfBounds,
            BoundedLatestOnlyQueueViolated,
            RunningIsLatestViolated,
            QuiescenceConsistencyViolated,
        };

        latest_epoch: u64 = 0,
        slider_pos: PosType,
        pending_epoch: u64 = 0,
        pending_pos: PosType,
        worker_state: WorkerState = .idle,
        worker_epoch: u64 = 0,
        worker_pos: PosType,
        rendered_epoch: u64 = 0,
        rendered_pos: PosType,
        rendered_result: ?ResultType = null,
        shutdown: bool = false,

        mutex: std.Io.Mutex = .init,
        cond: std.Io.Condition = .init,
        cancel_epoch_atomic: std.atomic.Value(u64) = .init(0),

        pos_eql: *const fn (PosType, PosType) bool,
        deinit_result_fn: ?*const fn (ResultType) void,

        /// Initializes the queue at `initial_pos` matching `streaming.qnt` `init`.
        pub fn init(
            initial_pos: PosType,
            pos_eql: *const fn (PosType, PosType) bool,
            deinit_result: ?*const fn (ResultType) void,
        ) Self {
            return .{
                .slider_pos = initial_pos,
                .pending_pos = initial_pos,
                .worker_pos = initial_pos,
                .rendered_pos = initial_pos,
                .pos_eql = pos_eql,
                .deinit_result_fn = deinit_result,
            };
        }

        /// Releases `rendered_result` if present.
        pub fn deinit(self: *Self) void {
            if (self.rendered_result) |res| {
                self.destroyResult(res);
                self.rendered_result = null;
            }
        }

        fn destroyResult(self: *const Self, result: ResultType) void {
            if (self.deinit_result_fn) |deinit_fn| {
                deinit_fn(result);
            }
        }

        /// Enqueues a new slider position, coalescing any pending job and cancelling a running worker.
        /// Returns `false` if `new_pos` equals the current `slider_pos`.
        pub fn userMoveSlider(self: *Self, io: std.Io, new_pos: PosType) bool {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);

            if (self.pos_eql(new_pos, self.slider_pos)) {
                return false;
            }

            self.latest_epoch += 1;
            self.cancel_epoch_atomic.store(self.latest_epoch, .release);
            self.slider_pos = new_pos;
            self.pending_epoch = self.latest_epoch;
            self.pending_pos = new_pos;
            if (self.worker_state == .running) {
                self.worker_state = .cancelling;
            }
            self.cond.broadcast(io);
            return true;
        }

        /// Non-blocking transition `workerStart`: claims the pending job if idle.
        pub fn workerStart(self: *Self, io: std.Io) ?Job {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);

            return self.startPendingLocked();
        }

        /// Blocks until a pending job can be claimed or shutdown is requested with no pending work.
        pub fn workerWaitAndStart(self: *Self, io: std.Io) ?Job {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);

            while (!(self.worker_state == .idle and self.pending_epoch > 0) and !self.shutdown) {
                self.cond.waitUncancelable(io, &self.mutex);
            }

            if (self.shutdown and self.pending_epoch == 0) {
                return null;
            }

            return self.startPendingLocked();
        }

        fn startPendingLocked(self: *Self) ?Job {
            if (self.worker_state == .idle and self.pending_epoch > 0) {
                self.worker_state = .running;
                self.worker_epoch = self.pending_epoch;
                self.worker_pos = self.pending_pos;
                self.pending_epoch = 0;
                return Job{
                    .epoch = self.worker_epoch,
                    .pos = self.worker_pos,
                };
            }
            return null;
        }

        /// Commits `result` if the job is still `.running` at `job_epoch` and newer than `rendered_epoch`.
        /// Otherwise cleans up `result`, acknowledges cancellation if `.cancelling`, and returns `false`.
        pub fn workerFinish(self: *Self, io: std.Io, job_epoch: u64, result: ResultType) bool {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);

            if (self.worker_state == .running and
                self.worker_epoch == job_epoch and
                self.worker_epoch > self.rendered_epoch)
            {
                self.worker_state = .idle;
                self.rendered_epoch = self.worker_epoch;
                self.rendered_pos = self.worker_pos;
                self.worker_epoch = 0;
                if (self.rendered_result) |old| {
                    self.destroyResult(old);
                }
                self.rendered_result = result;
                self.cond.broadcast(io);
                return true;
            }

            if (self.worker_state == .cancelling and self.worker_epoch == job_epoch) {
                self.worker_state = .idle;
                self.worker_epoch = 0;
                self.destroyResult(result);
                self.cond.broadcast(io);
                return false;
            }

            self.destroyResult(result);
            return false;
        }

        /// Acknowledges cancellation of `job_epoch` and returns the worker to `.idle`.
        pub fn workerAckCancel(self: *Self, io: std.Io, job_epoch: u64) bool {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);

            if (self.worker_state == .cancelling and self.worker_epoch == job_epoch) {
                self.worker_state = .idle;
                self.worker_epoch = 0;
                self.cond.broadcast(io);
                return true;
            }
            return false;
        }

        /// Lock-free cooperative cancellation check for a worker executing `job_epoch`.
        pub fn shouldCancel(self: *const Self, job_epoch: u64) bool {
            return self.cancel_epoch_atomic.load(.acquire) > job_epoch;
        }

        /// Blocks until the worker is `.idle` and no pending job remains.
        pub fn waitForQuiescence(self: *Self, io: std.Io) void {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);

            while (!(self.worker_state == .idle and self.pending_epoch == 0)) {
                self.cond.waitUncancelable(io, &self.mutex);
            }
        }

        /// Signals the worker thread to exit once pending work drains.
        pub fn requestShutdown(self: *Self, io: std.Io) void {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);

            self.shutdown = true;
            self.cond.broadcast(io);
        }

        /// Returns a consistent snapshot of the queue state.
        pub fn snapshot(self: *Self, io: std.Io) Snapshot {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);

            return .{
                .latest_epoch = self.latest_epoch,
                .slider_pos = self.slider_pos,
                .pending_epoch = self.pending_epoch,
                .pending_pos = self.pending_pos,
                .worker_state = self.worker_state,
                .worker_epoch = self.worker_epoch,
                .rendered_epoch = self.rendered_epoch,
                .rendered_pos = self.rendered_pos,
            };
        }

        /// Verifies all 4 invariants from `specs/001-mvp/streaming.qnt` under the mutex.
        pub fn checkInvariants(self: *Self, io: std.Io) InvariantError!void {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);

            // 1. renderedWithinBounds
            if (self.rendered_epoch > self.latest_epoch) {
                return error.RenderedOutOfBounds;
            }

            // 2. boundedLatestOnlyQueue
            if (self.pending_epoch != 0 and
                !(self.pending_epoch == self.latest_epoch and self.pos_eql(self.pending_pos, self.slider_pos)))
            {
                return error.BoundedLatestOnlyQueueViolated;
            }

            // 3. runningIsLatest
            if (self.worker_state == .running and
                !(self.worker_epoch == self.latest_epoch and
                    self.pos_eql(self.worker_pos, self.slider_pos) and
                    self.pending_epoch == 0))
            {
                return error.RunningIsLatestViolated;
            }

            // 4. quiescenceConsistency
            if (self.worker_state == .idle and self.pending_epoch == 0 and
                !(self.rendered_epoch == self.latest_epoch and self.pos_eql(self.rendered_pos, self.slider_pos)))
            {
                return error.QuiescenceConsistencyViolated;
            }
        }
    };
}

pub const SliderQueue = JobQueue(f32, void);

// --- Tests ---

fn f32Eql(a: f32, b: f32) bool {
    return a == b;
}

fn u32Eql(a: u32, b: u32) bool {
    return a == b;
}

const TestResultTracker = struct {
    var live_count: std.atomic.Value(isize) = .init(0);

    const Payload = struct {
        epoch: u64,
        pos: u32,
    };

    fn create(epoch: u64, pos: u32) Payload {
        _ = live_count.fetchAdd(1, .acq_rel);
        return .{ .epoch = epoch, .pos = pos };
    }

    fn destroy(_: Payload) void {
        _ = live_count.fetchSub(1, .acq_rel);
    }

    fn reset() void {
        live_count.store(0, .seq_cst);
    }
};

test "deterministic state transitions matching streaming.qnt" {
    const io = std.testing.io;

    // Also validate SliderQueue alias compiles and runs.
    var slider = SliderQueue.init(0.0, f32Eql, null);
    defer slider.deinit();
    try slider.checkInvariants(io);
    try std.testing.expect(!slider.userMoveSlider(io, 0.0));
    try std.testing.expect(slider.userMoveSlider(io, 1.5));
    const sjob = slider.workerStart(io).?;
    try std.testing.expectEqual(@as(u64, 1), sjob.epoch);
    try std.testing.expectEqual(@as(f32, 1.5), sjob.pos);
    try std.testing.expect(slider.workerFinish(io, sjob.epoch, {}));
    try slider.checkInvariants(io);

    // Tracked payload queue for cancel/coalescing/cleanup verification.
    TestResultTracker.reset();
    const TrackedQueue = JobQueue(u32, TestResultTracker.Payload);
    var q = TrackedQueue.init(0, u32Eql, TestResultTracker.destroy);
    {
        defer q.deinit();
        try q.checkInvariants(io);

        // No-op move returns false.
        try std.testing.expect(!q.userMoveSlider(io, 0));
        try std.testing.expectEqual(@as(u64, 0), q.snapshot(io).latest_epoch);

        // Coalesce multiple rapid moves while worker is idle.
        try std.testing.expect(q.userMoveSlider(io, 1));
        try q.checkInvariants(io);
        try std.testing.expect(q.userMoveSlider(io, 2));
        try q.checkInvariants(io);
        try std.testing.expect(q.userMoveSlider(io, 3));
        try q.checkInvariants(io);

        const job3 = q.workerStart(io).?;
        try std.testing.expectEqual(@as(u64, 3), job3.epoch);
        try std.testing.expectEqual(@as(u32, 3), job3.pos);
        try std.testing.expect(q.workerStart(io) == null);
        try q.checkInvariants(io);

        // Mid-flight cancel via new slider move.
        try std.testing.expect(!q.shouldCancel(job3.epoch));
        try std.testing.expect(q.userMoveSlider(io, 4));
        try std.testing.expect(q.shouldCancel(job3.epoch));
        try std.testing.expect(!q.shouldCancel(4));
        try std.testing.expectEqual(WorkerState.cancelling, q.snapshot(io).worker_state);
        try q.checkInvariants(io);

        // Stale finish from epoch 3 must be rejected and payload destroyed.
        try std.testing.expect(!q.workerFinish(io, job3.epoch, TestResultTracker.create(job3.epoch, job3.pos)));
        try std.testing.expectEqual(@as(isize, 0), TestResultTracker.live_count.load(.acquire));
        try std.testing.expectEqual(@as(u64, 0), q.snapshot(io).rendered_epoch);
        try q.checkInvariants(io);

        // Start epoch 4, cancel to 5, ack cancel explicitly.
        const job4 = q.workerStart(io).?;
        try std.testing.expectEqual(@as(u64, 4), job4.epoch);
        try std.testing.expect(q.userMoveSlider(io, 5));
        try std.testing.expect(!q.workerAckCancel(io, 999)); // wrong epoch ignored
        try std.testing.expect(q.workerAckCancel(io, job4.epoch));
        try std.testing.expectEqual(WorkerState.idle, q.snapshot(io).worker_state);
        try q.checkInvariants(io);

        // Start and finish epoch 5.
        const job5 = q.workerStart(io).?;
        try std.testing.expectEqual(@as(u64, 5), job5.epoch);
        try std.testing.expect(q.workerFinish(io, job5.epoch, TestResultTracker.create(job5.epoch, job5.pos)));
        try std.testing.expectEqual(@as(isize, 1), TestResultTracker.live_count.load(.acquire));
        try q.checkInvariants(io);

        // Next finish replaces old rendered_result without leaking.
        try std.testing.expect(q.userMoveSlider(io, 2));
        const job6 = q.workerStart(io).?;
        try std.testing.expect(q.workerFinish(io, job6.epoch, TestResultTracker.create(job6.epoch, job6.pos)));
        try std.testing.expectEqual(@as(isize, 1), TestResultTracker.live_count.load(.acquire));

        const snap = q.snapshot(io);
        try std.testing.expectEqual(@as(u64, 6), snap.rendered_epoch);
        try std.testing.expectEqual(@as(u32, 2), snap.rendered_pos);
        try q.checkInvariants(io);

        // Shutdown with empty queue causes workerWaitAndStart to return null.
        q.requestShutdown(io);
        try std.testing.expect(q.workerWaitAndStart(io) == null);
    }
    try std.testing.expectEqual(@as(isize, 0), TestResultTracker.live_count.load(.acquire));
}

test "10000-step randomized state-machine simulation preserves all invariants" {
    const io = std.testing.io;
    TestResultTracker.reset();

    const TrackedQueue = JobQueue(u32, TestResultTracker.Payload);
    var q = TrackedQueue.init(0, u32Eql, TestResultTracker.destroy);
    {
        defer q.deinit();

        var prng = std.Random.DefaultPrng.init(0x5eed_cafe_1234_5678);
        const rand = prng.random();

        var active_job: ?TrackedQueue.Job = null;

        for (0..10_000) |_| {
            const action = rand.intRangeAtMost(u8, 0, 3);
            switch (action) {
                0 => {
                    const pos = rand.intRangeAtMost(u32, 0, 5);
                    _ = q.userMoveSlider(io, pos);
                },
                1 => {
                    if (active_job == null) {
                        active_job = q.workerStart(io);
                    }
                },
                2 => {
                    if (active_job) |job| {
                        const res = TestResultTracker.create(job.epoch, job.pos);
                        _ = q.workerFinish(io, job.epoch, res);
                        active_job = null;
                    }
                },
                3 => {
                    if (active_job) |job| {
                        if (q.workerAckCancel(io, job.epoch)) {
                            active_job = null;
                        }
                    }
                },
                else => unreachable,
            }

            if (active_job) |job| {
                const snap = q.snapshot(io);
                try std.testing.expectEqual(snap.latest_epoch > job.epoch, q.shouldCancel(job.epoch));
            }

            try q.checkInvariants(io);
        }

        // Drain to quiescence and verify final consistency.
        if (active_job) |job| {
            if (!q.workerAckCancel(io, job.epoch)) {
                _ = q.workerFinish(io, job.epoch, TestResultTracker.create(job.epoch, job.pos));
            }
            active_job = null;
        }
        if (q.workerStart(io)) |job| {
            try std.testing.expect(q.workerFinish(io, job.epoch, TestResultTracker.create(job.epoch, job.pos)));
        }

        try q.checkInvariants(io);
        const snap = q.snapshot(io);
        try std.testing.expectEqual(WorkerState.idle, snap.worker_state);
        try std.testing.expectEqual(@as(u64, 0), snap.pending_epoch);
        try std.testing.expectEqual(snap.latest_epoch, snap.rendered_epoch);
        try std.testing.expectEqual(snap.slider_pos, snap.rendered_pos);
    }

    try std.testing.expectEqual(@as(isize, 0), TestResultTracker.live_count.load(.acquire));
}

test "multi-threaded stress test reaches quiescence with zero invariant violations" {
    const io = std.testing.io;
    TestResultTracker.reset();

    const TrackedQueue = JobQueue(u32, TestResultTracker.Payload);
    var q = TrackedQueue.init(0, u32Eql, TestResultTracker.destroy);
    {
        defer q.deinit();

        const WorkerCtx = struct {
            queue: *TrackedQueue,
            io: std.Io,
            invariant_failures: std.atomic.Value(usize) = .init(0),

            fn run(ctx: *@This()) void {
                while (ctx.queue.workerWaitAndStart(ctx.io)) |job| {
                    var cancelled = false;
                    // Simulate cooperative chunked work checking lock-free shouldCancel.
                    var step: usize = 0;
                    while (step < 64) : (step += 1) {
                        if (ctx.queue.shouldCancel(job.epoch)) {
                            cancelled = true;
                            break;
                        }
                        std.atomic.spinLoopHint();
                    }

                    if (cancelled) {
                        _ = ctx.queue.workerAckCancel(ctx.io, job.epoch);
                    } else {
                        const res = TestResultTracker.create(job.epoch, job.pos);
                        _ = ctx.queue.workerFinish(ctx.io, job.epoch, res);
                    }

                    ctx.queue.checkInvariants(ctx.io) catch {
                        _ = ctx.invariant_failures.fetchAdd(1, .acq_rel);
                    };
                }
            }
        };

        var ctx = WorkerCtx{ .queue = &q, .io = io };
        const worker = try std.Thread.spawn(.{}, WorkerCtx.run, .{&ctx});
        errdefer {
            q.requestShutdown(io);
            worker.join();
        }

        const total_moves: u32 = 1_000;
        var final_pos: u32 = 0;
        for (1..total_moves + 1) |i| {
            const pos: u32 = @intCast((i % 50) + 1);
            final_pos = pos;
            _ = q.userMoveSlider(io, pos);
            try q.checkInvariants(io);
            if (i % 7 == 0) {
                std.Thread.yield() catch {};
            }
        }

        q.waitForQuiescence(io);
        try q.checkInvariants(io);

        const snap = q.snapshot(io);
        try std.testing.expectEqual(WorkerState.idle, snap.worker_state);
        try std.testing.expectEqual(@as(u64, 0), snap.pending_epoch);
        try std.testing.expectEqual(snap.latest_epoch, snap.rendered_epoch);
        try std.testing.expectEqual(final_pos, snap.rendered_pos);

        q.requestShutdown(io);
        worker.join();

        try std.testing.expectEqual(@as(usize, 0), ctx.invariant_failures.load(.acquire));
        try q.checkInvariants(io);
    }

    try std.testing.expectEqual(@as(isize, 0), TestResultTracker.live_count.load(.acquire));
}
