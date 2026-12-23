const std = @import("std");
const plane_slice = @import("plane_slice.zig");

/// 3D geometry representation mode (`ui_viewport.qnt` `ReprMode`, data-model `RepresentationMode`).
pub const RepresentationMode = enum {
    /// Surface if any face cells exist (plus explicit line cells), else lines, else points.
    auto,
    surface,
    wireframe,
    points,
};

/// Thread-safe playback and plane-slice controller conforming to `specs/002-viewer-studio/playback.qnt`
/// and the viewport part of `specs/003-cross-platform/ui_viewport.qnt`.
///
/// Coalesces rapid timeline scrubbing, playback ticks, slice slider updates, and representation /
/// active scalar / time axis switches into a single latest-epoch composite `ViewportRequest`
/// `(step, slice, representation, active_scalar_idx, time_axis_id)`, supports lock-free cooperative
/// worker cancellation, and enforces `epochOrderingInv`, `validStepBoundsInv`, and
/// `exactConvergenceInv` over the whole composite request.
pub fn PlaybackController(comptime ResultType: type) type {
    return struct {
        const Self = @This();

        pub const SliceConfig = struct {
            enabled: bool = false,
            axis: plane_slice.Axis = .z,
            normalized_pos: f32 = 0.5,

            /// Field-wise equality with plain `==` on `normalized_pos`. Assumes no
            /// NaN: the controller stores slices through `sanitizeSlice`, which
            /// replaces NaN and infinities with 0.5 (a NaN would make a config
            /// unequal to itself).
            pub fn eql(a: SliceConfig, b: SliceConfig) bool {
                return a.enabled == b.enabled and a.axis == b.axis and a.normalized_pos == b.normalized_pos;
            }
        };

        pub const ViewportRequest = struct {
            epoch: u64,
            step: u32,
            slice: SliceConfig,
            representation: RepresentationMode = .auto,
            /// Index into the dataset's scalar field catalog; `null` uses the default vertex scalar.
            active_scalar_idx: ?usize = null,
            /// Index of the selected time variable source (`0` is always available).
            time_axis_id: u32 = 0,

            /// Compares every non-epoch field (`exactConvergenceInv` compares the whole request).
            pub fn payloadEql(a: ViewportRequest, b: ViewportRequest) bool {
                return a.step == b.step and
                    SliceConfig.eql(a.slice, b.slice) and
                    a.representation == b.representation and
                    optionalIndexEql(a.active_scalar_idx, b.active_scalar_idx) and
                    a.time_axis_id == b.time_axis_id;
            }

            /// Returns the request payload without its epoch.
            pub fn params(self: ViewportRequest) ViewportParams {
                return .{
                    .step = self.step,
                    .slice = self.slice,
                    .representation = self.representation,
                    .active_scalar_idx = self.active_scalar_idx,
                    .time_axis_id = self.time_axis_id,
                };
            }

            fn optionalIndexEql(a: ?usize, b: ?usize) bool {
                if (a) |av| {
                    if (b) |bv| return av == bv;
                    return false;
                }
                return b == null;
            }
        };

        /// Composite viewport parameters submitted atomically as one epoch.
        pub const ViewportParams = struct {
            step: u32 = 0,
            slice: SliceConfig = .{},
            representation: RepresentationMode = .auto,
            active_scalar_idx: ?usize = null,
            time_axis_id: u32 = 0,
        };

        /// Dataset dimensions used to clamp composite requests.
        pub const DatasetShape = struct {
            total_steps: u32,
            /// Number of entries in the scalar field catalog; `active_scalar_idx >= count` becomes `null`.
            scalar_field_count: usize = 0,
            /// Number of time variable sources; `time_axis_id >= count` becomes `0`.
            time_axis_count: u32 = 1,
        };

        pub const PlaybackState = struct {
            current_step: u32,
            total_steps: u32,
            is_playing: bool,
            loop_enabled: bool,
            fps: f32,
            representation: RepresentationMode = .auto,
            active_scalar_idx: ?usize = null,
            time_axis_id: u32 = 0,
            scalar_field_count: usize = 0,
            time_axis_count: u32 = 1,
        };

        pub const WorkerState = enum {
            idle,
            busy,
        };

        pub const RenderedResult = struct {
            req: ViewportRequest,
            payload: ResultType,
        };

        pub const InvariantError = error{
            EpochOrderingViolated,
            ValidStepBoundsViolated,
            ExactConvergenceViolated,
        };

        pub const DebugState = struct {
            latest_req: ViewportRequest,
            active_req: ViewportRequest,
            rendered_req: ViewportRequest,
            worker_state: WorkerState,
            total_steps: u32,
            is_playing: bool,
            loop_enabled: bool,
            fps: f32,
            has_pending_result: bool,
            shutdown: bool,
            scalar_field_count: usize = 0,
            time_axis_count: u32 = 1,
        };

        io: std.Io,
        mutex: std.Io.Mutex = .init,
        cond: std.Io.Condition = .init,
        cancel_epoch_atomic: std.atomic.Value(u64) = .init(0),
        shutdown_atomic: std.atomic.Value(bool) = .init(false),

        latest_req: ViewportRequest = .{ .epoch = 0, .step = 0, .slice = .{} },
        active_req: ViewportRequest = .{ .epoch = 0, .step = 0, .slice = .{} },
        rendered_req: ViewportRequest = .{ .epoch = 0, .step = 0, .slice = .{} },
        worker_state: WorkerState = .idle,

        total_steps: u32,
        scalar_field_count: usize = 0,
        time_axis_count: u32 = 1,
        is_playing: bool = false,
        loop_enabled: bool = true,
        fps: f32 = 15.0,
        accum_ns: i96 = 0,

        pending_result: ?RenderedResult = null,
        shutdown: bool = false,
        deinit_payload_fn: ?*const fn (ResultType) void,

        /// Initializes the controller with `total_steps` (clamped to `>= 1`) and optional payload destructor.
        pub fn init(
            io: std.Io,
            total_steps: u32,
            deinit_payload_fn: ?*const fn (ResultType) void,
        ) Self {
            return .{
                .io = io,
                .total_steps = sanitizeTotalSteps(total_steps),
                .deinit_payload_fn = deinit_payload_fn,
            };
        }

        /// Releases any unconsumed `pending_result` payload using `deinit_payload_fn` if provided.
        pub fn deinit(self: *Self) void {
            if (self.pending_result) |res| {
                self.destroyPayload(res.payload);
                self.pending_result = null;
            }
        }

        fn destroyPayload(self: *const Self, payload: ResultType) void {
            if (self.deinit_payload_fn) |deinit_fn| {
                deinit_fn(payload);
            }
        }

        fn sanitizeTotalSteps(total_steps: u32) u32 {
            return @max(total_steps, 1);
        }

        fn sanitizeSlice(slice: SliceConfig) SliceConfig {
            const pos: f32 = if (std.math.isFinite(slice.normalized_pos))
                std.math.clamp(slice.normalized_pos, @as(f32, 0.0), @as(f32, 1.0))
            else
                0.5;
            return .{
                .enabled = slice.enabled,
                .axis = slice.axis,
                .normalized_pos = pos,
            };
        }

        fn sanitizeFps(fps: f32) f32 {
            if (!std.math.isFinite(fps)) return 15.0;
            return std.math.clamp(fps, @as(f32, 0.5), @as(f32, 120.0));
        }

        fn sanitizeScalarIdx(self: *const Self, idx: ?usize) ?usize {
            const i = idx orelse return null;
            return if (i < self.scalar_field_count) i else null;
        }

        fn sanitizeTimeAxis(self: *const Self, id: u32) u32 {
            return if (id < self.time_axis_count) id else 0;
        }

        /// Publishes `p` (sanitized) as the next epoch. Every update bumps the epoch by exactly 1,
        /// even when the payload is unchanged (`updateViewportReq` in `ui_viewport.qnt`).
        fn bumpLatestLocked(self: *Self, p: ViewportParams) u64 {
            const next_epoch = self.latest_req.epoch + 1;
            self.latest_req = .{
                .epoch = next_epoch,
                .step = @min(p.step, self.total_steps - 1),
                .slice = sanitizeSlice(p.slice),
                .representation = p.representation,
                .active_scalar_idx = self.sanitizeScalarIdx(p.active_scalar_idx),
                .time_axis_id = self.sanitizeTimeAxis(p.time_axis_id),
            };
            self.cancel_epoch_atomic.store(next_epoch, .release);
            self.cond.broadcast(self.io);
            return next_epoch;
        }

        /// Resets dataset dimensions and slice configuration, cancelling any stale in-flight work.
        /// Keeps the current representation, clears the active scalar (the scalar field count becomes
        /// `0`), and selects time axis `0` (time axis count becomes `1`). Use `resetDatasetShape`
        /// to provide scalar and time axis counts.
        pub fn resetDataset(self: *Self, total_steps: u32, initial_slice: SliceConfig) u64 {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            const representation = self.latest_req.representation;
            return self.resetDatasetLocked(.{ .total_steps = total_steps }, .{
                .step = 0,
                .slice = initial_slice,
                .representation = representation,
            });
        }

        /// Resets dataset dimensions including scalar field and time axis counts, then publishes
        /// `initial` (clamped to the new shape) as the next epoch, cancelling stale in-flight work.
        pub fn resetDatasetShape(self: *Self, shape: DatasetShape, initial: ViewportParams) u64 {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            return self.resetDatasetLocked(shape, initial);
        }

        fn resetDatasetLocked(self: *Self, shape: DatasetShape, initial: ViewportParams) u64 {
            const safe_total = sanitizeTotalSteps(shape.total_steps);
            self.total_steps = safe_total;
            self.scalar_field_count = shape.scalar_field_count;
            self.time_axis_count = @max(shape.time_axis_count, 1);
            self.is_playing = false;
            self.accum_ns = 0;

            // Keep active_req and rendered_req within validStepBoundsInv while stale worker aborts.
            self.active_req.step = @min(self.active_req.step, safe_total - 1);
            self.rendered_req.step = @min(self.rendered_req.step, safe_total - 1);

            if (self.pending_result) |old| {
                self.destroyPayload(old.payload);
                self.pending_result = null;
            }

            return self.bumpLatestLocked(initial);
        }

        /// Updates both timestep and slice configuration, bumping epoch and waking the worker.
        /// Representation, active scalar, and time axis are preserved.
        pub fn userUpdateViewport(self: *Self, step: u32, slice: SliceConfig) u64 {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            self.accum_ns = 0;
            var p = self.latest_req.params();
            p.step = step;
            p.slice = slice;
            return self.bumpLatestLocked(p);
        }

        /// Atomically replaces the whole composite request
        /// `(step, slice, representation, active_scalar_idx, time_axis_id)` as one epoch.
        pub fn userUpdateViewportParams(self: *Self, p: ViewportParams) u64 {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            self.accum_ns = 0;
            return self.bumpLatestLocked(p);
        }

        /// Switches the representation mode while preserving all other request fields.
        pub fn setRepresentation(self: *Self, mode: RepresentationMode) u64 {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            var p = self.latest_req.params();
            p.representation = mode;
            return self.bumpLatestLocked(p);
        }

        /// Switches the active scalar field (`null` = default vertex scalar). Indices
        /// `>= scalar_field_count` are clamped to `null`.
        pub fn setActiveScalar(self: *Self, idx: ?usize) u64 {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            var p = self.latest_req.params();
            p.active_scalar_idx = idx;
            return self.bumpLatestLocked(p);
        }

        /// Switches the time variable source. Ids `>= time_axis_count` are clamped to `0`.
        pub fn setTimeAxis(self: *Self, id: u32) u64 {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            var p = self.latest_req.params();
            p.time_axis_id = id;
            return self.bumpLatestLocked(p);
        }

        /// Returns a thread-safe copy of the latest requested composite parameters.
        pub fn latestParams(self: *Self) ViewportParams {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            return self.latest_req.params();
        }

        /// Seeks to `step` (clamped `< total_steps`) while preserving current slice configuration.
        pub fn setStep(self: *Self, step: u32) u64 {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            self.accum_ns = 0;
            var p = self.latest_req.params();
            p.step = step;
            return self.bumpLatestLocked(p);
        }

        /// Steps relative to the current requested step, clamping to `[0, total_steps - 1]`.
        pub fn stepDelta(self: *Self, delta: i32) u64 {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            const current: i64 = @intCast(self.latest_req.step);
            const max_step: i64 = @intCast(self.total_steps - 1);
            const next_step: u32 = @intCast(std.math.clamp(current + @as(i64, delta), @as(i64, 0), max_step));
            self.accum_ns = 0;
            var p = self.latest_req.params();
            p.step = next_step;
            return self.bumpLatestLocked(p);
        }

        /// Updates the slice plane configuration while preserving the current timestep.
        pub fn updateSlice(self: *Self, slice: SliceConfig) u64 {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            var p = self.latest_req.params();
            p.slice = slice;
            return self.bumpLatestLocked(p);
        }

        /// Toggles play/pause state and returns the new `is_playing` state.
        pub fn togglePlay(self: *Self) bool {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            self.is_playing = !self.is_playing;
            self.accum_ns = 0;
            return self.is_playing;
        }

        /// Explicitly sets play/pause state.
        pub fn setPlaying(self: *Self, playing: bool) void {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            self.is_playing = playing;
            self.accum_ns = 0;
        }

        /// Toggles end-of-sequence looping and returns the new `loop_enabled` state.
        pub fn toggleLoop(self: *Self) bool {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            self.loop_enabled = !self.loop_enabled;
            return self.loop_enabled;
        }

        /// Sets playback framerate, clamped to `[0.5, 120.0]`.
        pub fn setFps(self: *Self, fps: f32) void {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            self.fps = sanitizeFps(fps);
        }

        /// Advances the playback accumulator by `dt_ns` and steps forward when a frame period elapses.
        pub fn tickPlaybackNs(self: *Self, dt_ns: i96) bool {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            if (!self.is_playing or self.total_steps <= 1 or dt_ns <= 0) {
                return false;
            }

            const period_ns: i96 = @intFromFloat(@round(1_000_000_000.0 / @as(f64, self.fps)));
            self.accum_ns += dt_ns;
            if (self.accum_ns < period_ns) {
                return false;
            }

            self.accum_ns = @rem(self.accum_ns, period_ns);

            if (self.loop_enabled) {
                var looped = self.latest_req.params();
                looped.step = (self.latest_req.step + 1) % self.total_steps;
                _ = self.bumpLatestLocked(looped);
                return true;
            }

            if (self.latest_req.step + 1 >= self.total_steps) {
                self.is_playing = false;
                self.accum_ns = 0;
                return false;
            }

            const next_step = self.latest_req.step + 1;
            if (next_step == self.total_steps - 1) {
                self.is_playing = false;
                self.accum_ns = 0;
            }
            var advanced = self.latest_req.params();
            advanced.step = next_step;
            _ = self.bumpLatestLocked(advanced);
            return true;
        }

        fn tryStartLocked(self: *Self) ?ViewportRequest {
            if (!self.shutdown and
                self.worker_state == .idle and
                self.rendered_req.epoch < self.latest_req.epoch)
            {
                self.worker_state = .busy;
                self.active_req = self.latest_req;
                return self.active_req;
            }
            return null;
        }

        /// Blocks until a newer `ViewportRequest` is ready to process, returning `null` only on shutdown.
        pub fn workerWaitAndStart(self: *Self) ?ViewportRequest {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            while (!self.shutdown and
                !(self.worker_state == .idle and self.rendered_req.epoch < self.latest_req.epoch))
            {
                self.cond.waitUncancelable(self.io, &self.mutex);
            }

            if (self.shutdown) {
                return null;
            }

            return self.tryStartLocked();
        }

        /// Non-blocking attempt for the worker to claim the latest pending request if idle.
        pub fn workerTryStart(self: *Self) ?ViewportRequest {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            return self.tryStartLocked();
        }

        /// Lock-free cooperative cancellation check for a worker executing `epoch`.
        pub fn workerShouldAbort(self: *const Self, epoch: u64) bool {
            return self.shutdown_atomic.load(.acquire) or self.cancel_epoch_atomic.load(.acquire) > epoch;
        }

        /// Commits `payload` and stores it as `pending_result` only if `req.epoch == latest_req.epoch`.
        /// Otherwise frees `payload` (if `deinit_payload_fn` is set), marks worker idle, and returns `false`.
        pub fn workerFinishCommit(self: *Self, req: ViewportRequest, payload: ResultType) bool {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            if (self.worker_state == .busy and
                self.active_req.epoch == req.epoch and
                req.epoch == self.latest_req.epoch)
            {
                self.worker_state = .idle;
                self.rendered_req = self.latest_req;
                if (self.pending_result) |old| {
                    self.destroyPayload(old.payload);
                }
                self.pending_result = .{
                    .req = self.rendered_req,
                    .payload = payload,
                };
                self.cond.broadcast(self.io);
                return true;
            }

            if (self.worker_state == .busy and self.active_req.epoch == req.epoch) {
                self.worker_state = .idle;
                self.cond.broadcast(self.io);
            }
            self.destroyPayload(payload);
            return false;
        }

        /// Marks a busy worker idle after aborting a stale job.
        pub fn workerAbortStale(self: *Self) void {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            if (self.worker_state == .busy) {
                self.worker_state = .idle;
                self.cond.broadcast(self.io);
            }
        }

        /// Ends `req` without a result: there is nothing to load. The worker then
        /// waits for a newer request instead of claiming this one again (`027`
        /// FR-013).
        pub fn workerFinishEmpty(self: *Self, req: ViewportRequest) void {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            if (self.worker_state != .busy or self.active_req.epoch != req.epoch) return;
            self.worker_state = .idle;
            if (req.epoch == self.latest_req.epoch) self.rendered_req = self.latest_req;
            self.cond.broadcast(self.io);
        }

        /// Takes ownership of the latest completed `RenderedResult` for GPU upload, if available.
        pub fn takeRenderedResult(self: *Self) ?RenderedResult {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            const res = self.pending_result orelse return null;
            self.pending_result = null;
            return res;
        }

        /// Returns a thread-safe snapshot of the current playback UI state.
        pub fn playbackSnapshot(self: *Self) PlaybackState {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            return .{
                .current_step = self.latest_req.step,
                .total_steps = self.total_steps,
                .is_playing = self.is_playing,
                .loop_enabled = self.loop_enabled,
                .fps = self.fps,
                .representation = self.latest_req.representation,
                .active_scalar_idx = self.latest_req.active_scalar_idx,
                .time_axis_id = self.latest_req.time_axis_id,
                .scalar_field_count = self.scalar_field_count,
                .time_axis_count = self.time_axis_count,
            };
        }

        /// Returns internal controller state for verification and diagnostics.
        pub fn debugState(self: *Self) DebugState {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            return .{
                .latest_req = self.latest_req,
                .active_req = self.active_req,
                .rendered_req = self.rendered_req,
                .worker_state = self.worker_state,
                .total_steps = self.total_steps,
                .is_playing = self.is_playing,
                .loop_enabled = self.loop_enabled,
                .fps = self.fps,
                .has_pending_result = self.pending_result != null,
                .shutdown = self.shutdown,
                .scalar_field_count = self.scalar_field_count,
                .time_axis_count = self.time_axis_count,
            };
        }

        /// Blocks until the worker is idle and `rendered_req.epoch == latest_req.epoch`.
        pub fn waitForQuiescence(self: *Self) void {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            while (!self.shutdown and
                !(self.worker_state == .idle and self.rendered_req.epoch == self.latest_req.epoch))
            {
                self.cond.waitUncancelable(self.io, &self.mutex);
            }
        }

        /// Signals the worker to exit `workerWaitAndStart` and abort in-flight work.
        pub fn requestShutdown(self: *Self) void {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            self.shutdown = true;
            self.shutdown_atomic.store(true, .release);
            self.cond.broadcast(self.io);
        }

        /// Verifies all safety invariants from `specs/002-viewer-studio/playback.qnt` and the viewport
        /// invariants of `specs/003-cross-platform/ui_viewport.qnt` under the mutex.
        /// `exactConvergenceInv` compares the full composite request via `ViewportRequest.payloadEql`.
        pub fn checkInvariants(self: *Self) InvariantError!void {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            // 1. epochOrderingInv
            if (self.rendered_req.epoch > self.latest_req.epoch or
                self.active_req.epoch > self.latest_req.epoch or
                (self.worker_state == .busy and self.active_req.epoch <= self.rendered_req.epoch))
            {
                return error.EpochOrderingViolated;
            }

            // 2. validStepBoundsInv
            if (self.total_steps < 1 or
                self.latest_req.step >= self.total_steps or
                self.active_req.step >= self.total_steps or
                self.rendered_req.step >= self.total_steps)
            {
                return error.ValidStepBoundsViolated;
            }

            // 3. exactConvergenceInv
            if (self.worker_state == .idle and
                self.rendered_req.epoch == self.latest_req.epoch and
                !ViewportRequest.payloadEql(self.rendered_req, self.latest_req))
            {
                return error.ExactConvergenceViolated;
            }
        }
    };
}

