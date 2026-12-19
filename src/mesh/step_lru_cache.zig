//! Byte-bounded multi-step LRU cache, recycled scratch pool, and internal
//! performance configuration for `015-fast-playback` (FR-005, FR-012, FR-013).
//!
//! All configuration lives strictly internal (not exposed in GUI Preferences;
//! Preferences UI belongs to `019`).

const std = @import("std");
const shared_mesh = @import("shared_mesh.zig");
const SharedMesh = shared_mesh.SharedMesh;

/// Internal loader performance settings (not exposed in GUI Preferences).
pub const LoaderPerfConfig = struct {
    /// 0 = auto: `min(cpu_count, 8)`. 1 = single-threaded. Clamped to 64.
    parse_threads: u32 = 0,
    /// Total byte budget shared by `StepLruCache` and `MeshScratchPool` (default 2.0 GiB).
    lru_budget_bytes: usize = 2 * 1024 * 1024 * 1024,
    /// Whether the worker attempts 1-step ahead prefetch during playback.
    enable_prefetch: bool = true,

    pub fn effectiveParseThreads(self: LoaderPerfConfig) u32 {
        if (self.parse_threads > 0) return @min(self.parse_threads, 64);
        const cpus = std.Thread.getCpuCount() catch 1;
        return @intCast(@min(@max(cpus, 1), 8));
    }
};

/// Key uniquely identifying a parsed timestep of a specific layer generation.
pub const StepCacheKey = struct {
    layer_id: u32,
    seq_gen: u64,
    local_step: u32,
};

/// Cross-layer byte-bounded LRU cache holding `SharedMesh` handles.
///
/// Callers must hold `StudioLoader.mutex` around cache operations; retained
/// `*SharedMesh` pointers returned by `getRetained` / `latestForLayerRetained`
/// remain safe to read after unlocking and even after eviction.
pub const StepLruCache = struct {
    const Node = struct {
        key: StepCacheKey,
        shared: *SharedMesh,
        prev: ?*Node = null,
        next: ?*Node = null,
    };

    gpa: std.mem.Allocator,
    budget_bytes: usize,
    used_bytes: usize = 0,
    map: std.AutoHashMapUnmanaged(StepCacheKey, *Node) = .empty,
    /// Most-recently-used head and least-recently-used tail.
    head: ?*Node = null,
    tail: ?*Node = null,

    // Observability counters for tests and benchmarks.
    parse_count: u64 = 0,
    hit_count: u64 = 0,
    miss_count: u64 = 0,
    eviction_count: u64 = 0,

    pub fn init(gpa: std.mem.Allocator, budget_bytes: usize) StepLruCache {
        return .{
            .gpa = gpa,
            .budget_bytes = budget_bytes,
        };
    }

    pub fn deinit(self: *StepLruCache) void {
        self.clear();
        self.map.deinit(self.gpa);
        self.* = .{ .gpa = self.gpa, .budget_bytes = self.budget_bytes };
    }

    pub fn entryCount(self: *const StepLruCache) usize {
        return self.map.count();
    }

    /// Looks up `key`. On hit, promotes the entry to MRU, increments `hit_count`,
    /// and returns a retained `*SharedMesh` that the caller must `release()`.
    pub fn getRetained(self: *StepLruCache, key: StepCacheKey) ?*SharedMesh {
        const node = self.map.get(key) orelse {
            self.miss_count += 1;
            return null;
        };
        self.moveToFront(node);
        self.hit_count += 1;
        return node.shared.retain();
    }

    /// Returns the most recently used `SharedMesh` matching `(layer_id, seq_gen)`
    /// (retained; caller must `release()`) for static-cell index reuse.
    pub fn latestForLayerRetained(self: *const StepLruCache, layer_id: u32, seq_gen: u64) ?*SharedMesh {
        var cur = self.head;
        while (cur) |node| : (cur = node.next) {
            if (node.key.layer_id == layer_id and node.key.seq_gen == seq_gen) {
                return node.shared.retain();
            }
        }
        return null;
    }

    /// Inserts or replaces `key` with a retained reference to `shared`.
    /// If `shared.approx_bytes > self.budget_bytes` (single oversized step),
    /// existing entries are evicted and the oversized step is NOT cached so
    /// the caller's own handle still displays it without exceeding budget.
    pub fn put(self: *StepLruCache, key: StepCacheKey, shared: *SharedMesh) !void {
        if (self.map.get(key)) |existing| {
            self.used_bytes -= existing.shared.approx_bytes;
            existing.shared.release();
            existing.shared = shared.retain();
            self.used_bytes += shared.approx_bytes;
            self.moveToFront(existing);
            if (self.used_bytes > self.budget_bytes) self.evictDownToBudget(0);
            return;
        }

        if (shared.approx_bytes > self.budget_bytes) {
            self.clear();
            return;
        }

        const needed = self.budget_bytes - shared.approx_bytes;
        self.evictDownToBudget(needed);

        const node = try self.gpa.create(Node);
        errdefer self.gpa.destroy(node);
        node.* = .{
            .key = key,
            .shared = shared.retain(),
        };
        errdefer node.shared.release();
        try self.map.put(self.gpa, key, node);
        self.pushFront(node);
        self.used_bytes += shared.approx_bytes;
    }

    /// Evicts every entry belonging to `layer_id`.
    pub fn evictLayer(self: *StepLruCache, layer_id: u32) void {
        var cur = self.head;
        while (cur) |node| {
            const next = node.next;
            if (node.key.layer_id == layer_id) {
                self.removeNode(node);
            }
            cur = next;
        }
    }

    /// Evicts every entry of `layer_id` whose `seq_gen != current_gen`.
    pub fn evictStaleGen(self: *StepLruCache, layer_id: u32, current_gen: u64) void {
        var cur = self.head;
        while (cur) |node| {
            const next = node.next;
            if (node.key.layer_id == layer_id and node.key.seq_gen != current_gen) {
                self.removeNode(node);
            }
            cur = next;
        }
    }

    /// Evicts all cached entries while keeping hash-map capacity.
    pub fn clear(self: *StepLruCache) void {
        var cur = self.head;
        while (cur) |node| {
            const next = node.next;
            node.shared.release();
            self.gpa.destroy(node);
            cur = next;
        }
        self.head = null;
        self.tail = null;
        self.used_bytes = 0;
        self.map.clearRetainingCapacity();
    }

    fn evictDownToBudget(self: *StepLruCache, max_bytes: usize) void {
        while (self.used_bytes > max_bytes) {
            const victim = self.tail orelse break;
            self.removeNode(victim);
            self.eviction_count += 1;
        }
    }

    fn removeNode(self: *StepLruCache, node: *Node) void {
        self.unlink(node);
        _ = self.map.remove(node.key);
        self.used_bytes -= node.shared.approx_bytes;
        node.shared.release();
        self.gpa.destroy(node);
    }

    fn pushFront(self: *StepLruCache, node: *Node) void {
        node.prev = null;
        node.next = self.head;
        if (self.head) |h| {
            h.prev = node;
        } else {
            self.tail = node;
        }
        self.head = node;
    }

    fn unlink(self: *StepLruCache, node: *Node) void {
        if (node.prev) |p| {
            p.next = node.next;
        } else {
            self.head = node.next;
        }
        if (node.next) |n| {
            n.prev = node.prev;
        } else {
            self.tail = node.prev;
        }
        node.prev = null;
        node.next = null;
    }

    fn moveToFront(self: *StepLruCache, node: *Node) void {
        if (self.head == node) return;
        self.unlink(node);
        self.pushFront(node);
    }
};

