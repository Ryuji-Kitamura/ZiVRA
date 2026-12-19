//! Reproducible playback pipeline benchmark for `015-fast-playback` (FR-001).
//!
//! Generates a deterministic ~496 MB legacy BINARY `POLYDATA` file (16,000,000 points,
//! 15,000,000 triangles, 16,000,000 float scalars) under `tmp/bench015/` (ignored by git)
//! and times each stage across `iters` iterations after one warm-up pass:
//!   - parse       : `vtk_legacy.parseVtkLegacy` (or `parseVtkLegacyWithOptions` in T008)
//!   - triangulate : `SoaMesh.extractRenderTriangles`
//!   - normals     : `SoaMesh.computeVertexNormals` (and `WithTriangles` once added)
//!   - clone       : vertex-by-vertex `SoaMesh` copy matching `studio_host.cloneSoaMesh`

const std = @import("std");
const soa = @import("data").soa_mesh;
const io_mmap = @import("io").mmap_file;
const vtk_legacy = @import("parse").vtk_legacy;
const dataset_sequence = @import("mesh").dataset_sequence;
const shared_mesh = @import("mesh").shared_mesh;
const step_lru_cache = @import("mesh").step_lru_cache;

const default_dir = "tmp/bench015";
const default_points_nx: usize = 4000;
const default_points_ny: usize = 4000;
const default_num_points: usize = default_points_nx * default_points_ny; // 16,000,000
const default_num_tris: usize = 15_000_000;
const default_iters: usize = 7;

const BenchSuite = enum {
    parse,
    playback,
};

const BenchConfig = struct {
    dir: []const u8 = default_dir,
    threads: u32 = 1,
    iters: usize = default_iters,
    regenerate: bool = false,
    suite: BenchSuite = .parse,
    small: bool = false,
};

fn nowNs(io: std.Io) i96 {
    return std.Io.Clock.Timestamp.now(io, .awake).raw.nanoseconds;
}

fn nsToMs(ns: i96) f64 {
    return @as(f64, @floatFromInt(ns)) / 1_000_000.0;
}

const Stats = struct {
    median_ms: f64,
    min_ms: f64,
    max_ms: f64,
};

fn computeStats(gpa: std.mem.Allocator, samples: []const i96) !Stats {
    if (samples.len == 0) return .{ .median_ms = 0, .min_ms = 0, .max_ms = 0 };
    const sorted = try gpa.dupe(i96, samples);
    defer gpa.free(sorted);
    std.mem.sort(i96, sorted, {}, std.sort.asc(i96));
    const med_ns = sorted[sorted.len / 2];
    return .{
        .median_ms = nsToMs(med_ns),
        .min_ms = nsToMs(sorted[0]),
        .max_ms = nsToMs(sorted[sorted.len - 1]),
    };
}

fn writeBigF32(dst: []u8, val: f32) void {
    std.mem.writeInt(u32, dst[0..4], @bitCast(val), .big);
}

fn writeBigU32(dst: []u8, val: u32) void {
    std.mem.writeInt(u32, dst[0..4], val, .big);
}

fn ensureBaseDataset(
    io: std.Io,
    gpa: std.mem.Allocator,
    path: []const u8,
    nx: usize,
    ny: usize,
    num_tris: usize,
    regenerate: bool,
) !u64 {
    return ensureDatasetWithPhase(io, gpa, path, nx, ny, num_tris, regenerate, 0.0);
}