// --- Tests ---

const TestPayloadTracker = struct {
    var live_count: std.atomic.Value(isize) = .init(0);

    const Payload = struct {
        epoch: u64,
        step: u32,
    };

    fn create(epoch: u64, step: u32) Payload {
        _ = live_count.fetchAdd(1, .acq_rel);
        return .{ .epoch = epoch, .step = step };
    }

    fn destroy(_: Payload) void {
        _ = live_count.fetchSub(1, .acq_rel);
    }

    fn reset() void {
        live_count.store(0, .seq_cst);
    }
};

test "initialization, parameter clamping, and stepping bounds" {
    const io = std.testing.io;
    const Ctrl = PlaybackController(void);

    // total_steps == 0 clamps to 1
    var ctrl = Ctrl.init(io, 0, null);
    defer ctrl.deinit();
    try ctrl.checkInvariants();

    const snap0 = ctrl.playbackSnapshot();
    try std.testing.expectEqual(@as(u32, 1), snap0.total_steps);
    try std.testing.expectEqual(@as(u32, 0), snap0.current_step);
    try std.testing.expect(!snap0.is_playing);
    try std.testing.expect(snap0.loop_enabled);
    try std.testing.expectEqual(@as(f32, 15.0), snap0.fps);

    // Clamp fps bounds and NaN
    ctrl.setFps(0.01);
    try std.testing.expectEqual(@as(f32, 0.5), ctrl.playbackSnapshot().fps);
    ctrl.setFps(999.0);
    try std.testing.expectEqual(@as(f32, 120.0), ctrl.playbackSnapshot().fps);
    ctrl.setFps(std.math.nan(f32));
    try std.testing.expectEqual(@as(f32, 15.0), ctrl.playbackSnapshot().fps);

    // Reset to 5 steps and verify clamping on step and slice normalized_pos
    const e1 = ctrl.resetDataset(5, .{ .enabled = true, .axis = .x, .normalized_pos = 1.75 });
    try std.testing.expectEqual(@as(u64, 1), e1);
    try ctrl.checkInvariants();
    try std.testing.expectEqual(@as(f32, 1.0), ctrl.debugState().latest_req.slice.normalized_pos);

    const e2 = ctrl.userUpdateViewport(99, .{ .enabled = true, .axis = .y, .normalized_pos = -0.25 });
    try std.testing.expectEqual(@as(u64, 2), e2);
    try std.testing.expectEqual(@as(u32, 4), ctrl.playbackSnapshot().current_step);
    try std.testing.expectEqual(@as(f32, 0.0), ctrl.debugState().latest_req.slice.normalized_pos);

    _ = ctrl.setStep(2);
    try std.testing.expectEqual(@as(u32, 2), ctrl.playbackSnapshot().current_step);
    _ = ctrl.stepDelta(-10);
    try std.testing.expectEqual(@as(u32, 0), ctrl.playbackSnapshot().current_step);
    _ = ctrl.stepDelta(10);
    try std.testing.expectEqual(@as(u32, 4), ctrl.playbackSnapshot().current_step);
    _ = ctrl.updateSlice(.{ .enabled = false, .axis = .z, .normalized_pos = std.math.nan(f32) });
    try std.testing.expectEqual(@as(f32, 0.5), ctrl.debugState().latest_req.slice.normalized_pos);
    try ctrl.checkInvariants();
}

