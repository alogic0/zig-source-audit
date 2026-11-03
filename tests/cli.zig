const std = @import("std");
const options = @import("test_options");
const a = std.testing.allocator;
const io = std.testing.io;

test "CLI selects sources deterministically skips vendors and reports configured transitive violations" {
    var temp = std.testing.tmpDir(.{});
    defer temp.cleanup();
    try temp.dir.createDirPath(io, "src/core");
    try temp.dir.createDirPath(io, "src/ui");
    try temp.dir.createDirPath(io, "vendor");
    try temp.dir.writeFile(io, .{ .sub_path = "src/core/main.zig", .data = "const bridge = @import(\"../bridge.zig\");" });
    try temp.dir.writeFile(io, .{ .sub_path = "src/bridge.zig", .data = "const ui = @import(\"ui/card.zig\");" });
    try temp.dir.writeFile(io, .{ .sub_path = "src/ui/card.zig", .data = "fn draw() void {}" });
    try temp.dir.writeFile(io, .{ .sub_path = "vendor/ignored.zig", .data = "const = ;" });
    try temp.dir.symLink(io, "src/ui/card.zig", "linked.zig", .{});
    try temp.dir.writeFile(io, .{ .sub_path = "rules.json", .data =
        \\{"rules":[{"name":"core isolation","from":[{"prefix":"src/core/"}],"deny":[{"prefix":"src/ui/"}]}]}
    });
    var buffer: [4096]u8 = undefined;
    const root = buffer[0..try temp.dir.realPath(io, &buffer)];
    const rules = try std.fs.path.join(a, &.{ root, "rules.json" });
    defer a.free(rules);
    var first: ?[]u8 = null;
    defer if (first) |bytes| a.free(bytes);
    for (0..2) |_| {
        const result = try std.process.run(a, io, .{
            .argv = &.{ options.cli, "--root", root, "--rules", rules, "--json" },
            .stdout_limit = .limited(128 * 1024),
            .stderr_limit = .limited(16 * 1024),
        });
        defer a.free(result.stdout);
        defer a.free(result.stderr);
        try std.testing.expectEqual(std.process.Child.Term{ .exited = 1 }, result.term);
        try std.testing.expectEqualStrings("", result.stderr);
        if (first) |bytes| try std.testing.expectEqualStrings(bytes, result.stdout) else first = try a.dupe(u8, result.stdout);
        const parsed = try std.json.parseFromSlice(std.json.Value, a, result.stdout, .{});
        defer parsed.deinit();
        try std.testing.expectEqual(@as(usize, 3), parsed.value.object.get("files").?.array.items.len);
        const failures = parsed.value.object.get("violations").?.array.items;
        try std.testing.expectEqual(@as(usize, 1), failures.len);
        const chain = failures[0].object.get("chain").?.array.items;
        try std.testing.expectEqual(@as(usize, 3), chain.len);
        try std.testing.expectEqualStrings("src/ui/card.zig", chain[2].string);
    }
    const excluded = try std.process.run(a, io, .{
        .argv = &.{ options.cli, "--root", root, "--include", "src/core", "--json" },
        .stdout_limit = .limited(128 * 1024),
        .stderr_limit = .limited(16 * 1024),
    });
    defer a.free(excluded.stdout);
    defer a.free(excluded.stderr);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, excluded.term);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, excluded.stdout, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(usize, 1), parsed.value.object.get("files").?.array.items.len);
}

test "CLI syntax errors produce a report and invalid options fail without a partial report" {
    var temp = std.testing.tmpDir(.{});
    defer temp.cleanup();
    try temp.dir.writeFile(io, .{ .sub_path = "bad.zig", .data = "const = ;" });
    var buffer: [4096]u8 = undefined;
    const root = buffer[0..try temp.dir.realPath(io, &buffer)];
    const result = try std.process.run(a, io, .{
        .argv = &.{ options.cli, "--root", root, "--json" },
        .stdout_limit = .limited(128 * 1024),
        .stderr_limit = .limited(16 * 1024),
    });
    defer a.free(result.stdout);
    defer a.free(result.stderr);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 1 }, result.term);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, result.stdout, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(i64, 1), parsed.value.object.get("syntax_errors").?.integer);
    for ([_][]const []const u8{
        &.{ options.cli, "--unknown" },
        &.{ options.cli, "--root" },
        &.{ options.cli, "--include", "../outside" },
    }) |argv| {
        const bad = try std.process.run(a, io, .{ .argv = argv, .stdout_limit = .limited(4096), .stderr_limit = .limited(4096) });
        defer a.free(bad.stdout);
        defer a.free(bad.stderr);
        try std.testing.expectEqual(std.process.Child.Term{ .exited = 2 }, bad.term);
        try std.testing.expectEqualStrings("", bad.stdout);
        try std.testing.expect(std.mem.startsWith(u8, bad.stderr, "zig-source-audit: "));
    }
}

test "CLI rejects an admitted oversized file without a partial report" {
    var temp = std.testing.tmpDir(.{});
    defer temp.cleanup();
    const bytes = try a.alloc(u8, 16 * 1024 * 1024 + 1);
    defer a.free(bytes);
    @memset(bytes, ' ');
    try temp.dir.writeFile(io, .{ .sub_path = "large.zig", .data = bytes });
    var buffer: [4096]u8 = undefined;
    const root = buffer[0..try temp.dir.realPath(io, &buffer)];
    const result = try std.process.run(a, io, .{
        .argv = &.{ options.cli, "--root", root, "--json" },
        .stdout_limit = .limited(4096),
        .stderr_limit = .limited(4096),
    });
    defer a.free(result.stdout);
    defer a.free(result.stderr);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 2 }, result.term);
    try std.testing.expectEqualStrings("", result.stdout);
}