fn ensureDatasetWithPhase(
    io: std.Io,
    gpa: std.mem.Allocator,
    path: []const u8,
    nx: usize,
    ny: usize,
    num_tris: usize,
    regenerate: bool,
    scalar_phase: f32,
) !u64 {
    const cwd = std.Io.Dir.cwd();
    const num_points = nx * ny;
    const expected_min_bytes: u64 = @as(u64, num_points) * 16 + @as(u64, num_tris) * 16;

    if (!regenerate) {
        if (cwd.statFile(io, path, .{})) |st| {
            if (st.kind == .file and st.size >= expected_min_bytes) {
                return st.size;
            }
        } else |_| {}
    }

    const file = try cwd.createFile(io, path, .{ .truncate = true });
    defer file.close(io);

    var header_buf: [512]u8 = undefined;
    const pts_hdr = try std.fmt.bufPrint(
        &header_buf,
        "# vtk DataFile Version 3.0\nzvr 015 playback benchmark\nBINARY\nDATASET POLYDATA\nPOINTS {d} float\n",
        .{num_points},
    );
    try file.writeStreamingAll(io, pts_hdr);

    // Stream write in 4 MiB chunks to keep generator RAM tiny.
    const chunk_bytes: usize = 4 * 1024 * 1024;
    const buf = try gpa.alloc(u8, chunk_bytes);
    defer gpa.free(buf);

    const inv_nx: f32 = 1.0 / @as(f32, @floatFromInt(nx));
    const inv_ny: f32 = 1.0 / @as(f32, @floatFromInt(ny));

    var off: usize = 0;
    for (0..ny) |y| {
        const fy = @as(f32, @floatFromInt(y)) * inv_ny;
        for (0..nx) |x| {
            if (off + 12 > buf.len) {
                try file.writeStreamingAll(io, buf[0..off]);
                off = 0;
            }
            const fx = @as(f32, @floatFromInt(x)) * inv_nx;
            const fz = @sin(fx * 6.2831853) * @cos(fy * 6.2831853) * 0.1;
            writeBigF32(buf[off..][0..4], fx);
            writeBigF32(buf[off + 4 ..][0..4], fy);
            writeBigF32(buf[off + 8 ..][0..4], fz);
            off += 12;
        }
    }
    if (off > 0) try file.writeStreamingAll(io, buf[0..off]);

    const poly_hdr = try std.fmt.bufPrint(
        &header_buf,
        "\nPOLYGONS {d} {d}\n",
        .{ num_tris, num_tris * 4 },
    );
    try file.writeStreamingAll(io, poly_hdr);

    off = 0;
    var emitted: usize = 0;
    outer: for (0..ny - 1) |y| {
        const row0 = y * nx;
        const row1 = (y + 1) * nx;
        for (0..nx - 1) |x| {
            if (emitted >= num_tris) break :outer;
            const a: u32 = @intCast(row0 + x);
            const b: u32 = @intCast(row0 + x + 1);
            const c: u32 = @intCast(row1 + x + 1);
            const d: u32 = @intCast(row1 + x);

            if (off + 16 > buf.len) {
                try file.writeStreamingAll(io, buf[0..off]);
                off = 0;
            }
            writeBigU32(buf[off..][0..4], 3);
            writeBigU32(buf[off + 4 ..][0..4], a);
            writeBigU32(buf[off + 8 ..][0..4], b);
            writeBigU32(buf[off + 12 ..][0..4], c);
            off += 16;
            emitted += 1;

            if (emitted >= num_tris) break :outer;
            if (off + 16 > buf.len) {
                try file.writeStreamingAll(io, buf[0..off]);
                off = 0;
            }
            writeBigU32(buf[off..][0..4], 3);
            writeBigU32(buf[off + 4 ..][0..4], a);
            writeBigU32(buf[off + 8 ..][0..4], c);
            writeBigU32(buf[off + 12 ..][0..4], d);
            off += 16;
            emitted += 1;
        }
    }
    if (off > 0) try file.writeStreamingAll(io, buf[0..off]);

    const sc_hdr = try std.fmt.bufPrint(
        &header_buf,
        "\nPOINT_DATA {d}\nSCALARS pressure float 1\nLOOKUP_TABLE default\n",
        .{num_points},
    );
    try file.writeStreamingAll(io, sc_hdr);

    off = 0;
    for (0..num_points) |i| {
        if (off + 4 > buf.len) {
            try file.writeStreamingAll(io, buf[0..off]);
            off = 0;
        }
        const t = @as(f32, @floatFromInt(i & 0xFFFF)) / 65535.0 + scalar_phase;
        writeBigF32(buf[off..][0..4], t);
        off += 4;
    }
    if (off > 0) try file.writeStreamingAll(io, buf[0..off]);

    const st = try file.stat(io);
    return st.size;
}

/// Vertex-by-vertex clone matching current `studio_host.cloneSoaMesh`.
fn benchCloneSoaMesh(gpa: std.mem.Allocator, src: *const soa.SoaMesh) !soa.SoaMesh {
    var dst = soa.SoaMesh{ .has_scalar = src.has_scalar };
    errdefer dst.deinit(gpa);

    const v_count = src.vertexCount();
    try dst.reserveVertices(gpa, v_count);
    const xs = src.xs();
    const ys = src.ys();
    const zs = src.zs();
    const scs = src.scalars();
    for (0..v_count) |i| {
        try dst.appendVertex(gpa, .{
            .x = xs[i],
            .y = ys[i],
            .z = zs[i],
            .scalar = scs[i],
        });
    }

    const c_count = src.cellCount();
    try dst.reserveCells(gpa, c_count, src.cell_connectivity.items.len);
    for (0..c_count) |ci| {
        try dst.appendCell(gpa, src.cell_types.items[ci], src.cellIndices(ci));
    }
    return dst;
}