test "tickPlaybackNs accumulation, loop wrap, and non-looping end stop" {
    const io = std.testing.io;
    const Ctrl = PlaybackController(void);
    var ctrl = Ctrl.init(io, 3, null);
    defer ctrl.deinit();

    ctrl.setFps(10.0); // 100_000_000 ns per frame
    try std.testing.expect(!ctrl.tickPlaybackNs(100_000_000)); // paused

    try std.testing.expect(ctrl.togglePlay());
    try std.testing.expect(!ctrl.tickPlaybackNs(40_000_000));
    try std.testing.expect(!ctrl.tickPlaybackNs(40_000_000));
    try std.testing.expect(ctrl.tickPlaybackNs(20_000_000)); // 0 -> 1
    try std.testing.expectEqual(@as(u32, 1), ctrl.playbackSnapshot().current_step);

    try std.testing.expect(ctrl.tickPlaybackNs(100_000_000)); // 1 -> 2
    try std.testing.expectEqual(@as(u32, 2), ctrl.playbackSnapshot().current_step);
    try std.testing.expect(ctrl.tickPlaybackNs(100_000_000)); // 2 -> 0 (loop)
    try std.testing.expectEqual(@as(u32, 0), ctrl.playbackSnapshot().current_step);
    try std.testing.expect(ctrl.playbackSnapshot().is_playing);

    // Disable looping: 0 -> 1 -> 2 and stop
    try std.testing.expect(!ctrl.toggleLoop());
    try std.testing.expect(ctrl.tickPlaybackNs(100_000_000)); // 0 -> 1
    try std.testing.expect(ctrl.playbackSnapshot().is_playing);
    try std.testing.expect(ctrl.tickPlaybackNs(100_000_000)); // 1 -> 2 and stops
    try std.testing.expectEqual(@as(u32, 2), ctrl.playbackSnapshot().current_step);
    try std.testing.expect(!ctrl.playbackSnapshot().is_playing);
    try std.testing.expect(!ctrl.tickPlaybackNs(100_000_000));
    try ctrl.checkInvariants();
}

