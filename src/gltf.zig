//! zozz_gltf: a glTF document's skeletons and animations as zozz's raw ones,
//! which the offline builders take. The document is zcgltf's, parsed and its
//! buffers loaded by the caller, who can read its meshes from the same parse.
//!
//! What a joint and a clip are follows ozz's own gltf2ozz: a skeleton is every
//! skin's joints from their root, or the whole scene where it has no skin; a
//! node with no name, or a name an earlier node has, is given one; a clip
//! holds one track per joint, matched by name, and a channel no animation
//! drives holds its node's rest value. docs/design.md lists where it differs.

const std = @import("std");
const aegis = @import("aegis");
const zcgltf = @import("zcgltf");
const zozz = @import("zozz");

const Allocator = std.mem.Allocator;

/// `InvalidGltf` for a document refused for what it holds, `SkeletonMismatch`
/// for a skeleton holding a joint the document does not, and what zcgltf and
/// zozz refuse. `Failure` says which rule and which object.
pub const Error = zozz.Error || zcgltf.Error;

/// What refused, by the layer that did: this module's own rules, zcgltf's
/// validation, or a zozz call.
pub const Failure = struct {
    import: aegis.err.Context(Frame, 4) = .{},
    document: zcgltf.Failure = .{},
    zozz: zozz.Failure = .{},
};

/// One refusal of this module's own.
pub const Frame = struct {
    pub const aegis_public_frame = true;
    rule: Rule,
    object: Object = .none,
};

/// Why an import was refused.
pub const Rule = enum {
    /// The document has no scene.
    no_scene,
    /// The scene has no node.
    scene_empty,
    /// The node's matrix has no translation, rotation and scale.
    matrix_not_affine,
    /// The node's rotation, or the channel's at some key, has no length or is
    /// not finite.
    rotation_not_normalizable,
    /// The document has no animation at the index asked for.
    animation_out_of_range,
    /// `sampling_rate` is not a positive number.
    sampling_rate_not_positive,
    /// The document has no node named as the skeleton's joint; `object` is
    /// the joint.
    joint_not_in_document,
    /// No channel that drives the skeleton has a key past time 0.
    no_duration,
    /// Two channels of one animation drive one property of one node.
    channel_repeated,
    /// The channel's times are not float scalars, or its values not three
    /// components for a translation or scale and four for a rotation.
    channel_type,
    /// The channel's values are not as many as its times call for.
    channel_count,
    /// The channel's data is in no loaded buffer.
    channel_data_missing,
    /// The channel's times go backward, start before 0 or are not finite.
    times_not_increasing,
    /// The clip would hold more keys than `max_keys`.
    too_many_keys,
};

/// The object a rule names: its kind, and its index in the document's array
/// of that kind, the animation's for a channel, the skeleton's for a joint.
pub const Object = struct {
    pub const aegis_public_frame = true;
    kind: Kind = .none,
    /// 0 where `kind` is `none`.
    index: u64 = 0,

    pub const Kind = enum { none, node, animation, channel, joint };
    pub const none: Object = .{};
};

/// How finely a glTF clip is sampled, and how large it may grow.
pub const AnimationOptions = struct {
    /// Keys a second a cubic spline is sampled at; ozz interpolates between
    /// keys linearly. glTF states no frame rate.
    sampling_rate: f32 = 30,
    /// The most keys the clip may hold over all its tracks. A few bytes of
    /// glTF can state a spline hours long, or drive every joint from one long
    /// accessor.
    max_keys: usize = 1 << 22,
};