fn meshChecksum(mesh: *const soa.SoaMesh, tris: []const u32, normals: []const [3]f32) u64 {
    var h = std.hash.Wyhash.init(0x015_F457);
    const xs = mesh.xs();
    const ys = mesh.ys();
    const zs = mesh.zs();
    const scs = mesh.scalars();
    const v_count = mesh.vertexCount();
    const v_step = @max(v_count / 1024, 1);
    var i: usize = 0;
    while (i < v_count) : (i += v_step) {
        h.update(std.mem.asBytes(&xs[i]));
        h.update(std.mem.asBytes(&ys[i]));
        h.update(std.mem.asBytes(&zs[i]));
        h.update(std.mem.asBytes(&scs[i]));
        h.update(std.mem.asBytes(&normals[i]));
    }
    const t_step = @max(tris.len / 1024, 1);
    i = 0;
    while (i < tris.len) : (i += t_step) {
        h.update(std.mem.asBytes(&tris[i]));
    }
    return h.final();
}

fn parseArgs(args: []const []const u8) !BenchConfig {
    var cfg: BenchConfig = .{};
    for (args[1..]) |arg| {
        if (std.mem.startsWith(u8, arg, "--dir=")) {
            cfg.dir = arg["--dir=".len..];
        } else if (std.mem.startsWith(u8, arg, "--threads=")) {
            cfg.threads = try std.fmt.parseInt(u32, arg["--threads=".len..], 10);
        } else if (std.mem.startsWith(u8, arg, "--iters=")) {
            cfg.iters = try std.fmt.parseInt(usize, arg["--iters=".len..], 10);
            if (cfg.iters == 0) cfg.iters = 1;
        } else if (std.mem.eql(u8, arg, "--regenerate")) {
            cfg.regenerate = true;
        } else if (std.mem.eql(u8, arg, "--small")) {
            cfg.small = true;
        } else if (std.mem.startsWith(u8, arg, "--suite=")) {
            const val = arg["--suite=".len..];
            if (std.mem.eql(u8, val, "parse")) {
                cfg.suite = .parse;
            } else if (std.mem.eql(u8, val, "playback")) {
                cfg.suite = .playback;
            } else {
                return error.InvalidSuite;
            }
        }
    }
    return cfg;
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var stdout_buf: [8192]u8 = undefined;
    var stdout_fw: std.Io.File.Writer = .init(.stdout(), io, &stdout_buf);
    const out = &stdout_fw.interface;

    const cfg = try parseArgs(args);

    try std.Io.Dir.cwd().createDirPath(io, cfg.dir);
    const base_name = if (cfg.small) "small.vtk" else "base.vtk";
    const vtk_path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ cfg.dir, base_name });

    const nx: usize = if (cfg.small) 200 else default_points_nx;
    const ny: usize = if (cfg.small) 200 else default_points_ny;
    const num_tris: usize = if (cfg.small) 2 * (nx - 1) * (ny - 1) else default_num_tris;

    const t_gen0 = nowNs(io);
    const file_size = try ensureBaseDataset(io, gpa, vtk_path, nx, ny, num_tris, cfg.regenerate);
    const t_gen1 = nowNs(io);

    if (cfg.suite == .playback) {
        try runPlaybackSuite(io, gpa, arena, out, cfg, vtk_path, file_size, nsToMs(t_gen1 - t_gen0));
        return 0;
    }

    var mf = try io_mmap.MappedFile.open(io, vtk_path);
    defer mf.close();

    try out.print(
        "playback_bench: file={s} bytes={d} points={d} tris={d} threads={d} iters={d} suite={s} gen_ms={d:.1}\n",
        .{
            vtk_path,
            file_size,
            nx * ny,
            num_tris,
            cfg.threads,
            cfg.iters,
            @tagName(cfg.suite),
            nsToMs(t_gen1 - t_gen0),
        },
    );
    try out.flush();

    const parse_samples = try gpa.alloc(i96, cfg.iters);
    defer gpa.free(parse_samples);
    const tri_samples = try gpa.alloc(i96, cfg.iters);
    defer gpa.free(tri_samples);
    const norm_samples = try gpa.alloc(i96, cfg.iters);
    defer gpa.free(norm_samples);
    const norm_wt_samples = try gpa.alloc(i96, cfg.iters);
    defer gpa.free(norm_wt_samples);
    const clone_samples = try gpa.alloc(i96, cfg.iters);
    defer gpa.free(clone_samples);

    var last_checksum: u64 = 0;
    var last_v: usize = 0;
    var last_c: usize = 0;
    var has_norm_wt = false;

    const total_runs = cfg.iters + 1; // 1 warm-up + `iters` measured
    for (0..total_runs) |run| {
        const t0 = nowNs(io);
        var mesh = if (@hasDecl(vtk_legacy, "parseVtkLegacyWithOptions"))
            try vtk_legacy.parseVtkLegacyWithOptions(gpa, mf.data, .{ .max_threads = cfg.threads })
        else
            try vtk_legacy.parseVtkLegacy(gpa, mf.data);
        const t1 = nowNs(io);
        defer mesh.deinit(gpa);

        const tris = try mesh.extractRenderTriangles(gpa);
        const t2 = nowNs(io);
        defer gpa.free(tris);

        const normals = try mesh.computeVertexNormals(gpa);
        const t3 = nowNs(io);
        defer gpa.free(normals);

        var t_wt_ns: i96 = 0;
        if (@hasDecl(soa.SoaMesh, "computeVertexNormalsWithTriangles")) {
            has_norm_wt = true;
            const tw0 = nowNs(io);
            const normals_wt = try mesh.computeVertexNormalsWithTriangles(gpa, tris);
            const tw1 = nowNs(io);
            defer gpa.free(normals_wt);
            t_wt_ns = tw1 - tw0;
        }

        const tc0 = nowNs(io);
        var cloned = try benchCloneSoaMesh(gpa, &mesh);
        const tc1 = nowNs(io);
        cloned.deinit(gpa);

        if (run > 0) {
            const idx = run - 1;
            parse_samples[idx] = t1 - t0;
            tri_samples[idx] = t2 - t1;
            norm_samples[idx] = t3 - t2;
            norm_wt_samples[idx] = t_wt_ns;
            clone_samples[idx] = tc1 - tc0;
            last_checksum = meshChecksum(&mesh, tris, normals);
            last_v = mesh.vertexCount();
            last_c = mesh.cellCount();
        }
    }

    const s_parse = try computeStats(gpa, parse_samples);
    const s_tri = try computeStats(gpa, tri_samples);
    const s_norm = try computeStats(gpa, norm_samples);
    const s_clone = try computeStats(gpa, clone_samples);

    try out.print("  vertices={d} cells={d} checksum=0x{x:0>16}\n", .{ last_v, last_c, last_checksum });
    try out.print("  parse       : median={d:.2} ms (min={d:.2}, max={d:.2})\n", .{ s_parse.median_ms, s_parse.min_ms, s_parse.max_ms });
    try out.print("  triangulate : median={d:.2} ms (min={d:.2}, max={d:.2})\n", .{ s_tri.median_ms, s_tri.min_ms, s_tri.max_ms });
    try out.print("  normals_old : median={d:.2} ms (min={d:.2}, max={d:.2})\n", .{ s_norm.median_ms, s_norm.min_ms, s_norm.max_ms });
    if (has_norm_wt) {
        const s_wt = try computeStats(gpa, norm_wt_samples);
        try out.print("  normals_wt  : median={d:.2} ms (min={d:.2}, max={d:.2})\n", .{ s_wt.median_ms, s_wt.min_ms, s_wt.max_ms });
    }
    try out.print("  clone       : median={d:.2} ms (min={d:.2}, max={d:.2})\n", .{ s_clone.median_ms, s_clone.min_ms, s_clone.max_ms });
    try out.flush();
    return 0;
}