test "worker coalescing, cancellation, stale rejection, and payload ownership" {
    const io = std.testing.io;
    TestPayloadTracker.reset();

    const Ctrl = PlaybackController(TestPayloadTracker.Payload);
    var ctrl = Ctrl.init(io, 10, TestPayloadTracker.destroy);
    {
        defer ctrl.deinit();
        try ctrl.checkInvariants();

        // Coalesce 3 rapid updates before worker starts
        _ = ctrl.userUpdateViewport(1, .{ .enabled = true, .axis = .x, .normalized_pos = 0.2 });
        _ = ctrl.userUpdateViewport(4, .{ .enabled = true, .axis = .y, .normalized_pos = 0.4 });
        const e3 = ctrl.userUpdateViewport(7, .{ .enabled = false, .axis = .z, .normalized_pos = 0.8 });
        try ctrl.checkInvariants();

        const job3 = ctrl.workerTryStart().?;
        try std.testing.expectEqual(e3, job3.epoch);
        try std.testing.expectEqual(@as(u32, 7), job3.step);
        try std.testing.expect(ctrl.workerTryStart() == null);
        try std.testing.expect(!ctrl.workerShouldAbort(job3.epoch));
        try ctrl.checkInvariants();

        // Supersede while worker is busy
        const e4 = ctrl.setStep(8);
        try std.testing.expect(ctrl.workerShouldAbort(job3.epoch));
        try std.testing.expect(!ctrl.workerShouldAbort(e4));
        try ctrl.checkInvariants();

        // Stale commit must fail and destroy payload cleanly
        try std.testing.expect(!ctrl.workerFinishCommit(job3, TestPayloadTracker.create(job3.epoch, job3.step)));
        try std.testing.expectEqual(@as(isize, 0), TestPayloadTracker.live_count.load(.acquire));
        try std.testing.expect(ctrl.takeRenderedResult() == null);
        try ctrl.checkInvariants();

        // Claim epoch 4, supersede with epoch 5, explicitly abort stale
        const job4 = ctrl.workerTryStart().?;
        try std.testing.expectEqual(e4, job4.epoch);
        const e5 = ctrl.updateSlice(.{ .enabled = true, .axis = .x, .normalized_pos = 0.9 });
        ctrl.workerAbortStale();
        try std.testing.expectEqual(Ctrl.WorkerState.idle, ctrl.debugState().worker_state);
        try ctrl.checkInvariants();

        // Claim and commit epoch 5
        const job5 = ctrl.workerTryStart().?;
        try std.testing.expectEqual(e5, job5.epoch);
        try std.testing.expect(ctrl.workerFinishCommit(job5, TestPayloadTracker.create(job5.epoch, job5.step)));
        try std.testing.expectEqual(@as(isize, 1), TestPayloadTracker.live_count.load(.acquire));
        try ctrl.checkInvariants();

        // Commit epoch 6 without taking epoch 5 first -> old pending_result destroyed
        const e6 = ctrl.setStep(9);
        const job6 = ctrl.workerTryStart().?;
        try std.testing.expectEqual(e6, job6.epoch);
        try std.testing.expect(ctrl.workerFinishCommit(job6, TestPayloadTracker.create(job6.epoch, job6.step)));
        try std.testing.expectEqual(@as(isize, 1), TestPayloadTracker.live_count.load(.acquire));

        const taken = ctrl.takeRenderedResult().?;
        try std.testing.expectEqual(e6, taken.req.epoch);
        try std.testing.expectEqual(@as(u32, 9), taken.req.step);
        TestPayloadTracker.destroy(taken.payload);
        try std.testing.expectEqual(@as(isize, 0), TestPayloadTracker.live_count.load(.acquire));

        // Reset dataset to fewer steps while worker is busy with step 9
        const e7 = ctrl.setStep(9);
        const job7 = ctrl.workerTryStart().?;
        try std.testing.expectEqual(e7, job7.epoch);
        const e8 = ctrl.resetDataset(2, .{ .enabled = false, .axis = .z, .normalized_pos = 0.5 });
        try ctrl.checkInvariants();
        try std.testing.expect(ctrl.workerShouldAbort(job7.epoch));
        ctrl.workerAbortStale();
        const job8 = ctrl.workerTryStart().?;
        try std.testing.expectEqual(e8, job8.epoch);
        try std.testing.expect(ctrl.workerFinishCommit(job8, TestPayloadTracker.create(job8.epoch, job8.step)));
        try std.testing.expectEqual(@as(isize, 1), TestPayloadTracker.live_count.load(.acquire));
        try ctrl.checkInvariants();

        ctrl.requestShutdown();
        try std.testing.expect(ctrl.workerWaitAndStart() == null);
    }
    try std.testing.expectEqual(@as(isize, 0), TestPayloadTracker.live_count.load(.acquire));
}