/// A document read for import. Borrows the document, which must outlive it.
pub const Importer = struct {
    gpa: Allocator,
    data: *const zcgltf.Data,
    /// The names, which live until `deinit`.
    arena: std.heap.ArenaAllocator.State,
    node_names: []const [:0]const u8,
    animation_names: []const [:0]const u8,
    nodes_by_name: std.StringHashMapUnmanaged(usize),

    /// Validates `data` and names its nodes and animations. Its buffers are
    /// loaded first (`zcgltf.loadBuffers`), and a view compressed by an
    /// extension is decoded into its `data`.
    pub fn init(gpa: Allocator, data: *zcgltf.Data, failure: *Failure) Error!Importer {
        try zcgltf.validate(data, &failure.document);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const names = arena.allocator();
        var nodes_by_name: std.StringHashMapUnmanaged(usize) = .empty;
        const node_names = try uniqueNames(names, slice(data.nodes, data.nodes_count), "node_", &nodes_by_name);
        var animations_by_name: std.StringHashMapUnmanaged(usize) = .empty;
        const animation_names = try uniqueNames(names, slice(data.animations, data.animations_count), "animation_", &animations_by_name);
        return .{
            .gpa = gpa,
            .data = data,
            .node_names = node_names,
            .animation_names = animation_names,
            .nodes_by_name = nodes_by_name,
            .arena = arena.state,
        };
    }

    pub fn deinit(self: *Importer) void {
        var arena = self.arena.promote(self.gpa);
        arena.deinit();
        self.* = undefined;
    }

    /// Every node's name, unique, by its index in the document: a joint's.
    pub fn nodeNames(self: *const Importer) []const [:0]const u8 {
        return self.node_names;
    }

    /// Every animation's name, unique, by the index `animation` takes.
    pub fn animationNames(self: *const Importer) []const [:0]const u8 {
        return self.animation_names;
    }

    /// The document's scene as one skeleton, depth-first: each skin's joints
    /// from the skin's `skeleton` node, or from the top of the joints' tree
    /// where it names none; the whole scene where no skin is in it.
    pub fn skeleton(self: *const Importer, failure: *Failure) Error!zozz.RawSkeleton {
        const roots = try self.skeletonRoots(failure);
        defer self.gpa.free(roots);

        var raw: zozz.RawSkeleton = try .init(&failure.zozz);
        errdefer raw.deinit();
        const Visit = struct { node: usize, parent: ?u32 };
        var pending: Pending(Visit) = try .init(self.gpa, self.nodes().len);
        defer pending.deinit(self.gpa);
        for (roots) |root| {
            pending.push(.{ .node = root, .parent = null });
            while (pending.pop()) |next| {
                const rest = try self.restTransform(next.node, failure);
                const joint = try raw.addJoint(next.parent, self.node_names[next.node], rest, &failure.zozz);
                const children = slice(self.nodes()[next.node].children, self.nodes()[next.node].children_count);
                // Pushed last to first, so the first child is visited first.
                var at = children.len;
                while (at > 0) {
                    at -= 1;
                    pending.push(.{ .node = self.nodeIndex(children[at]), .parent = joint });
                }
            }
        }
        return raw;
    }

    /// The animation at `index` of `animationNames`, one track per joint of
    /// `target`, matched to the document's nodes by name. Its duration is its
    /// last key's time.
    pub fn animation(self: *const Importer, target: zozz.Skeleton, index: usize, options: AnimationOptions, failure: *Failure) Error!zozz.RawAnimation {
        const animations = slice(self.data.animations, self.data.animations_count);
        if (index >= animations.len) return refuse(failure, .animation_out_of_range, .none, error.InvalidArgument);
        if (!(options.sampling_rate > 0) or !std.math.isFinite(options.sampling_rate))
            return refuse(failure, .sampling_rate_not_positive, .none, error.InvalidArgument);
        const source = &animations[index];
        const channels = slice(source.channels, source.channels_count);

        // Each node's channels, by the property they drive.
        const driven = try self.gpa.alloc([3]?usize, self.nodes().len);
        defer self.gpa.free(driven);
        @memset(driven, @splat(null));
        for (channels, 0..) |*channel, at| {
            const node = channel.target_node orelse continue;
            const property = Property.of(channel.target_path) orelse continue;
            const slot = &driven[self.nodeIndex(node)][@backingInt(property)];
            if (slot.* != null) return refuse(failure, .channel_repeated, .{ .kind = .channel, .index = at }, error.InvalidGltf);
            slot.* = at;
        }

        const joints = try self.gpa.alloc(usize, target.numJoints());
        defer self.gpa.free(joints);
        var duration: f32 = 0;
        for (joints, target.jointNames(), 0..) |*node, name, joint| {
            node.* = self.nodes_by_name.get(std.mem.span(name)) orelse
                return refuse(failure, .joint_not_in_document, .{ .kind = .joint, .index = joint }, error.SkeletonMismatch);
            for (driven[node.*]) |slot| if (slot) |at| {
                duration = @max(duration, try lastTime(self.gpa, &channels[at], at, failure));
            };
        }
        if (duration == 0) return refuse(failure, .no_duration, .{ .kind = .animation, .index = index }, error.InvalidGltf);

        const tracks = target.numJoints();
        var clip: Clip = .{
            .raw = try .init(tracks, duration, self.animation_names[index], &failure.zozz),
            .keys_left = options.max_keys,
        };
        errdefer clip.raw.deinit();
        for (joints, 0..tracks) |node, track| {
            const rest = try self.restTransform(node, failure);
            for (std.enums.values(Property)) |property| {
                if (driven[node][@backingInt(property)]) |at| {
                    try self.sampleChannel(&clip, @intCast(track), property, &channels[at], at, options.sampling_rate, failure); // safe: a track is below the skeleton's joint count, a u32
                } else try clip.push(@intCast(track), property, 0, property.restOf(rest), .none, failure); // safe: as above
            }
        }
        return clip.raw;
    }

    fn nodes(self: *const Importer) []zcgltf.Node {
        return slice(self.data.nodes, self.data.nodes_count);
    }

    fn nodeIndex(self: *const Importer, node: *const zcgltf.Node) usize {
        const index = zcgltf.indexOf(self.data, node) catch aegis.assert.never("a parsed document's node reference is one of its nodes");
        return index.raw();
    }

    /// The nodes the skeleton grows from, in document order, none below
    /// another. Free with `gpa`.
    fn skeletonRoots(self: *const Importer, failure: *Failure) Error![]usize {
        const scenes = slice(self.data.scenes, self.data.scenes_count);
        const scene: *const zcgltf.Scene = self.data.scene orelse if (scenes.len > 0) &scenes[0] else return refuse(failure, .no_scene, .none, error.InvalidGltf);
        const tops = slice(scene.nodes, scene.nodes_count);
        if (tops.len == 0) return refuse(failure, .scene_empty, .none, error.InvalidGltf);

        var pending: Pending(Below) = try .init(self.gpa, self.nodes().len);
        defer pending.deinit(self.gpa);

        // The scene node above each node of the scene; null outside it.
        const top_of = try self.gpa.alloc(?usize, self.nodes().len);
        defer self.gpa.free(top_of);
        @memset(top_of, null);
        for (tops) |top| self.walk(top, top_of, null, &pending);

        const is_root = try self.gpa.alloc(bool, self.nodes().len);
        defer self.gpa.free(is_root);
        @memset(is_root, false);
        var skinned = false;
        for (slice(self.data.skins, self.data.skins_count)) |*skin| {
            const joints = slice(skin.joints, skin.joints_count);
            if (joints.len == 0) continue;
            const top = top_of[self.nodeIndex(joints[0])] orelse continue;
            skinned = true;
            is_root[if (skin.skeleton) |root| self.nodeIndex(root) else top] = true;
        }
        if (!skinned) for (tops) |top| {
            is_root[self.nodeIndex(top)] = true;
        };

        // A root below another is already in that one's tree.
        @memset(top_of, null);
        for (self.nodes()) |*node| if (node.parent == null) self.walk(node, top_of, is_root, &pending);

        const roots = try self.gpa.alloc(usize, std.mem.countScalar(bool, is_root, true));
        var found: usize = 0;
        for (is_root, 0..) |root, node| if (root) {
            roots[found] = node;
            found += 1;
        };
        return roots;
    }

    /// Marks `top` and every node below it with `top` in `top_of`, passing
    /// over a tree already marked. With `is_root`, unmarks there every root
    /// below another. `pending` is empty before and after.
    fn walk(self: *const Importer, top: *const zcgltf.Node, top_of: []?usize, is_root: ?[]bool, pending: *Pending(Below)) void {
        const top_index = self.nodeIndex(top);
        pending.push(.{ .node = top_index, .below_root = false });
        while (pending.pop()) |next| {
            if (top_of[next.node] != null) continue;
            top_of[next.node] = top_index;
            var below_root = next.below_root;
            if (is_root) |marks| {
                if (below_root) marks[next.node] = false;
                below_root = below_root or marks[next.node];
            }
            const node = &self.nodes()[next.node];
            for (slice(node.children, node.children_count)) |child|
                pending.push(.{ .node = self.nodeIndex(child), .below_root = below_root });
        }
    }

    /// The node's local transform, its matrix taken apart where it has one,
    /// its rotation normalized.
    fn restTransform(self: *const Importer, index: usize, failure: *Failure) Error!zozz.Transform {
        const node = &self.nodes()[index];
        const object: Object = .{ .kind = .node, .index = index };
        var rest: zozz.Transform = .{ .translation = node.translation, .rotation = node.rotation, .scale = node.scale };
        if (node.has_matrix != 0) {
            var translation: zozz.math.SimdFloat4 = undefined;
            var rotation: zozz.math.SimdFloat4 = undefined;
            var scale: zozz.math.SimdFloat4 = undefined;
            for (node.matrix) |value| if (!std.math.isFinite(value)) return refuse(failure, .matrix_not_affine, object, error.InvalidGltf);
            if (!zozz.math.mat4.toAffine(.{ .m = node.matrix }, &translation, &rotation, &scale))
                return refuse(failure, .matrix_not_affine, object, error.InvalidGltf);
            rest = .{
                .translation = .{ translation[0], translation[1], translation[2] },
                .rotation = rotation,
                .scale = .{ scale[0], scale[1], scale[2] },
            };
        }
        rest.rotation = normalized(rest.rotation) orelse return refuse(failure, .rotation_not_normalizable, object, error.InvalidGltf);
        return rest;
    }

    /// One channel's keys, pushed onto `track`.
    fn sampleChannel(self: *const Importer, clip: *Clip, track: u32, property: Property, channel: *const zcgltf.AnimationChannel, at: usize, sampling_rate: f32, failure: *Failure) Error!void {
        const object: Object = .{ .kind = .channel, .index = at };
        const sampler = channel.sampler orelse return refuse(failure, .channel_data_missing, object, error.InvalidGltf);
        var keys: Keys = try .init(self.gpa, sampler, property, object, failure);
        defer keys.deinit(self.gpa);
        // glTF asks for increasing times. Of keys at one time the first is
        // kept, as ozz's importer keeps it.
        const count = keys.dropRepeated() orelse return refuse(failure, .times_not_increasing, object, error.InvalidGltf);
        switch (sampler.interpolation) {
            .step => for (0..count) |key| {
                const value = keys.value(key, 0);
                try clip.push(track, property, keys.times[key], value, object, failure);
                if (key + 1 == count) break;
                // Held until the last instant before the next key.
                const held = std.math.nextAfter(f32, keys.times[key + 1], 0);
                if (held > keys.times[key]) try clip.push(track, property, held, value, object, failure);
            },
            .cubic_spline => try keys.sampleSpline(clip, track, count, sampling_rate, failure),
            else => for (0..count) |key| try clip.push(track, property, keys.times[key], keys.value(key, 0), object, failure),
        }
    }
};

