const std = @import("std");
const audit = @import("source_audit");

test "public package owns its report and evaluates configured import boundaries" {
    var report = try audit.analyze(std.testing.allocator, &.{
        .{ .path = "src/core/main.zig", .text = "const ui = @import(\"../ui.zig\");" },
        .{ .path = "src/ui.zig", .text = "fn draw() void { if (ready) {} }" },
    });
    defer report.deinit();
    try std.testing.expectEqual(@as(usize, 0), report.syntax_errors);
    try std.testing.expectEqual(@as(usize, 1), report.files[1].structure.?.functions[0].decisions);
    const violations = try report.check(&.{.{ .name = "core", .from = &.{.{ .prefix = "src/core/" }}, .deny = &.{.{ .exact = "src/ui.zig" }} }});
    try std.testing.expectEqual(@as(usize, 1), violations.len);
    try std.testing.expectEqualStrings("src/ui.zig", violations[0].chain[1]);
}