test "10000-step randomized state-machine simulation preserves playback.qnt invariants" {
    const io = std.testing.io;
    TestPayloadTracker.reset();

    const Ctrl = PlaybackController(TestPayloadTracker.Payload);
    var ctrl = Ctrl.init(io, 6, TestPayloadTracker.destroy);
    {
        defer ctrl.deinit();

        var prng = std.Random.DefaultPrng.init(0x9e37_79b9_7f4a_7c15);
        const rand = prng.random();
        var active_job: ?Ctrl.ViewportRequest = null;

        const axes = [_]plane_slice.Axis{ .x, .y, .z };

        for (0..10_000) |_| {
            switch (rand.intRangeAtMost(u8, 0, 10)) {
                0 => {
                    const step = rand.intRangeAtMost(u32, 0, 10);
                    const slice: Ctrl.SliceConfig = .{
                        .enabled = rand.boolean(),
                        .axis = axes[rand.intRangeAtMost(usize, 0, 2)],
                        .normalized_pos = rand.float(f32) * 1.4 - 0.2,
                    };
                    _ = ctrl.userUpdateViewport(step, slice);
                },
                1 => _ = ctrl.setStep(rand.intRangeAtMost(u32, 0, 10)),
                2 => _ = ctrl.stepDelta(rand.intRangeAtMost(i32, -5, 5)),
                3 => _ = ctrl.updateSlice(.{
                    .enabled = rand.boolean(),
                    .axis = axes[rand.intRangeAtMost(usize, 0, 2)],
                    .normalized_pos = rand.float(f32),
                }),
                4 => {
                    _ = ctrl.togglePlay();
                    if (rand.boolean()) _ = ctrl.toggleLoop();
                    ctrl.setFps(rand.float(f32) * 150.0);
                },
                5 => _ = ctrl.tickPlaybackNs(rand.intRangeAtMost(i96, 1_000_000, 150_000_000)),
                6 => {
                    if (active_job == null) {
                        active_job = ctrl.workerTryStart();
                    }
                },
                7 => {
                    if (active_job) |job| {
                        const res = TestPayloadTracker.create(job.epoch, job.step);
                        _ = ctrl.workerFinishCommit(job, res);
                        active_job = null;
                    }
                },
                8 => {
                    if (active_job) |job| {
                        if (ctrl.workerShouldAbort(job.epoch)) {
                            ctrl.workerAbortStale();
                            active_job = null;
                        }
                    }
                },
                9 => {
                    if (ctrl.takeRenderedResult()) |taken| {
                        TestPayloadTracker.destroy(taken.payload);
                    }
                },
                10 => {
                    _ = ctrl.resetDataset(rand.intRangeAtMost(u32, 0, 8), .{
                        .enabled = rand.boolean(),
                        .axis = axes[rand.intRangeAtMost(usize, 0, 2)],
                        .normalized_pos = rand.float(f32),
                    });
                },
                else => unreachable,
            }

            try ctrl.checkInvariants();
        }

        // Drain active job & pending work to quiescence
        ctrl.setPlaying(false);
        if (active_job) |job| {
            if (ctrl.workerShouldAbort(job.epoch)) {
                ctrl.workerAbortStale();
            } else {
                _ = ctrl.workerFinishCommit(job, TestPayloadTracker.create(job.epoch, job.step));
            }
            active_job = null;
        }
        if (ctrl.workerTryStart()) |job| {
            try std.testing.expect(ctrl.workerFinishCommit(job, TestPayloadTracker.create(job.epoch, job.step)));
        }
        if (ctrl.takeRenderedResult()) |taken| {
            TestPayloadTracker.destroy(taken.payload);
        }

        try ctrl.checkInvariants();
        const dbg = ctrl.debugState();
        try std.testing.expectEqual(Ctrl.WorkerState.idle, dbg.worker_state);
        try std.testing.expectEqual(dbg.latest_req.epoch, dbg.rendered_req.epoch);
        try std.testing.expect(Ctrl.ViewportRequest.payloadEql(dbg.latest_req, dbg.rendered_req));
    }

    try std.testing.expectEqual(@as(isize, 0), TestPayloadTracker.live_count.load(.acquire));
}

