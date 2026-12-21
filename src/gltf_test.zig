//! zozz_gltf over documents written here as JSON, and the two-joint file in
//! tests/data.

const std = @import("std");
const shakedown = @import("shakedown");
const zcgltf = @import("zcgltf");
const zozz = @import("zozz");
const gltf = @import("gltf.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;

/// An accessor's data, in a buffer and a view of its own.
const Accessor = struct {
    type: []const u8 = "SCALAR",
    component: u32 = 5126,
    normalized: bool = false,
    count: usize,
    bytes: []const u8,

    fn floats(kind: []const u8, comptime width: usize, values: []const f32) Accessor {
        return .{ .type = kind, .count = values.len / width, .bytes = std.mem.sliceAsBytes(values) };
    }
};

const Parts = struct {
    scenes: ?[]const u8 = "[{\"nodes\":[0]}]",
    nodes: []const u8,
    skins: ?[]const u8 = null,
    animations: ?[]const u8 = null,
    accessors: []const Accessor = &.{},
};

/// The document `parts` describe, as JSON.
fn json(arena: Allocator, parts: Parts) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.print("{{\"asset\":{{\"version\":\"2.0\"}},\"nodes\":{s}", .{parts.nodes});
    if (parts.scenes) |scenes| try w.print(",\"scene\":0,\"scenes\":{s}", .{scenes});
    if (parts.skins) |skins| try w.print(",\"skins\":{s}", .{skins});
    if (parts.animations) |animations| try w.print(",\"animations\":{s}", .{animations});
    if (parts.accessors.len > 0) {
        try w.writeAll(",\"accessors\":[");
        for (parts.accessors, 0..) |a, i| try w.print("{s}{{\"bufferView\":{d},\"componentType\":{d},\"normalized\":{},\"count\":{d},\"type\":\"{s}\"}}", .{ if (i > 0) "," else "", i, a.component, a.normalized, a.count, a.type });
        try w.writeAll("],\"bufferViews\":[");
        for (parts.accessors, 0..) |a, i| try w.print("{s}{{\"buffer\":{d},\"byteLength\":{d}}}", .{ if (i > 0) "," else "", i, a.bytes.len });
        try w.writeAll("],\"buffers\":[");
        for (parts.accessors, 0..) |a, i| try w.print("{s}{{\"byteLength\":{d},\"uri\":\"data:application/octet-stream;base64,{b64}\"}}", .{ if (i > 0) "," else "", a.bytes.len, a.bytes });
        try w.writeAll("]");
    }
    try w.writeAll("}");
    return out.toOwnedSlice();
}

/// A parsed document with its importer.
const Read = struct {
    arena: std.heap.ArenaAllocator,
    document: zcgltf.Document,
    importer: gltf.Importer,

    fn init(read: *Read, parts: Parts, failure: *gltf.Failure) !void {
        read.arena = .init(testing.allocator);
        errdefer read.arena.deinit();
        read.document = try parsed(try json(read.arena.allocator(), parts), failure);
        errdefer read.document.deinit();
        read.importer = try .init(testing.allocator, read.document.data, failure);
    }

    fn deinit(read: *Read) void {
        read.importer.deinit();
        read.document.deinit();
        read.arena.deinit();
    }

    /// The skeleton, built, and animation 0 on it.
    fn clip(read: *Read, options: gltf.AnimationOptions, failure: *gltf.Failure) !zozz.RawAnimation {
        var raw = try read.importer.skeleton(failure);
        defer raw.deinit();
        var skeleton = try raw.build(&failure.zozz);
        defer skeleton.deinit();
        return read.importer.animation(skeleton, 0, options, failure);
    }
};

fn parsed(text: []const u8, failure: *gltf.Failure) !zcgltf.Document {
    const options = std.mem.zeroes(zcgltf.Options);
    const document = try zcgltf.parse(&options, .init(text), &failure.document);
    errdefer document.deinit();
    try zcgltf.loadBuffers(&options, document.data, null, &failure.document);
    return document;
}

