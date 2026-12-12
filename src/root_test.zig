const std = @import("std");
const audit = @import("root.zig");
const a = std.testing.allocator;
const rule = audit.boundaries.Rule{
    .name = "core stays independent",
    .from = &.{.{ .prefix = "src/core/", .tests = .exclude }},
    .deny = &.{ .{ .prefix = "src/ui/" }, .{ .tests = .only } },
};

test "owned report retains copied inputs and transitive diagnostic paths" {
    var report = blk: {
        const source = try a.dupe(u8, "const bridge = @import(\"../bridge.zig\");");
        defer a.free(source);
        const path = try a.dupe(u8, "src/core/entry.zig");
        defer a.free(path);
        break :blk try audit.analyze(a, &.{
            .{ .path = path, .text = source },
            .{ .path = "src/bridge.zig", .text = "const ui = @import(\"ui/card.zig\");" },
            .{ .path = "src/ui/card.zig", .text = "fn draw() void {}" },
        });
    };
    defer report.deinit();
    try std.testing.expectEqual(@as(usize, 0), report.syntax_errors);
    const failures = try report.check(&.{rule});
    try std.testing.expectEqual(@as(usize, 1), failures.len);
    const expected = [_][]const u8{ "src/core/entry.zig", "src/bridge.zig", "src/ui/card.zig" };
    try std.testing.expectEqual(expected.len, failures[0].chain.len);
    for (expected, failures[0].chain) |want, actual| try std.testing.expectEqualStrings(want, actual);
    try std.testing.expectEqualStrings("draw", report.files[2].structure.?.functions[0].name);
}

fn allocationPaths(allocator: std.mem.Allocator) !void {
    var report = try audit.analyze(allocator, &.{
        .{ .path = "src/core/main.zig", .text = "const bridge = @import(\"../bridge.zig\");" },
        .{ .path = "src/bridge.zig", .text = "const ui = @import(\"ui/card.zig\");" },
        .{ .path = "src/ui/card.zig", .text = "const = ;" },
    });
    defer report.deinit();
    try std.testing.expectEqual(@as(usize, 1), report.syntax_errors);
    try std.testing.expectEqual(@as(usize, 1), (try report.check(&.{rule})).len);
}
test "owned analysis and configured boundaries release every injected allocation" {
    try std.testing.checkAllAllocationFailures(a, allocationPaths, .{});
}

test "invalid source paths and duplicate sources fail without retained owners" {
    for ([_][]const u8{ "", "/outside.zig", "../outside.zig", "src//file.zig", "src/./file.zig", "src\\file.zig" }) |path| {
        try std.testing.expectError(error.InvalidSourcePath, audit.analyze(a, &.{.{ .path = path, .text = "" }}));
    }
    try std.testing.expectError(error.DuplicateSource, audit.analyze(a, &.{ .{ .path = "same.zig", .text = "" }, .{ .path = "same.zig", .text = "" } }));
}

test "rule selector constraints combine and overlapping rules yield one path diagnostic" {
    var report = try audit.analyze(a, &.{
        .{ .path = "src/core/main.zig", .text = "const helper = @import(\"helper.zig\");" },
        .{ .path = "src/core/helper.zig", .text = "const ui = @import(\"../ui/card.zig\");" },
        .{ .path = "src/ui/card.zig", .text = "" },
    });
    defer report.deinit();
    const specific = audit.boundaries.Rule{
        .name = "entry only",
        .from = &.{.{ .prefix = "src/core/", .suffix = "main.zig", .exclude_paths = &.{"src/core/helper.zig"} }},
        .deny = &.{.{ .prefix = "src/ui/" }},
    };
    const failures = try report.check(&.{ specific, specific });
    try std.testing.expectEqual(@as(usize, 1), failures.len);
    try std.testing.expectEqualStrings("entry only", failures[0].rule);
}

test "configured rules check selected test origins and cycle-closing edges" {
    var report = try audit.analyze(a, &.{
        .{ .path = "src/a.zig", .text = "const b = @import(\"b.zig\");" },
        .{ .path = "src/b.zig", .text = "const a = @import(\"a.zig\");" },
        .{ .path = "src/a_test.zig", .text = "test { _ = @import(\"a.zig\"); }" },
    });
    defer report.deinit();
    const violations = try report.check(&.{
        .{ .name = "no return edge", .from = &.{.{ .exact = "src/a.zig" }}, .deny = &.{.{ .exact = "src/a.zig" }} },
        .{ .name = "selected tests", .from = &.{.{ .tests = .only }}, .deny = &.{.{ .exact = "src/a.zig" }} },
    });
    try std.testing.expectEqual(@as(usize, 2), violations.len);
    try std.testing.expectEqual(@as(usize, 3), violations[0].chain.len);
    try std.testing.expectEqualStrings("src/a.zig", violations[0].chain[2]);
    try std.testing.expectEqualStrings("selected tests", violations[1].rule);
}

