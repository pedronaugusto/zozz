# zozz

[![CI](https://github.com/pedronaugusto/zozz/actions/workflows/ci.yml/badge.svg)](https://github.com/pedronaugusto/zozz/actions/workflows/ci.yml)

zozz plays skeletal animation in Zig: load a skeleton and a clip, sample,
blend, apply IK, skin a mesh, and build those assets offline. It binds
[ozz-animation](https://github.com/guillaumeblanc/ozz-animation) `0.17.0`, a
pinned dependency built with only the defect fixes in `patches/ozz` applied,
through a C ABI of this package's own.

Requires Zig 0.17.1.

## Usage

A skeleton of two joints and a clip that moves it, built, sampled and placed.
[`examples/usage.zig`](examples/usage.zig) is this program, and the gate fails
when the two differ; [`examples/frame.zig`](examples/frame.zig) is a whole
frame, from `.ozz` files to a skinning matrix. The tests build and run both.

<!-- BEGIN GENERATED zig build docs -- usage -->
```zig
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
```
<!-- END GENERATED -->

## Install

```sh
zig fetch --save git+https://github.com/pedronaugusto/zozz#v0.5.0
```

```zig
const zozz_dep = b.dependency("zozz", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zozz", zozz_dep.module("zozz"));

// A C or C++ host takes the library and its installed header instead:
exe.root_module.linkLibrary(zozz_dep.artifact("zozz"));  // then #include <zozz.h>
```

Forward `optimize` as shown: zozz does not turn on Zig's C sanitizer for you,
so a mismatched build mode is a size difference rather than a link failure, but
a Debug library inside a release executable is still not what you meant. ozz
is a dependency of zozz pinned by hash: Zig fetches its whole repository once,
its samples' media included, which is most of it.

## The API

`src/zozz.zig` re-exports one name per concern and `ffi/zozz.h` gathers one
header per concern. Every C entry point has a Zig wrapper, paired at build time
by a reflective cross-check.

- Loading a skeleton or a clip from file or memory; sampling with a
  frame-coherency context; SoA ↔ AoS pose conversion
- Local-to-model over the whole hierarchy, or over ozz's own `from`/`to` joint
  range for re-running only the chain an IK correction touched
- Blending (`BlendingJob`): weighted, additive, per-joint partial. Two-bone and
  aim IK, and folding a correction back into a pose. Matrix-palette skinning
  (`SkinningJob`). Root-motion blending
- `ozz::math` as Zig rather than as foreign calls: SimdFloat4 and SimdInt4
  lane operations, quaternions, `Float4x4` including its `*`, `+` and `-`,
  `Transform` composition, `Box`
- Runtime tracks in five value types — float, float2, float3, float4,
  quaternion — plus edge-triggering over a `FloatTrack`; skeleton and animation
  utilities: single-joint rest pose, hierarchy traversal, name lookup,
  per-track keyframe counts
- Offline: author a `RawSkeleton` or `RawAnimation` at runtime and build it into
  the same runtime objects the loaders produce, with the animation optimizer,
  raw-animation sampling and re-timing, the additive animation builder,
  root-motion extraction, and the five raw track types
- The archive: `OArchive` writes a skeleton, clip or track to a host-controlled
  stream or a file, `IArchive` reads them back, and a tag test answers "is the
  next object a T?" without consuming it
- Importing glTF: the `zozz_gltf` module turns a document parsed with
  [zcgltf](https://github.com/pedronaugusto/zcgltf) into a `RawSkeleton` and
  `RawAnimation`s; and `ImporterInterface` is ozz's own converter interface,
  for a host with its own source format (`-Doptions`)

Sampling and blending allocate nothing per call; handle constructors and the
offline builders allocate through the installed allocator. Every release so far
has been a breaking change and there is no compatibility layer. A job is a
struct with a `run` method, mirroring ozz's own shape.

## Build options

| Option | Default | Effect |
|---|---|---|
| `-Doptions` | off | Compile ozz's command-line option parser and the `OzzImporter` interface. `options.cc` writes to `<iostream>`, which zozz otherwise never includes. |
| `-Dshared` | off | Build the C library as a shared object. |
| `-Denable_asserts` | on in Debug | Keep ozz's internal asserts. |
| `-Dsanitize_c` | off | Compile the C and C++ with Zig's undefined-behaviour sanitizer. |
| `-Dsimd_ref` | off | Compile ozz's scalar reference SIMD backend instead of this target's. |

With `-Doptions` off, the calls behind it return `error.Unsupported` rather than failing to compile. `zozz.buildFeatures()` asks
the linked library what it was compiled with, which tells a feature absent from
this build apart from a call that failed.

[docs/design.md](docs/design.md) says how it is put together: the layers, the
binding conventions, the boundary check, the ABI guard, what upstream does that
the boundary stands in front of, and how ozz's pin and its patches are kept.

## Scope

ozz-animation `0.17.0`, its commit pinned by hash, with only the patches in
`patches/ozz` applied, each listed in [docs/design.md](docs/design.md#patches).
The build applies them exactly or stops. Every public name ozz declares in its
include tree is accounted for: `zig build check-coverage` enumerates them from
ozz's headers, requires a verdict for each (bound across the C ABI, delivered as a C callback,
provided in Zig, provided by the Zig language, or internal to ozz) and fails on
one that has none. Not available:

- **The FBX importer**, which needs the proprietary Autodesk FBX SDK. Its
  sources are not built.
- **`gltf2ozz`'s command line.** Its driver (`OzzImporter::operator()`,
  `Importer.run`) is configured through jsoncpp, which upstream keeps outside
  its sources, and reports `error.Unsupported`. `zozz_gltf` imports, and the
  offline builders optimise and build, in process.
- **Assets from another ozz version.** ozz versions its archives per type and
  refuses a version it does not know, so an `.ozz` file loads here only if the
  ozz that wrote it declared the versions below. Animation version 6 files are
  common and load as `BadFormat`, though their skeletons still load.

<!-- BEGIN GENERATED zig build archive-versions -->
| Type | Archive version | Declared in |
|---|---:|---|
| `animation::Animation` | 7 | `include/ozz/animation/runtime/animation.h` |
| `animation::Float2Track` | 1 | `include/ozz/animation/runtime/track.h` |
| `animation::Float3Track` | 1 | `include/ozz/animation/runtime/track.h` |
| `animation::Float4Track` | 1 | `include/ozz/animation/runtime/track.h` |
| `animation::FloatTrack` | 1 | `include/ozz/animation/runtime/track.h` |
| `animation::QuaternionTrack` | 1 | `include/ozz/animation/runtime/track.h` |
| `animation::Skeleton` | 2 | `include/ozz/animation/runtime/skeleton.h` |
| `animation::offline::RawAnimation::JointTrack` | 1 | `src/animation/offline/raw_animation_archive.cc` |
| `animation::offline::RawAnimation::RotationKey` | 1 | `src/animation/offline/raw_animation_archive.cc` |
| `animation::offline::RawAnimation::ScaleKey` | 1 | `src/animation/offline/raw_animation_archive.cc` |
| `animation::offline::RawAnimation::TranslationKey` | 1 | `src/animation/offline/raw_animation_archive.cc` |
| `animation::offline::RawAnimation` | 3 | `include/ozz/animation/offline/raw_animation.h` |
| `animation::offline::RawFloat2Track` | 1 | `include/ozz/animation/offline/raw_track.h` |
| `animation::offline::RawFloat3Track` | 1 | `include/ozz/animation/offline/raw_track.h` |
| `animation::offline::RawFloat4Track` | 1 | `include/ozz/animation/offline/raw_track.h` |
| `animation::offline::RawFloatTrack` | 1 | `include/ozz/animation/offline/raw_track.h` |
| `animation::offline::RawQuaternionTrack` | 1 | `include/ozz/animation/offline/raw_track.h` |
| `animation::offline::RawSkeleton::Joint` | 1 | `src/animation/offline/raw_skeleton_archive.cc` |
| `animation::offline::RawSkeleton` | 1 | `include/ozz/animation/offline/raw_skeleton.h` |
<!-- END GENERATED -->

## Platforms

CI is preflight's (`.github/workflows/ci.yml`, generated from
`ci/workflow.json`). The suite runs in Debug and ReleaseSafe on x86_64 Linux,
where it runs in ReleaseFast too, on aarch64 macOS, and on x86_64 Windows in
both ABIs, gnu and msvc. Nightly it runs as well in ReleaseSafe on aarch64
Windows and on riscv64 Linux under QEMU, and in Debug on aarch64 Linux, on
Linux musl, x86_64 and aarch64, and on x86_64 FreeBSD; under ThreadSanitizer
on Linux; and as a fuzz campaign over every reader of untrusted bytes. A release
compiles every target in `ci/workflow.json`, in Debug and ReleaseSmall, and links
the macOS and Windows targets against their SDKs.

`configurations` there names the options a build is promised to work with: the
defaults, `shared` (the shared library with `-Doptions`) and `scalar` (ozz's
reference SIMD backend under the C sanitizer, asserts off). Each compiles the
tests, examples and C smoke test, and builds a project that depends on zozz.

## Testing

```sh
bay test                # the gate: every suite arm, the checks, lint, docs
zig build test          # the suite arms alone, examples/ included
zig build test-c        # the C header on its own, no Zig in the picture
bay probe               # each invariant in ci/probes/, mutated, must fail
```

The suite runs in five arms (under the C sanitizer, as a consumer builds it,
with the asserts flipped, with `-Doptions`, and on ozz's scalar SIMD backend),
the glTF import's beside them, and builds its assets at test time through ozz's own offline
builders, so it ships no third-party clips. `-Dsanitize_c=true` skips the
truncated-archive test, for an upstream null-pointer member access
docs/design.md records. `bay dev bench` times each binding beside the same ozz
work in C++.

## By the numbers

<!-- BEGIN GENERATED zig build measurements -->
| | |
|---:|---|
| **0.5.0** | version, the same in `build.zig.zon` and `ffi/zozz_core.h` |
| **358** | C entry points (`ZOZZ_API` in `ffi/*.h`), each with its Zig extern |
| **19** | installed public headers: `zozz.h` and those it includes |
| **414** | public ozz names no entry point spells out, each carrying a verdict in `ci/coverage/` |
| **122** | of them reachable through the C boundary under another name (`BOUND`) |
| **5** | C++ virtuals delivered as C callbacks (`EXTENSION`) |
| **217** | provided in Zig without crossing the boundary (`ZIG`) |
| **38** | provided by the Zig language (`LANGUAGE`) |
| **32** | internal to ozz or compiled by no source here (`INTERNAL`) |
| **205** | assertions in the standalone C smoke test |
| **41** | ozz translation units `build.zig` compiles |
| **19** | zozz C++ translation units (`ffi/*.cpp`) |
| **18** | invariants `bay probe` mutates, each with the test that must notice |
<!-- END GENERATED -->

`zig build measurements` recomputes these from the tree, and the gate fails if
the committed block differs, or if a document states a number by hand that
`ci/numbers.zig` does not account for.


## Contributing

Issues and pull requests are welcome. The rules a change has to satisfy, and
the binding conventions a new area follows, are in
[docs/design.md](docs/design.md); `bay test` is green before a push.

## Licence

MIT, see [LICENSE](LICENSE), which covers this package's own code. ozz-animation,
which the built library contains, is MIT, copyright Guillaume Blanc and
contributors; its licence text is `LICENSE.md` in its repository, and its
authors are in `AUTHORS.md`.