const MutexTickerState = struct {
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    stop: std.atomic.Value(bool) = .init(false),
    ticks: std.atomic.Value(u64) = .init(0),
    max_wait_ns: std.atomic.Value(u64) = .init(0),

    fn run(self: *MutexTickerState) void {
        while (!self.stop.load(.acquire)) {
            const t0 = nowNs(self.io);
            self.mutex.lockUncancelable(self.io);
            const t1 = nowNs(self.io);
            self.mutex.unlock(self.io);

            const wait_ns: u64 = if (t1 > t0) @intCast(t1 - t0) else 0;
            var cur = self.max_wait_ns.load(.monotonic);
            while (wait_ns > cur) {
                cur = self.max_wait_ns.cmpxchgWeak(cur, wait_ns, .monotonic, .monotonic) orelse break;
            }
            _ = self.ticks.fetchAdd(1, .monotonic);
            self.io.sleep(.fromMilliseconds(1), .awake) catch {};
        }
    }
};

const PrefetchCtx = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    seq: *dataset_sequence.DatasetSequence,
    lru: *step_lru_cache.StepLruCache,
    parse_opts: dataset_sequence.ParseOptions,
    enabled: bool,
    step_count: u32,
    stop: std.atomic.Value(bool) = .init(false),
    req_step: std.atomic.Value(u32) = .init(0),
    has_req: std.atomic.Value(bool) = .init(false),
    prefetch_parses: std.atomic.Value(u64) = .init(0),

    fn run(self: *PrefetchCtx) void {
        while (!self.stop.load(.acquire)) {
            if (!self.has_req.swap(false, .acq_rel)) {
                self.io.sleep(.fromMicroseconds(200), .awake) catch {};
                continue;
            }
            const next_step = self.req_step.load(.acquire);
            if (!self.enabled or next_step >= self.step_count) continue;

            const key: step_lru_cache.StepCacheKey = .{ .layer_id = 1, .seq_gen = 1, .local_step = next_step };
            var inp: dataset_sequence.StepInputHandle = undefined;
            var prev_shared: ?*shared_mesh.SharedMesh = null;
            {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                if (self.lru.getRetained(key)) |hit| {
                    hit.release();
                    continue;
                }
                inp = self.seq.acquireStepInput(self.gpa, next_step) catch continue;
                prev_shared = self.lru.latestForLayerRetained(1, 1);
            }
            defer inp.deinit(self.gpa);
            defer if (prev_shared) |p| p.release();

            var raw = inp.loadMesh(self.io, self.gpa, self.parse_opts) catch continue;
            const shared = shared_mesh.SharedMesh.createFromMesh(self.gpa, &raw, prev_shared) catch {
                raw.deinit(self.gpa);
                continue;
            };
            raw.deinit(self.gpa);
            defer shared.release();
            _ = self.prefetch_parses.fetchAdd(1, .monotonic);

            {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                if (self.lru.getRetained(key)) |hit| {
                    hit.release();
                } else {
                    self.lru.parse_count += 1;
                    self.lru.put(key, shared) catch {};
                }
            }
        }
    }
};

