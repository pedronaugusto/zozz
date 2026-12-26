//! The C boundary states a borrowed array as a pointer and a count, and a
//! many-item pointer has no length to check the count against: each becomes a
//! slice here and nowhere else, on the boundary's word that ozz's array holds
//! its count.
const std = @import("std");

/// The `count` items at `items`, or none where the boundary returned a null.
pub fn of(comptime T: type, items: ?[*]const T, count: usize) []const T {
    return if (items) |many| many[0..count] else &.{};
}

test of {
    const items = [_]u32{ 1, 2, 3 };
    try std.testing.expectEqualSlices(u32, items[0..2], of(u32, &items, 2));
    try std.testing.expectEqual(@as(usize, 0), of(u32, null, 3).len);
}