/// One node "a", driven by one channel whose times are accessor 0 and values
/// accessor 1.
fn oneChannel(comptime path: []const u8, comptime interpolation: []const u8, accessors: []const Accessor) Parts {
    return .{
        .nodes = "[{\"name\":\"a\"}]",
        .animations = "[{\"name\":\"clip\",\"channels\":[{\"sampler\":0,\"target\":{\"node\":0,\"path\":\"" ++ path ++ "\"}}],\"samplers\":[{\"input\":0,\"output\":1,\"interpolation\":\"" ++ interpolation ++ "\"}]}]",
        .accessors = accessors,
    };
}

fn expectClose(expected: anytype, actual: @TypeOf(expected)) !void {
    for (expected, actual) |e, a| try testing.expectApproxEqAbs(e, a, 1e-5);
}

test "a file's skeleton and animation" {
    var failure: gltf.Failure = .{};
    const options = std.mem.zeroes(zcgltf.Options);
    const path = "tests/data/two_joint.gltf";
    const document = try zcgltf.parseFile(&options, path, &failure.document);
    defer document.deinit();
    try zcgltf.loadBuffers(&options, document.data, path, &failure.document);
    var importer: gltf.Importer = try .init(testing.allocator, document.data, &failure);
    defer importer.deinit();

    var raw = try importer.skeleton(&failure);
    defer raw.deinit();
    try testing.expectEqual(@as(u32, 2), raw.numJoints());
    try testing.expectEqualStrings("root", raw.jointName(0).?);
    try testing.expectEqualStrings("child", raw.jointName(1).?);
    try testing.expectEqual(@as(?u32, null), raw.jointParent(0));
    try testing.expectEqual(@as(?u32, 0), raw.jointParent(1));
    try testing.expectEqual([3]f32{ 0, 1, 0 }, (try raw.jointRest(1, &failure.zozz)).translation);

    var skeleton = try raw.build(&failure.zozz);
    defer skeleton.deinit();
    try testing.expectEqual(@as(usize, 1), importer.animationNames().len);
    try testing.expectEqualStrings("clip", importer.animationNames()[0]);
    var clip = try importer.animation(skeleton, 0, .{}, &failure);
    defer clip.deinit();
    try testing.expectEqualStrings("clip", clip.name());
    try testing.expectEqual(@as(u32, 2), clip.numTracks());
    try testing.expectEqual(@as(f32, 1.0), clip.duration());
    // A joint nothing drives holds its rest value, one key a property.
    try testing.expectEqual(@as(u32, 1), clip.numRotations(0));
    try testing.expectEqual([3]f32{ 0, 1, 0 }, (try clip.sampleTrack(1, 0.5, &failure.zozz)).translation);
    try testing.expectEqual(@as(u32, 2), clip.numRotations(1));
    try expectClose([4]f32{ 0, 0, 0, 1 }, (try clip.sampleTrack(1, 0, &failure.zozz)).rotation);
    try expectClose([4]f32{ 0, 0, 0.70710678, 0.70710678 }, (try clip.sampleTrack(1, 1, &failure.zozz)).rotation);
}

test "nodes and animations with no name, or one taken, are given their own" {
    var failure: gltf.Failure = .{};
    var read: Read = undefined;
    try read.init(.{
        .nodes = "[{\"name\":\"a\",\"children\":[1,2,3,4]},{},{\"name\":\"a\"},{\"name\":\"\\u0061\"},{\"name\":\"q\\\"q\"}]",
        .animations = "[{\"channels\":[],\"samplers\":[]},{\"name\":\"animation_0\",\"channels\":[],\"samplers\":[]}]",
    }, &failure);
    defer read.deinit();
    for ([_][]const u8{ "a", "node_1", "a_2", "a_3", "q\"q" }, read.importer.nodeNames()) |expected, name| try testing.expectEqualStrings(expected, name);
    for ([_][]const u8{ "animation_0", "animation_0_1" }, read.importer.animationNames()) |expected, name| try testing.expectEqualStrings(expected, name);
}