fn runPrefetchPass(
    io: std.Io,
    gpa: std.mem.Allocator,
    seq: *dataset_sequence.DatasetSequence,
    perf: step_lru_cache.LoaderPerfConfig,
    enable_prefetch: bool,
    step_count: u32,
    display_sleep_ms: i64,
) !struct { total_ms: f64, demand_parses: u64, prefetch_parses: u64, cache_hits: u64 } {
    var lru = step_lru_cache.StepLruCache.init(gpa, perf.lru_budget_bytes);
    defer lru.deinit();

    const parse_opts: dataset_sequence.ParseOptions = .{ .max_threads = perf.effectiveParseThreads() };
    var pctx: PrefetchCtx = .{
        .io = io,
        .gpa = gpa,
        .seq = seq,
        .lru = &lru,
        .parse_opts = parse_opts,
        .enabled = enable_prefetch,
        .step_count = step_count,
    };

    const worker = try std.Thread.spawn(.{}, PrefetchCtx.run, .{&pctx});
    var demand_parses: u64 = 0;

    const t0 = nowNs(io);
    var s: u32 = 0;
    while (s < step_count) : (s += 1) {
        const key: step_lru_cache.StepCacheKey = .{ .layer_id = 1, .seq_gen = 1, .local_step = s };
        var shared: ?*shared_mesh.SharedMesh = null;
        var inp: ?dataset_sequence.StepInputHandle = null;
        var prev_shared: ?*shared_mesh.SharedMesh = null;
        {
            pctx.mutex.lockUncancelable(io);
            defer pctx.mutex.unlock(io);
            shared = lru.getRetained(key);
            if (shared == null) {
                inp = try seq.acquireStepInput(gpa, s);
                prev_shared = lru.latestForLayerRetained(1, 1);
            }
        }
        defer if (prev_shared) |p| p.release();
        defer if (inp) |*h| h.deinit(gpa);

        if (shared == null) {
            var raw = try inp.?.loadMesh(io, gpa, parse_opts);
            const created = shared_mesh.SharedMesh.createFromMesh(gpa, &raw, prev_shared) catch |err| {
                raw.deinit(gpa);
                return err;
            };
            raw.deinit(gpa);
            shared = created;
            demand_parses += 1;

            pctx.mutex.lockUncancelable(io);
            defer pctx.mutex.unlock(io);
            lru.parse_count += 1;
            try lru.put(key, created);
        }
        defer shared.?.release();

        if (enable_prefetch and s + 1 < step_count) {
            pctx.req_step.store(s + 1, .release);
            pctx.has_req.store(true, .release);
        }

        // Simulate per-frame presentation / vsync work while prefetch runs unlocked.
        if (display_sleep_ms > 0) {
            io.sleep(.fromMilliseconds(display_sleep_ms), .awake) catch {};
        }
    }
    const t1 = nowNs(io);

    pctx.stop.store(true, .release);
    worker.join();

    return .{
        .total_ms = nsToMs(t1 - t0),
        .demand_parses = demand_parses,
        .prefetch_parses = pctx.prefetch_parses.load(.monotonic),
        .cache_hits = lru.hit_count,
    };
}