/// Retains up to one recycled large `f32` scratch slice (within a byte cap)
/// to avoid repeated kernel zero-page faults between steps.
pub const MeshScratchPool = struct {
    gpa: std.mem.Allocator,
    max_bytes: usize,
    buf: ?[]f32 = null,

    pub fn init(gpa: std.mem.Allocator, max_bytes: usize) MeshScratchPool {
        return .{ .gpa = gpa, .max_bytes = max_bytes };
    }

    pub fn deinit(self: *MeshScratchPool) void {
        self.clear();
    }

    pub fn clear(self: *MeshScratchPool) void {
        if (self.buf) |b| {
            self.gpa.free(b);
            self.buf = null;
        }
    }

    /// Acquires a slice of length `len`, reusing the pooled buffer when large enough.
    pub fn acquire(self: *MeshScratchPool, len: usize) ![]f32 {
        if (self.buf) |b| {
            self.buf = null;
            if (b.len >= len) return b[0..len];
            self.gpa.free(b);
        }
        return try self.gpa.alloc(f32, len);
    }

    /// Returns a buffer (full allocation) to the pool if within `max_bytes`, else frees it.
    pub fn recycle(self: *MeshScratchPool, full_buf: []f32) void {
        if (full_buf.len * @sizeOf(f32) > self.max_bytes) {
            self.gpa.free(full_buf);
            return;
        }
        if (self.buf) |old| {
            if (old.len >= full_buf.len) {
                self.gpa.free(full_buf);
                return;
            }
            self.gpa.free(old);
        }
        self.buf = full_buf;
    }
};

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

