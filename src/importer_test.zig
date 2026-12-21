//! Behavioural tests for OzzImporter: a host-implemented ImporterInterface
//! driven through ozz's own interface.

const std = @import("std");
const zozz = @import("zozz.zig");

//=============================================================================
// A host's importer: a two-joint skeleton, built entirely through the public
// zozz.c raw-skeleton/animation API a real host would use.
//=============================================================================

fn hostLoad(user: ?*anyopaque, filename: [*:0]const u8) callconv(.c) c_int {
    _ = user;
    _ = filename;
    return 1;
}

fn hostImportSkeleton(user: ?*anyopaque, types: zozz.ImportNodeType, out: *zozz.c.RawSkeleton) callconv(.c) c_int {
    _ = user;
    _ = types;
    var root_index: i32 = undefined;
    if (zozz.c.zozzRawSkeletonAddJoint(out, -1, "root", &zozz.transform_identity, &root_index) != .ok) {
        return 0;
    }
    var child_index: i32 = undefined;
    if (zozz.c.zozzRawSkeletonAddJoint(out, root_index, "child", &zozz.transform_identity, &child_index) != .ok) {
        return 0;
    }
    return 1;
}

fn hostImportAnimation(
    user: ?*anyopaque,
    animation_name: [*:0]const u8,
    skeleton: ?*const zozz.c.Skeleton,
    sampling_rate: f32,
    out: **zozz.c.RawAnimation,
) callconv(.c) c_int {
    _ = user;
    _ = animation_name;
    _ = sampling_rate;
    const num_tracks = zozz.c.zozzSkeletonNumJoints(skeleton);
    var handle: *zozz.c.RawAnimation = undefined;
    if (zozz.c.zozzRawAnimationCreate(num_tracks, 1.0, "host", &handle) != .ok) return 0;
    out.* = handle;
    return 1;
}

fn hostInterface() zozz.ImporterInterface {
    var interface = std.mem.zeroes(zozz.ImporterInterface);
    interface.load = &hostLoad;
    interface.import_skeleton = &hostImportSkeleton;
    interface.import_animation = &hostImportAnimation;
    return interface;
}

//=============================================================================
// The host-implementable interface — needs -Doptions.
//=============================================================================

test "importer: a host-supplied importer round-trips a two-joint skeleton" {
    var failure: zozz.Failure = .{};
    if (!zozz.options.options) return error.SkipZigTest;

    var interface = hostInterface();
    var importer = try zozz.Importer.init(&interface, &failure);
    defer importer.deinit();
    try importer.load("ignored-by-the-host", &failure);

    var raw_skel = try importer.importSkeleton(std.mem.zeroes(zozz.ImportNodeType), &failure);
    defer raw_skel.deinit();

    try std.testing.expectEqual(@as(u32, 2), raw_skel.numJoints());
    try std.testing.expectEqualStrings("root", raw_skel.jointName(0).?);
    try std.testing.expectEqualStrings("child", raw_skel.jointName(1).?);
    try std.testing.expectEqual(@as(?u32, null), raw_skel.jointParent(0));
    try std.testing.expectEqual(@as(?u32, 0), raw_skel.jointParent(1));

    // Round-trips through a built runtime skeleton and back into an
    // animation import too, exercising the whole host path end to end.
    var skel = try raw_skel.build(&failure);
    defer skel.deinit();
    var raw_anim = try importer.importAnimation("clip", skel, 0.0, &failure);
    defer raw_anim.deinit();
    try std.testing.expectEqual(@as(u32, 2), raw_anim.numTracks());
}

test "importer: a required host callback missing is rejected at Importer.init" {
    var failure: zozz.Failure = .{};
    if (!zozz.options.options) return error.SkipZigTest;
    var interface = std.mem.zeroes(zozz.ImporterInterface);
    try std.testing.expectError(zozz.Error.InvalidArgument, zozz.Importer.init(&interface, &failure));
    try std.testing.expectEqualSlices(zozz.Frame, &.{.{ .call = .importer_create, .result = .invalid_argument }}, failure.frames());
}

test "importer: the host-implementable interface is unsupported without -Doptions" {
    var failure: zozz.Failure = .{};
    if (zozz.options.options) return error.SkipZigTest;
    var interface = std.mem.zeroes(zozz.ImporterInterface);
    try std.testing.expectError(zozz.Error.Unsupported, zozz.Importer.init(&interface, &failure));
    try std.testing.expectEqualSlices(zozz.Frame, &.{.{ .call = .importer_create, .result = .unsupported }}, failure.frames());
}

//=============================================================================
// The CLI driver (OzzImporter::operator()) is not bound: its dependency
// chain needs jsoncpp, which docs/design.md records as deliberately excluded
// from what is taken of upstream. Pinned here so a future change that takes
// jsoncpp and wires the driver up for real has to touch this test.
//=============================================================================

test "importer: the CLI driver is always unsupported (jsoncpp is not taken)" {
    var failure: zozz.Failure = .{};
    const argv = [_][*:0]const u8{"prog"};

    if (zozz.options.options) {
        var interface = hostInterface();
        var importer = try zozz.Importer.init(&interface, &failure);
        defer importer.deinit();
        try std.testing.expectError(zozz.Error.Unsupported, importer.run(&argv, &failure));
        try std.testing.expectEqualSlices(zozz.Frame, &.{.{ .call = .importer_run, .result = .unsupported }}, failure.frames());
        return;
    }
    return error.SkipZigTest;
}