/// A node to walk, and whether a skeleton's root is above it.
const Below = struct { node: usize, below_root: bool };

/// The nodes a walk has yet to visit. A parsed document's node has one
/// parent, so no walk holds more than its nodes.
fn Pending(comptime T: type) type {
    return struct {
        const Self = @This();
        storage: []T,
        buffer: aegis.bounded.Buffer(T),

        fn init(gpa: Allocator, nodes: usize) Allocator.Error!Self {
            const storage = try gpa.alloc(T, nodes);
            return .{ .storage = storage, .buffer = .initBuffer(storage) };
        }

        fn deinit(self: *Self, gpa: Allocator) void {
            gpa.free(self.storage);
            self.* = undefined;
        }

        fn push(self: *Self, visit: T) void {
            self.buffer.append(visit) catch aegis.assert.never("a parsed document's node has one parent");
        }

        fn pop(self: *Self) ?T {
            return self.buffer.pop();
        }
    };
}

/// What a channel drives.
const Property = enum(u2) {
    translation,
    rotation,
    scale,

    fn of(path: zcgltf.AnimationPathType) ?Property {
        return switch (path) {
            .translation => .translation,
            .rotation => .rotation,
            .scale => .scale,
            else => null,
        };
    }

    fn components(property: Property) usize {
        return if (property == .rotation) 4 else 3;
    }

    fn restOf(property: Property, rest: zozz.Transform) [4]f32 {
        return switch (property) {
            .translation => rest.translation ++ .{0},
            .rotation => rest.rotation,
            .scale => rest.scale ++ .{0},
        };
    }
};