fn makeSizedShared(gpa: std.mem.Allocator, tag: f32) !*SharedMesh {
    const soa = @import("data").soa_mesh;
    var m = soa.SoaMesh.empty;
    errdefer m.deinit(gpa);
    try m.appendVertex(gpa, .{ .x = tag, .y = 0, .z = 0 });
    try m.appendVertex(gpa, .{ .x = tag + 1, .y = 0, .z = 0 });
    try m.appendVertex(gpa, .{ .x = tag, .y = 1, .z = 0 });
    try m.appendCell(gpa, .triangle, &.{ 0, 1, 2 });
    return SharedMesh.createFromMesh(gpa, &m, null);
}

test "015 FR-012: StepLruCache serves 2nd loop hits, evicts LRU by byte budget, and passes oversized step" {
    const gpa = std.testing.allocator;

    const s0 = try makeSizedShared(gpa, 0);
    defer s0.release();
    const s1 = try makeSizedShared(gpa, 10);
    defer s1.release();
    const s2 = try makeSizedShared(gpa, 20);
    defer s2.release();

    const per_step = s0.approx_bytes;
    try std.testing.expect(per_step > 0);

    // Budget fits exactly 2 steps -> s0, s1 fit; 2nd loop hits without eviction.
    var cache = StepLruCache.init(gpa, per_step * 2);
    defer cache.deinit();

    const k0 = StepCacheKey{ .layer_id = 1, .seq_gen = 0, .local_step = 0 };
    const k1 = StepCacheKey{ .layer_id = 1, .seq_gen = 0, .local_step = 1 };
    const k2 = StepCacheKey{ .layer_id = 1, .seq_gen = 0, .local_step = 2 };

    try cache.put(k0, s0);
    try cache.put(k1, s1);
    try std.testing.expectEqual(@as(usize, 2), cache.entryCount());
    try std.testing.expectEqual(@as(u64, 0), cache.eviction_count);

    // Touch k0 so k1 becomes LRU.
    const h0 = cache.getRetained(k0) orelse return error.TestUnexpectedResult;
    defer h0.release();
    try std.testing.expectEqual(s0, h0);
    try std.testing.expectEqual(@as(u64, 1), cache.hit_count);

    // Hold a retained handle to k1 before evicting it via k2.
    const h1_before_evict = cache.getRetained(k1) orelse return error.TestUnexpectedResult;
    defer h1_before_evict.release();
    // Touch k0 again so k1 is LRU tail again.
    const h0b = cache.getRetained(k0) orelse return error.TestUnexpectedResult;
    h0b.release();

    try cache.put(k2, s2);
    try std.testing.expectEqual(@as(usize, 2), cache.entryCount());
    try std.testing.expectEqual(@as(u64, 1), cache.eviction_count);
    try std.testing.expect(cache.getRetained(k1) == null);
    try std.testing.expect(h1_before_evict.ref_count.load(.acquire) >= 2); // still alive!

    // latestForLayerRetained returns MRU entry k2.
    const latest = cache.latestForLayerRetained(1, 0) orelse return error.TestUnexpectedResult;
    defer latest.release();
    try std.testing.expectEqual(s2, latest);

    // Evict stale generation removes gen 0 while keeping gen 1.
    const k_new = StepCacheKey{ .layer_id = 1, .seq_gen = 1, .local_step = 0 };
    try cache.put(k_new, s0);
    cache.evictStaleGen(1, 1);
    try std.testing.expectEqual(@as(usize, 1), cache.entryCount());
    const kept = cache.getRetained(k_new) orelse return error.TestUnexpectedResult;
    kept.release();

    // Oversized single step clears cache without inserting itself.
    const rc_before_tiny = s0.ref_count.load(.acquire);
    var tiny = StepLruCache.init(gpa, per_step - 1);
    defer tiny.deinit();
    try tiny.put(k0, s0);
    try std.testing.expectEqual(@as(usize, 0), tiny.entryCount());
    try std.testing.expectEqual(@as(usize, 0), tiny.used_bytes);
    try std.testing.expectEqual(rc_before_tiny, s0.ref_count.load(.acquire)); // caller ref untouched
}

test "015 FR-012: MeshScratchPool reuses capacity and respects byte cap" {
    const gpa = std.testing.allocator;
    var pool = MeshScratchPool.init(gpa, 1024);
    defer pool.deinit();

    const a = try pool.acquire(16);
    const a_ptr = a.ptr;
    pool.recycle(a);

    const b = try pool.acquire(8);
    try std.testing.expectEqual(a_ptr, b.ptr);
    pool.recycle(b.ptr[0..16]);

    // Over-cap buffer (512 * 4 = 2048 > 1024) is freed instead of retained.
    const big = try pool.acquire(512);
    pool.recycle(big);
    try std.testing.expect(pool.buf == null);
}