test "a skeleton is the skins' joints from their root, in document order" {
    const nodes =
        \\[{"name":"camera"},
        \\ {"name":"armature","children":[2]},
        \\ {"name":"hips","children":[3,4]},
        \\ {"name":"left"},
        \\ {"name":"right"}]
    ;
    const scenes = "[{\"nodes\":[1,0]}]";
    const cases = [_]struct { skins: ?[]const u8, joints: []const []const u8 }{
        // No skin: the whole scene, the camera first by its index.
        .{ .skins = null, .joints = &.{ "camera", "armature", "hips", "left", "right" } },
        // A skin that names no root: from the top of its joints' tree.
        .{ .skins = "[{\"joints\":[3]}]", .joints = &.{ "armature", "hips", "left", "right" } },
        .{ .skins = "[{\"joints\":[2,3,4],\"skeleton\":2}]", .joints = &.{ "hips", "left", "right" } },
        // Two skins, one's root below the other's: each joint once.
        .{ .skins = "[{\"joints\":[4],\"skeleton\":4},{\"joints\":[2],\"skeleton\":2}]", .joints = &.{ "hips", "left", "right" } },
    };
    for (cases) |case| {
        var failure: gltf.Failure = .{};
        var read: Read = undefined;
        try read.init(.{ .scenes = scenes, .nodes = nodes, .skins = case.skins }, &failure);
        defer read.deinit();
        var raw = try read.importer.skeleton(&failure);
        defer raw.deinit();
        try testing.expectEqual(case.joints.len, raw.numJoints());
        for (case.joints, 0..) |expected, joint| try testing.expectEqualStrings(expected, raw.jointName(@intCast(joint)).?);
    }
}

test "a node's matrix is its joint's rest pose, and holds where nothing drives it" {
    var failure: gltf.Failure = .{};
    var read: Read = undefined;
    // Joint "b": a quarter turn about z, scaled by 2, moved to (1, 2, 3).
    var parts = oneChannel("translation", "LINEAR", &.{
        .floats("SCALAR", 1, &.{ 0, 1 }),
        .floats("VEC3", 3, &.{ 0, 0, 0, 4, 0, 0 }),
    });
    parts.nodes = "[{\"name\":\"a\",\"children\":[1]},{\"name\":\"b\",\"matrix\":[0,2,0,0,-2,0,0,0,0,0,2,0,1,2,3,1]}]";
    try read.init(parts, &failure);
    defer read.deinit();
    var raw = try read.importer.skeleton(&failure);
    defer raw.deinit();
    var clip = try read.clip(.{}, &failure);
    defer clip.deinit();
    for ([_]zozz.Transform{ try raw.jointRest(1, &failure.zozz), try clip.sampleTrack(1, 0.5, &failure.zozz) }) |b| {
        try expectClose([3]f32{ 1, 2, 3 }, b.translation);
        try expectClose([4]f32{ 0, 0, 0.70710678, 0.70710678 }, b.rotation);
        try expectClose([3]f32{ 2, 2, 2 }, b.scale);
    }
    try expectClose([3]f32{ 2, 0, 0 }, (try clip.sampleTrack(0, 0.5, &failure.zozz)).translation);
}

test "a step channel holds each key until the next" {
    var failure: gltf.Failure = .{};
    var read: Read = undefined;
    // The second key at 1 repeats a time, and is dropped.
    try read.init(oneChannel("scale", "STEP", &.{
        .floats("SCALAR", 1, &.{ 0, 1, 1, 2 }),
        .floats("VEC3", 3, &.{ 1, 1, 1, 2, 2, 2, 9, 9, 9, 3, 3, 3 }),
    }), &failure);
    defer read.deinit();
    var clip = try read.clip(.{}, &failure);
    defer clip.deinit();
    try testing.expectEqual(@as(u32, 5), clip.numScales(0));
    for ([_]f32{ 0, 0.999, 1, 1.999, 2 }, [_]f32{ 1, 1, 2, 2, 3 }) |time, scale|
        try testing.expectEqual(@as([3]f32, @splat(scale)), (try clip.sampleTrack(0, time, &failure.zozz)).scale);
}

