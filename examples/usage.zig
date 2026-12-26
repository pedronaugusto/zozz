//! zozz usage: a skeleton of two joints and a clip that walks it, built,
//! sampled and placed. The block below is README.md's, whole;
//! examples/frame.zig loads the same two from files and goes on to blending
//! and skinning.

// --- README:usage ---
const std = @import("std");
const zozz = @import("zozz");

pub fn main(init: std.process.Init) !void {
    var failure: zozz.Failure = .{};
    var raw_skeleton = try zozz.RawSkeleton.init(&failure);
    defer raw_skeleton.deinit();
    const root = try raw_skeleton.addJoint(null, "root", zozz.transform_identity, &failure);
    _ = try raw_skeleton.addJoint(root, "head", zozz.transform_identity, &failure);
    var skeleton = try raw_skeleton.build(&failure);
    defer skeleton.deinit();

    // Two seconds: the root moves 4 along x, the head stays 1 above it.
    var raw_clip = try zozz.RawAnimation.init(2, 2.0, "walk", &failure);
    defer raw_clip.deinit();
    try raw_clip.pushTranslation(0, 0.0, .{ 0, 0, 0 }, &failure);
    try raw_clip.pushTranslation(0, 2.0, .{ 4, 0, 0 }, &failure);
    try raw_clip.pushTranslation(1, 0.0, .{ 0, 1, 0 }, &failure);
    var clip = try raw_clip.build(0, &failure);
    defer clip.deinit();
    var context = try zozz.SamplingContext.initForSkeleton(skeleton, &failure);
    defer context.deinit();

    var pose: [1]zozz.SoaTransform = undefined; // four joints to a block
    var models: [2]zozz.Mat4 align(16) = undefined;
    try (zozz.SamplingJob{ .animation = clip, .context = context, .ratio = clip.ratioAt(0.5, .loop), .out = &pose }).run(&failure);
    try (zozz.LocalToModelJob{ .skeleton = skeleton, .locals = &pose, .root = null, .out = &models }).run(&failure);
    var stdout = std.Io.File.stdout().writer(init.io, &.{});
    const head = models[1].m[12..14]; // the matrix's last column
    try stdout.interface.print("half a second in, the head is at x {d:.2}, y {d:.2}\n", .{ head[0], head[1] });
}
// --- README:usage ---
