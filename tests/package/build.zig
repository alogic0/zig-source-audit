const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const module = b.dependency("source_audit", .{ .target = target, .optimize = optimize }).module("source_audit");
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "source_audit", .module = module }},
    }) });
    const run = b.addRunArtifact(tests);
    run.has_side_effects = true;
    b.step("test", "Exercise the independent public package API").dependOn(&run.step);
}