test "a cubic spline is sampled at the rate asked for, first and last key included" {
    var failure: gltf.Failure = .{};
    var read: Read = undefined;
    // From 0 to 1 over 2 s, leaving at slope 2 and arriving at slope 0.
    try read.init(oneChannel("translation", "CUBICSPLINE", &.{
        .floats("SCALAR", 1, &.{ 1, 3 }),
        .floats("VEC3", 3, &.{ 7, 7, 7, 0, 0, 0, 2, 0, 0, 0, 0, 0, 1, 0, 0, 7, 7, 7 }),
    }), &failure);
    defer read.deinit();
    var clip = try read.clip(.{ .sampling_rate = 2 }, &failure);
    defer clip.deinit();
    try testing.expectEqual(@as(f32, 3), clip.duration());
    var buffer: [8]zozz.TranslationKey = undefined;
    const keys = try clip.translations(0, &buffer, &failure.zozz);
    try testing.expectEqual(@as(usize, 5), keys.len);
    for (keys, 0..) |key, i| {
        const t: f32 = @as(f32, @floatFromInt(i)) / 4;
        try testing.expectApproxEqAbs(1 + 2 * t, key.time, 1e-6);
        // Hermite by hand: the start's tangent, 2 over a span of 2, is 4.
        const x = 4 * (t * t * t - 2 * t * t + t) + 3 * t * t - 2 * t * t * t;
        try expectClose([3]f32{ x, 0, 0 }, key.value);
    }
}

test "a spline of one key is that key" {
    var failure: gltf.Failure = .{};
    var read: Read = undefined;
    try read.init(oneChannel("translation", "CUBICSPLINE", &.{
        .floats("SCALAR", 1, &.{1}),
        .floats("VEC3", 3, &.{ 7, 7, 7, 4, 5, 6, 7, 7, 7 }),
    }), &failure);
    defer read.deinit();
    var clip = try read.clip(.{}, &failure);
    defer clip.deinit();
    try testing.expectEqual(@as(u32, 1), clip.numTranslations(0));
    try testing.expectEqual([3]f32{ 4, 5, 6 }, (try clip.sampleTrack(0, 0, &failure.zozz)).translation);
}

test "rotations stored as normalized integers" {
    var failure: gltf.Failure = .{};
    var read: Read = undefined;
    const turns = [_]i16{ 0, 0, 0, 32767, 0, 0, 23170, 23170 };
    try read.init(oneChannel("rotation", "LINEAR", &.{
        .floats("SCALAR", 1, &.{ 0, 1 }),
        .{ .type = "VEC4", .component = 5122, .normalized = true, .count = 2, .bytes = std.mem.sliceAsBytes(&turns) },
    }), &failure);
    defer read.deinit();
    var clip = try read.clip(.{}, &failure);
    defer clip.deinit();
    try expectClose([4]f32{ 0, 0, 0.70710678, 0.70710678 }, (try clip.sampleTrack(0, 1, &failure.zozz)).rotation);
}

