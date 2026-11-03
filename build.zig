const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const module = b.addModule("source_audit", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize });
    const tests = b.addTest(.{ .root_module = module });
    const run_tests = b.addRunArtifact(tests);
    run_tests.has_side_effects = true;
    const test_step = b.step("test", "Run metrics, graph, ownership and configured-rule tests");
    test_step.dependOn(&run_tests.step);
    const cli = b.addExecutable(.{ .name = "zig-source-audit", .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    b.installArtifact(cli);
    b.step("check", "Compile the source-audit CLI").dependOn(&cli.step);
    const run = b.addRunArtifact(cli);
    run.addPassthruArgs();
    run.has_side_effects = true;
    b.step("run", "Analyze a selected source tree").dependOn(&run.step);
    const cli_options = b.addOptions();
    cli_options.addOptionPath("cli", cli.getEmittedBin());
    const cli_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests/cli.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    cli_tests.root_module.addOptions("test_options", cli_options);
    const run_cli_tests = b.addRunArtifact(cli_tests);
    run_cli_tests.has_side_effects = true;
    test_step.dependOn(&run_cli_tests.step);
}