const modules = [_]audit.imports.Module{
    .{ .name = "view", .path = "src/ui/card.zig" },
    .{ .name = "std", .path = null },
};
const domains = [_]audit.architecture.Domain{
    .{ .name = "ui", .root = "src/ui" },
    .{ .name = "core", .root = "src/core" },
};
const cycle_input = [_]audit.Input{
    .{ .path = "src/ui/card.zig", .text = "" },
    .{ .path = "src/ui/panel.zig", .text = "const x = @import(\"../core/value.zig\");" },
    .{ .path = "src/core/main.zig", .text = "const v = @import(\"view\"); const std = @import(\"std\");" },
    .{ .path = "src/core/value.zig", .text = "" },
};
const permissions = [_]audit.architecture.Permission{
    .{ .source = "src/core/main.zig", .target = "src/ui/card.zig" },
    .{ .source = "src/ui/panel.zig", .target = "src/core/value.zig", .exception = "Remove when the value type moves" },
};

test "named module edges preserve spellings and reuse scanned paths after input release" {
    var report = blk: {
        const target = try a.dupe(u8, "src/ui/card.zig");
        defer a.free(target);
        break :blk try audit.analyzeWithConfig(a, &cycle_input, .{ .modules = &.{.{ .name = "view", .path = target }} });
    };
    defer report.deinit();
    try std.testing.expectEqualStrings("src/ui/card.zig", report.graph.entries[2].dependencies[0]);
    try std.testing.expectEqualStrings("view", report.graph.entries[2].modules[1]);
    try std.testing.expectEqualStrings("std", report.graph.entries[2].modules[0]);
    try std.testing.expectEqual(1, report.graph.entries[0].dependents);
    try std.testing.expectEqual(1, (try report.check(&.{rule})).len);
    var plain = try audit.analyze(a, &cycle_input);
    defer plain.deinit();
    try std.testing.expectEqual(0, plain.graph.entries[2].dependencies.len);
    try std.testing.expectEqual(0, (try plain.check(&.{rule})).len);
}

test "invalid or missing module bindings fail on admission" {
    try std.testing.expectError(error.UnmappedModule, audit.analyzeWithConfig(a, &cycle_input, .{ .strict_modules = true, .modules = modules[0..1] }));
    try std.testing.expectError(error.MissingModuleTarget, audit.analyzeWithConfig(a, cycle_input[1..], .{ .modules = &modules }));
    try std.testing.expectError(error.DuplicateModule, audit.analyzeWithConfig(a, &cycle_input, .{ .modules = &.{ modules[0], modules[0] } }));
    try std.testing.expectError(error.InvalidModuleName, audit.analyzeWithConfig(a, &cycle_input, .{ .modules = &.{.{ .name = "a.zig", .path = null }} }));
}

fn architectureAllocationPaths(allocator: std.mem.Allocator) !void {
    var report = try audit.analyzeWithConfig(allocator, &cycle_input, .{ .strict_modules = true, .modules = &modules });
    defer report.deinit();
    try std.testing.expectEqual(0, report.graph.cycles.len);
    const result = try report.checkArchitecture(.{ .domains = &domains, .permissions = &permissions });
    try std.testing.expect(!result.failed);
    try std.testing.expectEqual(1, result.approved);
    try std.testing.expectEqual(1, result.exceptions.len);
    try std.testing.expectEqual(1, result.cycles.len);
    const hops = result.cycles[0].witness;
    try std.testing.expectEqual(2, hops.len);
    try std.testing.expectEqualStrings("core", hops[0].from);
    try std.testing.expectEqualStrings("src/core/main.zig", hops[0].example.source);
    try std.testing.expectEqualStrings("src/ui/card.zig", hops[0].example.target);
    try std.testing.expectEqualStrings("src/ui/panel.zig", hops[1].example.source);
    try std.testing.expectEqualStrings("src/core/value.zig", hops[1].example.target);
    const forbidden = try report.checkArchitecture(.{ .domains = &domains, .forbid_cycles = true });
    try std.testing.expect(forbidden.failed);
    try std.testing.expectEqual(0, forbidden.violations.len);
}
test "a cycle across distinct files has real witnesses and unwinds allocation failures" {
    try std.testing.checkAllAllocationFailures(a, architectureAllocationPaths, .{});
}

test "an equal-count substitution retires the old exception and rejects the new import" {
    var report = try audit.analyzeWithConfig(a, &cycle_input, .{ .modules = &modules });
    defer report.deinit();
    const result = blk: {
        const domain = try a.dupe(u8, "core");
        defer a.free(domain);
        const target = try a.dupe(u8, "src/core/old.zig");
        defer a.free(target);
        const why = try a.dupe(u8, "migration");
        defer a.free(why);
        break :blk try report.checkArchitecture(.{
            .domains = &.{ domains[0], .{ .name = domain, .root = "src/core" } },
            .permissions = &.{ permissions[0], .{ .source = "src/ui/panel.zig", .target = target, .exception = why } },
        });
    };
    try std.testing.expect(result.failed);
    try std.testing.expectEqualStrings("core", result.domains[0]);
    try std.testing.expectEqual(2, result.violations.len);
    try std.testing.expectEqual(.unapproved_import, result.violations[0].kind);
    try std.testing.expectEqualStrings("src/core/value.zig", result.violations[0].target);
    try std.testing.expectEqual(.stale_exception, result.violations[1].kind);
    try std.testing.expectEqualStrings("src/core/old.zig", result.violations[1].target);
    try std.testing.expectEqualStrings("migration", result.violations[1].exception.?);
}