test "multi-threaded stress test: concurrent ticks, scrubbing, slice jitter, and cancellation" {
    const io = std.testing.io;
    TestPayloadTracker.reset();

    const Ctrl = PlaybackController(TestPayloadTracker.Payload);
    var ctrl = Ctrl.init(io, 32, TestPayloadTracker.destroy);
    {
        defer ctrl.deinit();

        const Shared = struct {
            ctrl: *Ctrl,
            stop_producers: std.atomic.Value(bool) = .init(false),
            invariant_failures: std.atomic.Value(usize) = .init(0),
            committed_count: std.atomic.Value(usize) = .init(0),
            aborted_count: std.atomic.Value(usize) = .init(0),
            taken_count: std.atomic.Value(usize) = .init(0),
        };

        const Worker = struct {
            fn run(s: *Shared) void {
                while (s.ctrl.workerWaitAndStart()) |req| {
                    var cancelled = false;
                    for (0..48) |_| {
                        if (s.ctrl.workerShouldAbort(req.epoch)) {
                            cancelled = true;
                            break;
                        }
                        std.atomic.spinLoopHint();
                    }

                    if (cancelled) {
                        s.ctrl.workerAbortStale();
                        _ = s.aborted_count.fetchAdd(1, .acq_rel);
                    } else {
                        const payload = TestPayloadTracker.create(req.epoch, req.step);
                        if (s.ctrl.workerFinishCommit(req, payload)) {
                            _ = s.committed_count.fetchAdd(1, .acq_rel);
                        } else {
                            _ = s.aborted_count.fetchAdd(1, .acq_rel);
                        }
                    }

                    s.ctrl.checkInvariants() catch {
                        _ = s.invariant_failures.fetchAdd(1, .acq_rel);
                    };
                }
            }
        };

        const Playhead = struct {
            fn run(s: *Shared) void {
                s.ctrl.setFps(60.0);
                s.ctrl.setPlaying(true);
                for (0..1_200) |i| {
                    if (s.stop_producers.load(.acquire)) break;
                    _ = s.ctrl.tickPlaybackNs(17_000_000);
                    if (i % 150 == 0) _ = s.ctrl.toggleLoop();
                    if (i % 200 == 0) _ = s.ctrl.togglePlay();
                    s.ctrl.checkInvariants() catch {
                        _ = s.invariant_failures.fetchAdd(1, .acq_rel);
                    };
                    if (i % 16 == 0) std.Thread.yield() catch {};
                }
            }
        };

        const Scrubber = struct {
            fn run(s: *Shared) void {
                const axes = [_]plane_slice.Axis{ .x, .y, .z };
                for (0..1_500) |i| {
                    if (s.stop_producers.load(.acquire)) break;
                    switch (i % 4) {
                        0 => _ = s.ctrl.userUpdateViewport(@intCast(i % 40), .{
                            .enabled = (i % 2) == 0,
                            .axis = axes[i % 3],
                            .normalized_pos = @as(f32, @floatFromInt(i % 100)) / 99.0,
                        }),
                        1 => _ = s.ctrl.setStep(@intCast((i * 7) % 35)),
                        2 => _ = s.ctrl.stepDelta(if (i % 3 == 0) -2 else 1),
                        3 => _ = s.ctrl.updateSlice(.{
                            .enabled = true,
                            .axis = axes[(i + 1) % 3],
                            .normalized_pos = @as(f32, @floatFromInt(i % 50)) / 49.0,
                        }),
                        else => unreachable,
                    }
                    s.ctrl.checkInvariants() catch {
                        _ = s.invariant_failures.fetchAdd(1, .acq_rel);
                    };
                    if (i % 11 == 0) std.Thread.yield() catch {};
                }
            }
        };

        var shared = Shared{ .ctrl = &ctrl };
        const worker_thread = try std.Thread.spawn(.{}, Worker.run, .{&shared});
        errdefer {
            ctrl.requestShutdown();
            worker_thread.join();
        }
        const playhead_thread = try std.Thread.spawn(.{}, Playhead.run, .{&shared});
        const scrubber_thread = try std.Thread.spawn(.{}, Scrubber.run, .{&shared});

        // Main thread acts as viewport UI consumer checking snapshots and invariants concurrently
        for (0..1_000) |i| {
            _ = ctrl.playbackSnapshot();
            if (ctrl.takeRenderedResult()) |taken| {
                TestPayloadTracker.destroy(taken.payload);
                _ = shared.taken_count.fetchAdd(1, .acq_rel);
            }
            try ctrl.checkInvariants();
            if (i % 9 == 0) std.Thread.yield() catch {};
        }

        shared.stop_producers.store(true, .release);
        playhead_thread.join();
        scrubber_thread.join();

        ctrl.setPlaying(false);
        const final_epoch = ctrl.userUpdateViewport(5, .{
            .enabled = true,
            .axis = .y,
            .normalized_pos = 0.375,
        });

        ctrl.waitForQuiescence();
        try ctrl.checkInvariants();

        if (ctrl.takeRenderedResult()) |taken| {
            TestPayloadTracker.destroy(taken.payload);
            _ = shared.taken_count.fetchAdd(1, .acq_rel);
        }

        const dbg = ctrl.debugState();
        try std.testing.expectEqual(Ctrl.WorkerState.idle, dbg.worker_state);
        try std.testing.expectEqual(final_epoch, dbg.latest_req.epoch);
        try std.testing.expectEqual(dbg.latest_req.epoch, dbg.rendered_req.epoch);
        try std.testing.expect(Ctrl.ViewportRequest.payloadEql(dbg.latest_req, dbg.rendered_req));
        try std.testing.expectEqual(@as(usize, 0), shared.invariant_failures.load(.acquire));

        ctrl.requestShutdown();
        worker_thread.join();
        try ctrl.checkInvariants();
    }

    try std.testing.expectEqual(@as(isize, 0), TestPayloadTracker.live_count.load(.acquire));
}

test "composite request fields survive step, slice, tick, and legacy viewport updates" {
    const io = std.testing.io;
    const Ctrl = PlaybackController(void);
    var ctrl = Ctrl.init(io, 1, null);
    defer ctrl.deinit();

    const e1 = ctrl.resetDatasetShape(.{ .total_steps = 5, .scalar_field_count = 3, .time_axis_count = 2 }, .{
        .step = 1,
        .slice = .{ .enabled = true, .axis = .x, .normalized_pos = 0.25 },
        .representation = .wireframe,
        .active_scalar_idx = 2,
        .time_axis_id = 1,
    });
    try std.testing.expectEqual(@as(u64, 1), e1);
    try ctrl.checkInvariants();

    const expectKept = struct {
        fn check(c: *Ctrl) !void {
            const p = c.latestParams();
            try std.testing.expectEqual(RepresentationMode.wireframe, p.representation);
            try std.testing.expectEqual(@as(usize, 2), p.active_scalar_idx.?);
            try std.testing.expectEqual(@as(u32, 1), p.time_axis_id);
            try c.checkInvariants();
        }
    }.check;

    try std.testing.expectEqual(@as(u64, 2), ctrl.setStep(3));
    try expectKept(&ctrl);
    try std.testing.expectEqual(@as(u64, 3), ctrl.stepDelta(1));
    try expectKept(&ctrl);
    try std.testing.expectEqual(@as(u64, 4), ctrl.updateSlice(.{ .enabled = false, .axis = .y, .normalized_pos = 0.5 }));
    try expectKept(&ctrl);
    try std.testing.expectEqual(@as(u64, 5), ctrl.userUpdateViewport(0, .{ .enabled = true, .axis = .z, .normalized_pos = 0.75 }));
    try expectKept(&ctrl);

    ctrl.setFps(10.0);
    ctrl.setPlaying(true);
    try std.testing.expect(ctrl.tickPlaybackNs(100_000_000)); // loop path 0 -> 1
    try expectKept(&ctrl);
    _ = ctrl.toggleLoop();
    try std.testing.expect(ctrl.tickPlaybackNs(100_000_000)); // non-loop path 1 -> 2
    try expectKept(&ctrl);

    const snap = ctrl.playbackSnapshot();
    try std.testing.expectEqual(RepresentationMode.wireframe, snap.representation);
    try std.testing.expectEqual(@as(usize, 2), snap.active_scalar_idx.?);
    try std.testing.expectEqual(@as(u32, 1), snap.time_axis_id);
    try std.testing.expectEqual(@as(usize, 3), snap.scalar_field_count);
    try std.testing.expectEqual(@as(u32, 2), snap.time_axis_count);
}