test "a refusal names its rule and its object" {
    const nan = std.math.nan(f32);
    const three = Accessor.floats("VEC3", 3, &.{ 0, 0, 0, 1, 1, 1 });
    const times = Accessor.floats("SCALAR", 1, &.{ 0, 1 });
    const channel: gltf.Object = .{ .kind = .channel };
    const cases = [_]struct { parts: Parts, options: gltf.AnimationOptions = .{}, rule: gltf.Rule, object: gltf.Object = .none }{
        .{ .parts = .{ .scenes = null, .nodes = "[{}]" }, .rule = .no_scene },
        .{ .parts = .{ .scenes = "[{}]", .nodes = "[{}]" }, .rule = .scene_empty },
        .{ .parts = .{ .nodes = "[{\"matrix\":[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1]}]" }, .rule = .matrix_not_affine, .object = .{ .kind = .node } },
        .{ .parts = .{ .nodes = "[{\"rotation\":[0,0,0,0]}]" }, .rule = .rotation_not_normalizable, .object = .{ .kind = .node } },
        .{ .parts = .{ .nodes = "[{}]" }, .rule = .animation_out_of_range },
        .{ .parts = oneChannel("scale", "LINEAR", &.{ times, three }), .options = .{ .sampling_rate = nan }, .rule = .sampling_rate_not_positive },
        .{ .parts = oneChannel("scale", "LINEAR", &.{ .floats("SCALAR", 1, &.{0}), .floats("VEC3", 3, &.{ 1, 1, 1 }) }), .rule = .no_duration, .object = .{ .kind = .animation } },
        .{ .parts = oneChannel("rotation", "LINEAR", &.{ times, three }), .rule = .channel_type, .object = channel },
        .{ .parts = oneChannel("rotation", "LINEAR", &.{ times, .floats("VEC4", 4, &.{ 0, 0, 0, 1, 0, 0, 0, 0 }) }), .rule = .rotation_not_normalizable, .object = channel },
        .{ .parts = oneChannel("scale", "LINEAR", &.{ .floats("SCALAR", 1, &.{ 2, 1 }), three }), .rule = .times_not_increasing, .object = channel },
        .{ .parts = oneChannel("scale", "LINEAR", &.{ .floats("SCALAR", 1, &.{ -1, 1 }), three }), .rule = .times_not_increasing, .object = channel },
        .{ .parts = oneChannel("scale", "LINEAR", &.{ .floats("SCALAR", 1, &.{ 0, nan }), three }), .rule = .times_not_increasing, .object = channel },
        .{ .parts = oneChannel("scale", "LINEAR", &.{ times, three }), .options = .{ .max_keys = 3 }, .rule = .too_many_keys, .object = channel },
        // A spline of two keys an age apart, which 72 bytes state.
        .{ .parts = oneChannel("scale", "CUBICSPLINE", &.{ .floats("SCALAR", 1, &.{ 0, 1e30 }), .floats("VEC3", 3, &@as([18]f32, @splat(1))) }), .options = .{ .max_keys = 1 << 12 }, .rule = .too_many_keys, .object = channel },
    };
    for (cases) |case| {
        var failure: gltf.Failure = .{};
        var read: Read = undefined;
        try read.init(case.parts, &failure);
        defer read.deinit();
        if (read.clip(case.options, &failure)) |clip| {
            var unexpected = clip;
            unexpected.deinit();
            std.debug.print("{t} was not refused\n", .{case.rule});
            return error.TestExpectedError;
        } else |_| {}
        try testing.expectEqualSlices(gltf.Frame, &.{.{ .rule = case.rule, .object = case.object }}, failure.import.frames());
    }
}

test "one property driven twice, and a joint the document does not hold, are refused" {
    var failure: gltf.Failure = .{};
    var read: Read = undefined;
    var parts = oneChannel("scale", "LINEAR", &.{ .floats("SCALAR", 1, &.{ 0, 1 }), .floats("VEC3", 3, &.{ 1, 1, 1, 2, 2, 2 }) });
    parts.animations = "[{\"channels\":[{\"sampler\":0,\"target\":{\"node\":0,\"path\":\"scale\"}},{\"sampler\":0,\"target\":{\"node\":0,\"path\":\"scale\"}}],\"samplers\":[{\"input\":0,\"output\":1}]}]";
    try read.init(parts, &failure);
    defer read.deinit();
    try testing.expectError(error.InvalidGltf, read.clip(.{}, &failure));
    try testing.expectEqualSlices(gltf.Frame, &.{.{ .rule = .channel_repeated, .object = .{ .kind = .channel, .index = 1 } }}, failure.import.frames());

    failure = .{};
    var other: zozz.RawSkeleton = try .init(&failure.zozz);
    defer other.deinit();
    _ = try other.addJoint(null, "a", zozz.transform_identity, &failure.zozz);
    _ = try other.addJoint(0, "stranger", zozz.transform_identity, &failure.zozz);
    var skeleton = try other.build(&failure.zozz);
    defer skeleton.deinit();
    var one: Read = undefined;
    try one.init(oneChannel("scale", "LINEAR", &.{ .floats("SCALAR", 1, &.{ 0, 1 }), .floats("VEC3", 3, &.{ 1, 1, 1, 2, 2, 2 }) }), &failure);
    defer one.deinit();
    try testing.expectError(error.SkeletonMismatch, one.importer.animation(skeleton, 0, .{}, &failure));
    try testing.expectEqualSlices(gltf.Frame, &.{.{ .rule = .joint_not_in_document, .object = .{ .kind = .joint, .index = 1 } }}, failure.import.frames());
}