/// The clip being filled, and the keys it may still take.
const Clip = struct {
    raw: zozz.RawAnimation,
    keys_left: usize,

    fn push(clip: *Clip, track: u32, property: Property, time: f32, value: [4]f32, object: Object, failure: *Failure) Error!void {
        if (clip.keys_left == 0) return refuse(failure, .too_many_keys, object, error.InvalidGltf);
        clip.keys_left -= 1;
        switch (property) {
            .translation => try clip.raw.pushTranslation(track, time, value[0..3].*, &failure.zozz),
            .rotation => {
                const unit = normalized(value) orelse return refuse(failure, .rotation_not_normalizable, object, error.InvalidGltf);
                try clip.raw.pushRotation(track, time, unit, &failure.zozz);
            },
            .scale => try clip.raw.pushScale(track, time, value[0..3].*, &failure.zozz),
        }
    }
};

/// One channel's times and values, read as floats.
const Keys = struct {
    times: []f32,
    values: []f32,
    property: Property,
    /// Elements a key holds: 3 for a spline (tangent in, value, tangent
    /// out), else 1.
    elements: usize,
    object: Object,

    fn init(gpa: Allocator, sampler: *const zcgltf.AnimationSampler, property: Property, object: Object, failure: *Failure) Error!Keys {
        const input = sampler.input orelse return refuse(failure, .channel_data_missing, object, error.InvalidGltf);
        const output = sampler.output orelse return refuse(failure, .channel_data_missing, object, error.InvalidGltf);
        if (input.type != .scalar or input.component_type != .r_32f or zcgltf.numComponents(output.type) != property.components())
            return refuse(failure, .channel_type, object, error.InvalidGltf);
        const elements: usize = if (sampler.interpolation == .cubic_spline) 3 else 1;
        if (input.count == 0 or output.count / elements != input.count or output.count % elements != 0)
            return refuse(failure, .channel_count, object, error.InvalidGltf);
        const times = try readAll(gpa, input, object, failure);
        errdefer gpa.free(times);
        const values = try readAll(gpa, output, object, failure);
        return .{ .times = times, .values = values, .property = property, .elements = elements, .object = object };
    }

    fn deinit(keys: *Keys, gpa: Allocator) void {
        gpa.free(keys.times);
        gpa.free(keys.values);
        keys.* = undefined;
    }

    /// Element `element` of key `key`, its fourth component 0 where the
    /// property has three.
    fn value(keys: *const Keys, key: usize, element: usize) [4]f32 {
        const width = keys.property.components();
        var out: [4]f32 = @splat(0);
        @memcpy(out[0..width], keys.values[(key * keys.elements + element) * width ..][0..width]);
        return out;
    }

    /// Moves the first key at each time down over those that repeat it and
    /// returns how many are left, or null where the times go backward, start
    /// before 0 or are not finite.
    fn dropRepeated(keys: *Keys) ?usize {
        const stride = keys.elements * keys.property.components();
        var kept: usize = 0;
        var previous: f32 = -1;
        for (keys.times, 0..) |time, key| {
            if (!std.math.isFinite(time) or time < 0 or time < previous) return null;
            if (time == previous) continue;
            previous = time;
            keys.times[kept] = time;
            if (kept != key) @memmove(keys.values[kept * stride ..][0..stride], keys.values[key * stride ..][0..stride]);
            kept += 1;
        }
        return kept;
    }

    /// The spline at a fixed rate from its first key to its last, both
    /// included.
    fn sampleSpline(keys: *const Keys, clip: *Clip, track: u32, count: usize, rate: f32, failure: *Failure) Error!void {
        const first = keys.times[0];
        const last = keys.times[count - 1];
        try clip.push(track, keys.property, first, keys.value(0, 1), keys.object, failure);
        var previous = first;
        var from: usize = 0;
        var sample: f64 = 1;
        while (previous < last) : (sample += 1) {
            // In f64: a long clip's sample times differ by less than an f32
            // sum keeps.
            const time: f32 = @min(last, @as(f32, @floatCast(first + sample / rate)));
            // A rate past what the times' precision tells apart.
            if (time <= previous) {
                if (clip.keys_left == 0) return refuse(failure, .too_many_keys, keys.object, error.InvalidGltf);
                clip.keys_left -= 1;
                continue;
            }
            previous = time;
            while (keys.times[from + 1] < time) from += 1;
            try clip.push(track, keys.property, time, keys.hermite(from, time), keys.object, failure);
        }
    }

    /// glTF 2.0 appendix C.4 between keys `from` and `from + 1`.
    fn hermite(keys: *const Keys, from: usize, time: f32) [4]f32 {
        const V = @Vector(4, f32);
        const span = keys.times[from + 1] - keys.times[from];
        const t = (time - keys.times[from]) / span;
        const t2 = t * t;
        const t3 = t2 * t;
        const p0: V = keys.value(from, 1);
        const m0: V = @as(V, keys.value(from, 2)) * @as(V, @splat(span));
        const p1: V = keys.value(from + 1, 1);
        const m1: V = @as(V, keys.value(from + 1, 0)) * @as(V, @splat(span));
        return p0 * @as(V, @splat(2 * t3 - 3 * t2 + 1)) + m0 * @as(V, @splat(t3 - 2 * t2 + t)) +
            p1 * @as(V, @splat(-2 * t3 + 3 * t2)) + m1 * @as(V, @splat(t3 - t2));
    }
};