test "composite setters bump exactly one epoch each and clamp to dataset shape" {
    const io = std.testing.io;
    const Ctrl = PlaybackController(void);
    var ctrl = Ctrl.init(io, 4, null);
    defer ctrl.deinit();

    // Before any shape is provided there are no scalar fields and only time axis 0.
    try std.testing.expectEqual(@as(u64, 1), ctrl.setActiveScalar(0));
    try std.testing.expect(ctrl.latestParams().active_scalar_idx == null);
    try std.testing.expectEqual(@as(u64, 2), ctrl.setTimeAxis(1));
    try std.testing.expectEqual(@as(u32, 0), ctrl.latestParams().time_axis_id);

    _ = ctrl.resetDatasetShape(.{ .total_steps = 4, .scalar_field_count = 2, .time_axis_count = 3 }, .{});
    const base = ctrl.debugState().latest_req.epoch;
    try std.testing.expectEqual(@as(usize, 2), ctrl.debugState().scalar_field_count);
    try std.testing.expectEqual(@as(u32, 3), ctrl.debugState().time_axis_count);

    // Same value twice still bumps (no dedup), mirroring `updateViewportReq`.
    try std.testing.expectEqual(base + 1, ctrl.setRepresentation(.points));
    try std.testing.expectEqual(base + 2, ctrl.setRepresentation(.points));
    try std.testing.expectEqual(base + 3, ctrl.setActiveScalar(1));
    try std.testing.expectEqual(@as(usize, 1), ctrl.latestParams().active_scalar_idx.?);
    try std.testing.expectEqual(base + 4, ctrl.setActiveScalar(2)); // out of range -> null
    try std.testing.expect(ctrl.latestParams().active_scalar_idx == null);
    try std.testing.expectEqual(base + 5, ctrl.setTimeAxis(2));
    try std.testing.expectEqual(@as(u32, 2), ctrl.latestParams().time_axis_id);
    try std.testing.expectEqual(base + 6, ctrl.setTimeAxis(3)); // out of range -> 0
    try std.testing.expectEqual(@as(u32, 0), ctrl.latestParams().time_axis_id);

    // Composite update clamps step and slice as well.
    try std.testing.expectEqual(base + 7, ctrl.userUpdateViewportParams(.{
        .step = 99,
        .slice = .{ .enabled = true, .axis = .y, .normalized_pos = 4.0 },
        .representation = .surface,
        .active_scalar_idx = 0,
        .time_axis_id = 1,
    }));
    const p = ctrl.latestParams();
    try std.testing.expectEqual(@as(u32, 3), p.step);
    try std.testing.expectEqual(@as(f32, 1.0), p.slice.normalized_pos);
    try std.testing.expectEqual(RepresentationMode.surface, p.representation);
    try std.testing.expectEqual(@as(usize, 0), p.active_scalar_idx.?);
    try std.testing.expectEqual(@as(u32, 1), p.time_axis_id);
    try ctrl.checkInvariants();

    // Legacy resetDataset keeps representation, clears scalar, and selects time axis 0.
    _ = ctrl.resetDataset(2, .{ .enabled = false, .axis = .z, .normalized_pos = 0.5 });
    const after = ctrl.latestParams();
    try std.testing.expectEqual(@as(u32, 0), after.step);
    try std.testing.expectEqual(RepresentationMode.surface, after.representation);
    try std.testing.expect(after.active_scalar_idx == null);
    try std.testing.expectEqual(@as(u32, 0), after.time_axis_id);
    try std.testing.expectEqual(@as(usize, 0), ctrl.debugState().scalar_field_count);
    try std.testing.expectEqual(@as(u32, 1), ctrl.debugState().time_axis_count);
    try ctrl.checkInvariants();
}

test "payloadEql distinguishes every composite field" {
    const Ctrl = PlaybackController(void);
    const a: Ctrl.ViewportRequest = .{
        .epoch = 1,
        .step = 2,
        .slice = .{ .enabled = true, .axis = .x, .normalized_pos = 0.5 },
        .representation = .wireframe,
        .active_scalar_idx = 0,
        .time_axis_id = 1,
    };
    var b = a;
    b.epoch = 9; // epoch is not part of the payload
    try std.testing.expect(Ctrl.ViewportRequest.payloadEql(a, b));

    b = a;
    b.representation = .points;
    try std.testing.expect(!Ctrl.ViewportRequest.payloadEql(a, b));
    b = a;
    b.active_scalar_idx = null;
    try std.testing.expect(!Ctrl.ViewportRequest.payloadEql(a, b));
    try std.testing.expect(!Ctrl.ViewportRequest.payloadEql(b, a));
    b = a;
    b.active_scalar_idx = 1;
    try std.testing.expect(!Ctrl.ViewportRequest.payloadEql(a, b));
    b = a;
    b.time_axis_id = 0;
    try std.testing.expect(!Ctrl.ViewportRequest.payloadEql(a, b));
    b = a;
    b.step = 3;
    try std.testing.expect(!Ctrl.ViewportRequest.payloadEql(a, b));

    // Legacy-style literals default the new fields and still compare equal.
    const legacy_a: Ctrl.ViewportRequest = .{ .epoch = 0, .step = 0, .slice = .{} };
    const legacy_b: Ctrl.ViewportRequest = .{ .epoch = 0, .step = 0, .slice = .{} };
    try std.testing.expect(Ctrl.ViewportRequest.payloadEql(legacy_a, legacy_b));
}

test "scalar, representation, or time-axis only changes supersede in-flight work and converge exactly" {
    const io = std.testing.io;
    TestPayloadTracker.reset();

    const Ctrl = PlaybackController(TestPayloadTracker.Payload);
    var ctrl = Ctrl.init(io, 3, TestPayloadTracker.destroy);
    {
        defer ctrl.deinit();
        _ = ctrl.resetDatasetShape(.{ .total_steps = 3, .scalar_field_count = 2, .time_axis_count = 2 }, .{});

        const job0 = ctrl.workerTryStart().?;

        // Each non-step change alone must invalidate the running job.
        const e_scalar = ctrl.setActiveScalar(1);
        try std.testing.expect(ctrl.workerShouldAbort(job0.epoch));
        try std.testing.expect(!ctrl.workerFinishCommit(job0, TestPayloadTracker.create(job0.epoch, job0.step)));
        try std.testing.expectEqual(@as(isize, 0), TestPayloadTracker.live_count.load(.acquire));
        try ctrl.checkInvariants();

        const job1 = ctrl.workerTryStart().?;
        try std.testing.expectEqual(e_scalar, job1.epoch);
        try std.testing.expectEqual(@as(usize, 1), job1.active_scalar_idx.?);
        const e_repr = ctrl.setRepresentation(.wireframe);
        try std.testing.expect(ctrl.workerShouldAbort(job1.epoch));
        ctrl.workerAbortStale();
        try ctrl.checkInvariants();

        const job2 = ctrl.workerTryStart().?;
        try std.testing.expectEqual(e_repr, job2.epoch);
        const e_time = ctrl.setTimeAxis(1);
        try std.testing.expect(ctrl.workerShouldAbort(job2.epoch));
        ctrl.workerAbortStale();

        const job3 = ctrl.workerTryStart().?;
        try std.testing.expectEqual(e_time, job3.epoch);
        try std.testing.expect(ctrl.workerFinishCommit(job3, TestPayloadTracker.create(job3.epoch, job3.step)));
        try ctrl.checkInvariants();

        const dbg = ctrl.debugState();
        try std.testing.expectEqual(Ctrl.WorkerState.idle, dbg.worker_state);
        try std.testing.expectEqual(dbg.latest_req.epoch, dbg.rendered_req.epoch);
        try std.testing.expectEqual(RepresentationMode.wireframe, dbg.rendered_req.representation);
        try std.testing.expectEqual(@as(usize, 1), dbg.rendered_req.active_scalar_idx.?);
        try std.testing.expectEqual(@as(u32, 1), dbg.rendered_req.time_axis_id);

        const taken = ctrl.takeRenderedResult().?;
        try std.testing.expectEqual(e_time, taken.req.epoch);
        try std.testing.expectEqual(RepresentationMode.wireframe, taken.req.representation);
        TestPayloadTracker.destroy(taken.payload);

        // exactConvergenceInv must detect a mismatch in any composite field.
        const saved = ctrl.rendered_req;
        ctrl.rendered_req.representation = .points;
        try std.testing.expectError(error.ExactConvergenceViolated, ctrl.checkInvariants());
        ctrl.rendered_req = saved;
        ctrl.rendered_req.active_scalar_idx = null;
        try std.testing.expectError(error.ExactConvergenceViolated, ctrl.checkInvariants());
        ctrl.rendered_req = saved;
        ctrl.rendered_req.time_axis_id = 0;
        try std.testing.expectError(error.ExactConvergenceViolated, ctrl.checkInvariants());
        ctrl.rendered_req = saved;
        try ctrl.checkInvariants();
    }
    try std.testing.expectEqual(@as(isize, 0), TestPayloadTracker.live_count.load(.acquire));
}