/// The document the allocation sweep and the property start from: a skin, a
/// matrix, a clip of each interpolation.
const varied: Parts = .{
    .nodes = "[{\"name\":\"a\",\"children\":[1,2]},{\"matrix\":[0,2,0,0,-2,0,0,0,0,0,2,0,1,2,3,1]},{\"name\":\"a\",\"rotation\":[0,1,0,0]}]",
    .skins = "[{\"joints\":[1,2]}]",
    .animations =
    \\[{"channels":[{"sampler":0,"target":{"node":0,"path":"translation"}},
    \\ {"sampler":1,"target":{"node":2,"path":"scale"}},
    \\ {"sampler":2,"target":{"node":2,"path":"rotation"}},
    \\ {"sampler":3,"target":{"node":0,"path":"scale"}}],
    \\ "samplers":[{"input":0,"output":1,"interpolation":"LINEAR"},{"input":0,"output":1,"interpolation":"STEP"},
    \\ {"input":0,"output":2,"interpolation":"LINEAR"},{"input":0,"output":3,"interpolation":"CUBICSPLINE"}]}]
    ,
    .accessors = &.{
        .floats("SCALAR", 1, &.{ 0, 1 }),
        .floats("VEC3", 3, &.{ 1, 1, 1, 2, 2, 2 }),
        .floats("VEC4", 4, &.{ 0, 0, 0, 1, 0, 0, 1, 0 }),
        .floats("VEC3", 3, &@as([18]f32, @splat(1))),
    },
};

fn importAll(gpa: Allocator, data: *zcgltf.Data) !void {
    var failure: gltf.Failure = .{};
    var importer: gltf.Importer = try .init(gpa, data, &failure);
    defer importer.deinit();
    var raw = try importer.skeleton(&failure);
    defer raw.deinit();
    var skeleton = try raw.build(&failure.zozz);
    defer skeleton.deinit();
    for (importer.animationNames(), 0..) |_, index| {
        var clip = try importer.animation(skeleton, index, .{ .max_keys = 1 << 12 }, &failure);
        defer clip.deinit();
        var built = try clip.build(0, &failure.zozz);
        built.deinit();
    }
}

test "every refused allocation is OutOfMemory, and nothing leaks" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var failure: gltf.Failure = .{};
    const document = try parsed(try json(arena.allocator(), varied), &failure);
    defer document.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, importAll, .{document.data});
}

test "a document's bytes import or are refused" {
    const Context = struct {
        seeds: []const []const u8,

        fn property(ctx: *const @This(), case: *shakedown.Case) !void {
            const buffer = try case.gpa.alloc(u8, ctx.seeds[0].len + 8);
            const text = shakedown.gen.mutated(case.source, buffer, ctx.seeds);
            var failure: gltf.Failure = .{};
            const document = parsed(text, &failure) catch return;
            defer document.deinit();
            importAll(case.gpa, document.data) catch return;
        }
    };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const log = zozz.logLevel();
    zozz.setLogLevel(.silent);
    defer zozz.setLogLevel(log);
    const seed = try json(arena.allocator(), varied);
    const ctx: Context = .{ .seeds = &.{seed} };
    try shakedown.check(testing.allocator, &ctx, Context.property, .{ .cases = 2048 });
}
