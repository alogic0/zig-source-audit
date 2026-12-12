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

test "public configured analysis groups named edges by domain" {
    var report = try audit.analyzeWithConfig(std.testing.allocator, &.{
        .{ .path = "src/parser.zig", .text = "const io = @import(\"writer\");" },
        .{ .path = "src/io.zig", .text = "" },
    }, .{ .modules = &.{.{ .name = "writer", .path = "src/io.zig" }} });
    defer report.deinit();
    const result = try report.checkArchitecture(.{
        .domains = &.{ .{ .name = "parse", .root = "src/parser.zig" }, .{ .name = "io", .root = "src/io.zig" } },
        .permissions = &.{.{ .source = "src/parser.zig", .target = "src/io.zig" }},
    });
    try std.testing.expect(!result.failed);
    try std.testing.expectEqual(1, result.approved);
    try std.testing.expectEqualStrings("parse", result.pairs[0].from);
}