test "10000-step randomized composite simulation preserves ui_viewport.qnt epoch invariants" {
    const io = std.testing.io;
    TestPayloadTracker.reset();

    const Ctrl = PlaybackController(TestPayloadTracker.Payload);
    var ctrl = Ctrl.init(io, 3, TestPayloadTracker.destroy);
    {
        defer ctrl.deinit();
        _ = ctrl.resetDatasetShape(.{ .total_steps = 3, .scalar_field_count = 2, .time_axis_count = 2 }, .{});

        var prng = std.Random.DefaultPrng.init(0x5eed_003c_0ffe_e123);
        const rand = prng.random();
        var active_job: ?Ctrl.ViewportRequest = null;

        const axes = [_]plane_slice.Axis{ .x, .y, .z };
        const reprs = [_]RepresentationMode{ .auto, .surface, .wireframe, .points };

        var last_latest: u64 = ctrl.debugState().latest_req.epoch;
        var last_rendered: u64 = ctrl.debugState().rendered_req.epoch;

        for (0..10_000) |_| {
            switch (rand.intRangeAtMost(u8, 0, 10)) {
                0 => _ = ctrl.userUpdateViewportParams(.{
                    .step = rand.intRangeAtMost(u32, 0, 4),
                    .slice = .{
                        .enabled = rand.boolean(),
                        .axis = axes[rand.intRangeAtMost(usize, 0, 2)],
                        .normalized_pos = rand.float(f32),
                    },
                    .representation = reprs[rand.intRangeAtMost(usize, 0, 3)],
                    .active_scalar_idx = if (rand.boolean()) rand.intRangeAtMost(usize, 0, 2) else null,
                    .time_axis_id = rand.intRangeAtMost(u32, 0, 2),
                }),
                1 => _ = ctrl.setRepresentation(reprs[rand.intRangeAtMost(usize, 0, 3)]),
                2 => _ = ctrl.setActiveScalar(if (rand.boolean()) rand.intRangeAtMost(usize, 0, 2) else null),
                3 => _ = ctrl.setTimeAxis(rand.intRangeAtMost(u32, 0, 2)),
                4 => _ = ctrl.setStep(rand.intRangeAtMost(u32, 0, 4)),
                5 => _ = ctrl.updateSlice(.{
                    .enabled = rand.boolean(),
                    .axis = axes[rand.intRangeAtMost(usize, 0, 2)],
                    .normalized_pos = rand.float(f32),
                }),
                6 => {
                    if (active_job == null) active_job = ctrl.workerTryStart();
                },
                7 => {
                    if (active_job) |job| {
                        _ = ctrl.workerFinishCommit(job, TestPayloadTracker.create(job.epoch, job.step));
                        active_job = null;
                    }
                },
                8 => {
                    if (active_job) |job| {
                        if (ctrl.workerShouldAbort(job.epoch)) {
                            ctrl.workerAbortStale();
                            active_job = null;
                        }
                    }
                },
                9 => {
                    if (ctrl.takeRenderedResult()) |taken| {
                        TestPayloadTracker.destroy(taken.payload);
                    }
                },
                10 => {
                    ctrl.setPlaying(true);
                    _ = ctrl.tickPlaybackNs(rand.intRangeAtMost(i96, 1_000_000, 150_000_000));
                },
                else => unreachable,
            }

            try ctrl.checkInvariants();
            const step_state = ctrl.debugState();
            // Epochs never move backwards.
            try std.testing.expect(step_state.latest_req.epoch >= last_latest);
            try std.testing.expect(step_state.rendered_req.epoch >= last_rendered);
            last_latest = step_state.latest_req.epoch;
            last_rendered = step_state.rendered_req.epoch;
        }

        ctrl.setPlaying(false);
        if (active_job) |job| {
            if (ctrl.workerShouldAbort(job.epoch)) {
                ctrl.workerAbortStale();
            } else {
                _ = ctrl.workerFinishCommit(job, TestPayloadTracker.create(job.epoch, job.step));
            }
            active_job = null;
        }
        if (ctrl.workerTryStart()) |job| {
            try std.testing.expect(ctrl.workerFinishCommit(job, TestPayloadTracker.create(job.epoch, job.step)));
        }
        if (ctrl.takeRenderedResult()) |taken| {
            TestPayloadTracker.destroy(taken.payload);
        }

        try ctrl.checkInvariants();
        const dbg = ctrl.debugState();
        try std.testing.expectEqual(Ctrl.WorkerState.idle, dbg.worker_state);
        try std.testing.expectEqual(dbg.latest_req.epoch, dbg.rendered_req.epoch);
        try std.testing.expect(Ctrl.ViewportRequest.payloadEql(dbg.latest_req, dbg.rendered_req));
    }
    try std.testing.expectEqual(@as(isize, 0), TestPayloadTracker.live_count.load(.acquire));
}

test "pin (refactor step 6): PlaybackController.SliceConfig.eql compares enabled, axis, and normalized_pos" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    // Target: PlaybackController.SliceConfig.eql (the type is instantiated as PlaybackController(void)).
    const SliceConfig = PlaybackController(void).SliceConfig;
    const base: SliceConfig = .{};
    try std.testing.expect(!base.enabled);
    try std.testing.expectEqual(plane_slice.Axis.z, base.axis);
    try std.testing.expectEqual(@as(f32, 0.5), base.normalized_pos);

    try std.testing.expect(base.eql(.{ .enabled = false, .axis = .z, .normalized_pos = 0.5 }));
    try std.testing.expect(SliceConfig.eql(base, base));
    try std.testing.expect(!base.eql(.{ .enabled = true }));
    try std.testing.expect(!base.eql(.{ .axis = .x }));
    try std.testing.expect(!base.eql(.{ .normalized_pos = 0.25 }));

    // Plain float comparison: -0.0 equals 0.0, and NaN never equals itself.
    const zero: SliceConfig = .{ .normalized_pos = 0.0 };
    try std.testing.expect(zero.eql(.{ .normalized_pos = -0.0 }));
    const nan_cfg: SliceConfig = .{ .normalized_pos = std.math.nan(f32) };
    try std.testing.expect(!nan_cfg.eql(nan_cfg));
}

test "027 US7: a request with nothing to draw is claimed once, and a newer one is not lost" {
    const Ctrl = PlaybackController(void);
    var ctrl = Ctrl.init(std.testing.io, 3, null);
    defer ctrl.deinit();

    const e1 = ctrl.setStep(1);
    const job1 = ctrl.workerTryStart().?;
    try std.testing.expectEqual(e1, job1.epoch);
    ctrl.workerFinishEmpty(job1);
    try ctrl.checkInvariants();
    try std.testing.expectEqual(null, ctrl.workerTryStart());
    try std.testing.expect(ctrl.takeRenderedResult() == null);

    // A newer request that came during the empty one is still to be claimed.
    _ = ctrl.setStep(2);
    const job2 = ctrl.workerTryStart().?;
    const e3 = ctrl.setStep(0);
    ctrl.workerFinishEmpty(job2);
    try ctrl.checkInvariants();
    const job3 = ctrl.workerTryStart().?;
    try std.testing.expectEqual(e3, job3.epoch);
    // The end of an older request does not end this one.
    ctrl.workerFinishEmpty(job2);
    try std.testing.expectEqual(Ctrl.WorkerState.busy, ctrl.debugState().worker_state);
    try std.testing.expect(ctrl.workerFinishCommit(job3, {}));
    try ctrl.checkInvariants();
}