/// The channel's last time, for the clip's duration.
fn lastTime(gpa: Allocator, channel: *const zcgltf.AnimationChannel, at: usize, failure: *Failure) Error!f32 {
    const object: Object = .{ .kind = .channel, .index = at };
    const sampler = channel.sampler orelse return refuse(failure, .channel_data_missing, object, error.InvalidGltf);
    const input = sampler.input orelse return refuse(failure, .channel_data_missing, object, error.InvalidGltf);
    if (input.type != .scalar or input.component_type != .r_32f) return refuse(failure, .channel_type, object, error.InvalidGltf);
    if (input.count == 0) return refuse(failure, .channel_count, object, error.InvalidGltf);
    if (!hasData(input)) return refuse(failure, .channel_data_missing, object, error.InvalidGltf);
    var last: [1]f32 = undefined;
    // A sparse accessor is read only whole.
    if (!zcgltf.readFloat(input, input.count - 1, &last)) {
        const times = try readAll(gpa, input, object, failure);
        defer gpa.free(times);
        last[0] = times[times.len - 1];
    }
    if (!std.math.isFinite(last[0]) or last[0] < 0) return refuse(failure, .times_not_increasing, object, error.InvalidGltf);
    return last[0];
}

/// Whether the accessor reads bytes a buffer holds: with no view its count
/// is a claim nothing bounds.
fn hasData(accessor: *const zcgltf.Accessor) bool {
    const view = accessor.buffer_view orelse return false;
    return zcgltf.bufferViewData(view) != null;
}