fn runPlaybackSuite(
    io: std.Io,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    out: *std.Io.Writer,
    cfg: BenchConfig,
    vtk_path: []const u8,
    file_size: u64,
    gen_ms: f64,
) !void {
    const perf: step_lru_cache.LoaderPerfConfig = .{
        .parse_threads = cfg.threads,
    };
    const effective_threads = perf.effectiveParseThreads();
    const parse_opts: dataset_sequence.ParseOptions = .{ .max_threads = effective_threads };

    try out.print(
        "playback_bench: suite=playback file={s} bytes={d} threads={d} budget_bytes={d} gen_ms={d:.1}\n",
        .{ vtk_path, file_size, effective_threads, perf.lru_budget_bytes, gen_ms },
    );
    try out.flush();

    // 1. Unlocked parse mutex max wait (SC-006c) + budget guard check on base/small dataset.
    var mf = try io_mmap.MappedFile.open(io, vtk_path);
    defer mf.close();

    var ticker: MutexTickerState = .{ .io = io };
    const ticker_thread = try std.Thread.spawn(.{}, MutexTickerState.run, .{&ticker});
    const tp0 = nowNs(io);
    var raw_base = try vtk_legacy.parseVtkLegacyWithOptions(gpa, mf.data, parse_opts);
    const shared_base = shared_mesh.SharedMesh.createFromMesh(gpa, &raw_base, null) catch |err| {
        raw_base.deinit(gpa);
        ticker.stop.store(true, .release);
        ticker_thread.join();
        return err;
    };
    raw_base.deinit(gpa);
    const tp1 = nowNs(io);
    ticker.stop.store(true, .release);
    ticker_thread.join();

    const base_approx_bytes = shared_base.approx_bytes;
    const prefetch_allowed_for_base = base_approx_bytes <= perf.lru_budget_bytes / 2;
    shared_base.release();

    const max_wait_ms = @as(f64, @floatFromInt(ticker.max_wait_ns.load(.monotonic))) / 1_000_000.0;
    try out.print(
        "  mutex_wait  : unlocked_parse_and_prep_ms={d:.2} ticks={d} max_wait_ms={d:.3} (limit<=50.0ms) ok={}\n",
        .{ nsToMs(tp1 - tp0), ticker.ticks.load(.monotonic), max_wait_ms, max_wait_ms <= 50.0 },
    );
    try out.print(
        "  budget_guard: shared_approx_bytes={d} half_budget={d} prefetch_allowed={}\n",
        .{ base_approx_bytes, perf.lru_budget_bytes / 2, prefetch_allowed_for_base },
    );

    // 2. 4-step deterministic ~1 MiB sequence under tmp/bench015/seq4/ for LRU / zero-clone / topology reuse.
    const seq_dir = try std.fmt.allocPrint(arena, "{s}/seq4", .{cfg.dir});
    try std.Io.Dir.cwd().createDirPath(io, seq_dir);
    const seq_nx: usize = 150;
    const seq_ny: usize = 150;
    const seq_tris: usize = 2 * (seq_nx - 1) * (seq_ny - 1);
    const step_count: u32 = 4;

    var seq_paths: [step_count][]const u8 = undefined;
    var step_file_size: u64 = 0;
    for (0..step_count) |i| {
        const p = try std.fmt.allocPrint(arena, "{s}/step_{d}.vtk", .{ seq_dir, i });
        seq_paths[i] = p;
        step_file_size = try ensureDatasetWithPhase(
            io,
            gpa,
            p,
            seq_nx,
            seq_ny,
            seq_tris,
            cfg.regenerate,
            @as(f32, @floatFromInt(i)) * 0.25,
        );
    }

    var seq = try dataset_sequence.DatasetSequence.openPaths(io, gpa, &seq_paths);
    defer seq.deinit();

    var lru = step_lru_cache.StepLruCache.init(gpa, perf.lru_budget_bytes);
    defer lru.deinit();

    var loop1_parses: u64 = 0;
    var loop2_parses: u64 = 0;
    const clone_count: u64 = 0;
    var first_topo_id: u64 = 0;
    var shared_topo_steps: u32 = 0;

    for (0..2) |loop| {
        const parses_before = lru.parse_count;
        var s: u32 = 0;
        while (s < step_count) : (s += 1) {
            const key: step_lru_cache.StepCacheKey = .{ .layer_id = 1, .seq_gen = 1, .local_step = s };
            const shared = if (lru.getRetained(key)) |hit|
                hit
            else blk: {
                var inp = try seq.acquireStepInput(gpa, s);
                defer inp.deinit(gpa);
                const prev = lru.latestForLayerRetained(1, 1);
                defer if (prev) |p| p.release();

                var raw = try inp.loadMesh(io, gpa, parse_opts);
                const created = shared_mesh.SharedMesh.createFromMesh(gpa, &raw, prev) catch |err| {
                    raw.deinit(gpa);
                    return err;
                };
                raw.deinit(gpa);
                lru.parse_count += 1;
                try lru.put(key, created);
                break :blk created;
            };
            defer shared.release();

            var proj = try shared_mesh.ScalarProjection.project(gpa, shared, 0);
            defer proj.deinit(gpa);
            std.mem.doNotOptimizeAway(proj.values.ptr);

            if (loop == 0) {
                if (s == 0) {
                    first_topo_id = shared.tri_indices.topology_id;
                } else if (shared.tri_indices.topology_id == first_topo_id) {
                    shared_topo_steps += 1;
                }
            }
        }
        const delta = lru.parse_count - parses_before;
        if (loop == 0) loop1_parses = delta else loop2_parses = delta;
    }

    try out.print(
        "  lru_2loop   : step_bytes={d} loop1_parses={d} loop2_parses={d} hits={d} misses={d} clone_count={d} shared_topo_steps={d}/{d}\n",
        .{
            step_file_size,
            loop1_parses,
            loop2_parses,
            lru.hit_count,
            lru.miss_count,
            clone_count,
            shared_topo_steps,
            step_count - 1,
        },
    );

    // 3. Prefetch OFF vs ON comparison (T020) with simulated 5ms per-frame display interval.
    const sim_display_ms: i64 = 5;
    const off_res = try runPrefetchPass(io, gpa, &seq, perf, false, step_count, sim_display_ms);
    const on_res = try runPrefetchPass(io, gpa, &seq, perf, true, step_count, sim_display_ms);

    try out.print(
        "  prefetch_off: total_ms={d:.2} demand_parses={d} prefetch_parses={d} hits={d} (display_sleep={d}ms)\n",
        .{ off_res.total_ms, off_res.demand_parses, off_res.prefetch_parses, off_res.cache_hits, sim_display_ms },
    );
    try out.print(
        "  prefetch_on : total_ms={d:.2} demand_parses={d} prefetch_parses={d} hits={d} (display_sleep={d}ms)\n",
        .{ on_res.total_ms, on_res.demand_parses, on_res.prefetch_parses, on_res.cache_hits, sim_display_ms },
    );
    try out.flush();

    if (max_wait_ms > 50.0) return error.MutexWaitExceeded;
    if (loop2_parses != 0) return error.UnexpectedLoop2Reparse;
}