test "test bodies are opt-in and duplicate named and literal edges count once" {
    const input = [_]audit.Input{
        .{ .path = "src/core/main.zig", .text = "test { _ = @import(\"view\"); _ = @import(\"../ui/card.zig\"); }" },
        cycle_input[0],
    };
    var prod = try audit.analyzeWithConfig(a, &input, .{ .modules = &modules });
    defer prod.deinit();
    const absent = try prod.checkArchitecture(.{ .domains = &domains, .permissions = permissions[0..1] });
    try std.testing.expectEqual(.stale_permission, absent.violations[0].kind);
    var all = try audit.analyzeWithConfig(a, &input, .{ .include_inline_tests = true, .modules = &modules });
    defer all.deinit();
    const present = try all.checkArchitecture(.{ .domains = &domains, .permissions = &.{} });
    try std.testing.expectEqual(1, present.pairs[0].count);
    try std.testing.expectEqual(1, present.violations.len);
    try std.testing.expectEqual(.unapproved_import, present.violations[0].kind);
}

test "domain roots match complete segments and nested roots take precedence" {
    var report = try audit.analyze(a, &.{
        .{ .path = "src/core/a.zig", .text = "const b = @import(\"../core2/b.zig\");" },
        .{ .path = "src/core2/b.zig", .text = "const bad = @import(\"../missing.zig\");" },
    });
    defer report.deinit();
    try std.testing.expectError(error.UnassignedSource, report.checkArchitecture(.{ .domains = &domains }));
    const result = try report.checkArchitecture(.{ .domains = &.{ domains[1], .{ .name = "other", .root = "." } }, .permissions = &.{} });
    try std.testing.expectEqualStrings("other", result.pairs[0].to);
    try std.testing.expectEqual(2, result.violations.len);
    try std.testing.expectEqual(.unresolved_import, result.violations[0].kind);
    try std.testing.expectError(error.DuplicateDomain, report.checkArchitecture(.{ .domains = &.{ domains[0], domains[0] } }));
    try std.testing.expectError(error.DuplicateDomainRoot, report.checkArchitecture(.{ .domains = &.{ domains[0], .{ .name = "two", .root = "src/ui" } } }));
    try std.testing.expectError(error.InvalidDomain, report.checkArchitecture(.{ .domains = &.{.{ .name = "bad", .root = "../outside" }} }));
    try std.testing.expectError(error.DuplicatePermission, report.checkArchitecture(.{ .domains = &.{.{ .name = "all", .root = "." }}, .permissions = &.{ permissions[0], permissions[0] } }));
    try std.testing.expectError(error.EmptyException, report.checkArchitecture(.{ .domains = &.{.{ .name = "all", .root = "." }}, .permissions = &.{.{ .source = "s.zig", .target = "t.zig", .exception = " " }} }));
}

test "an unclassified module cannot bypass explicit permissions" {
    var report = try audit.analyze(a, &cycle_input);
    defer report.deinit();
    const result = try report.checkArchitecture(.{ .domains = &domains, .permissions = permissions[1..] });
    try std.testing.expectEqual(2, result.violations.len);
    try std.testing.expectEqual(.unmapped_module, result.violations[0].kind);
    try std.testing.expectEqualStrings("view", result.violations[1].target);
}

test "domain witnesses are stable across file order and distinct components" {
    var input = [_]audit.Input{
        .{ .path = "a/2.zig", .text = "const dep = @import(\"../b.zig\");" },
        .{ .path = "c.zig", .text = "const dep = @import(\"a/1.zig\");" },
        .{ .path = "a/1.zig", .text = "const dep = @import(\"../b.zig\");" },
        .{ .path = "b.zig", .text = "const dep = @import(\"c.zig\"); const extra = @import(\"d.zig\");" },
        .{ .path = "d.zig", .text = "const dep = @import(\"e.zig\");" },
        .{ .path = "e.zig", .text = "const dep = @import(\"d.zig\");" },
    };
    for (0..2) |_| {
        var report = try audit.analyze(a, &input);
        defer report.deinit();
        const result = try report.checkArchitecture(.{ .domains = &.{
            .{ .name = "a", .root = "a" },     .{ .name = "b", .root = "b.zig" },
            .{ .name = "c", .root = "c.zig" }, .{ .name = "d", .root = "d.zig" },
            .{ .name = "e", .root = "e.zig" },
        } });
        try std.testing.expectEqual(2, result.cycles.len);
        const first = result.cycles[0].witness;
        try std.testing.expectEqual(3, first.len);
        try std.testing.expectEqual(2, first[0].count);
        try std.testing.expectEqualStrings("a/1.zig", first[0].example.source);
        try std.testing.expectEqualStrings("a", first[2].to);
        try std.testing.expectEqualStrings("d", result.cycles[1].witness[1].to);
        std.mem.reverse(audit.Input, &input);
    }
}