/// Every element of `accessor` as floats, normalized where it says so.
fn readAll(gpa: Allocator, accessor: *const zcgltf.Accessor, object: Object, failure: *Failure) Error![]f32 {
    if (!hasData(accessor)) return refuse(failure, .channel_data_missing, object, error.InvalidGltf);
    const out = try gpa.alloc(f32, zcgltf.unpackFloatsCount(accessor));
    errdefer gpa.free(out);
    if (zcgltf.unpackFloats(accessor, out).len != out.len) return refuse(failure, .channel_data_missing, object, error.InvalidGltf);
    return out;
}

/// `items`' names decoded from JSON, each unique: one with none is `prefix`
/// and its index, one an earlier item has gains `_` and its index.
fn uniqueNames(arena: Allocator, items: anytype, comptime prefix: []const u8, by_name: *std.StringHashMapUnmanaged(usize)) Allocator.Error![]const [:0]const u8 {
    const names = try arena.alloc([:0]const u8, items.len);
    for (items, names, 0..) |*item, *out, index| {
        var name: [:0]const u8 = "";
        if (item.name) |text| {
            const copy = try arena.dupeSentinel(u8, std.mem.span(text), 0);
            _ = zcgltf.decodeString(copy);
            // A decoded name ends at its first NUL, as ozz's names do.
            name = std.mem.sliceTo(copy, 0);
        }
        if (name.len == 0) name = try arena.printSentinel(prefix ++ "{d}", .{index}, 0);
        while (by_name.contains(name)) name = try arena.printSentinel("{s}_{d}", .{ name, index }, 0);
        try by_name.put(arena, name, index);
        out.* = name;
    }
    return names;
}

/// `rotation` at unit length, or null where it has none.
fn normalized(rotation: [4]f32) ?[4]f32 {
    // In f64, where no finite f32's square overflows or vanishes.
    var squared: f64 = 0;
    for (rotation) |value| squared += @as(f64, value) * value;
    if (!std.math.isFinite(squared) or squared == 0) return null;
    const length = @sqrt(squared);
    var out: [4]f32 = undefined;
    for (&out, rotation) |*unit, value| unit.* = @floatCast(value / length);
    return out;
}

fn slice(items: anytype, count: usize) []@typeInfo(@typeInfo(@TypeOf(items)).optional.child).pointer.child {
    return if (items) |many| many[0..count] else &.{}; // glint-ignore: P007 -- an array and its count, both zcgltf's, which validate read
}

fn refuse(failure: *Failure, rule: Rule, object: Object, e: Error) Error {
    failure.import.push(.{ .rule = rule, .object = object });
    return e;
}

test {
    _ = @import("gltf_test.zig");
}
