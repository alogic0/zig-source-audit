//! Project a file graph onto caller-defined domains. Every hop retains a
//! concrete import as evidence, even when different files enter and leave a domain.
const std = @import("std");
const imports = @import("import_graph.zig");
const validPath = @import("root.zig").validPath;
const A = std.mem.Allocator;
const Text = []const u8;

pub const Domain = struct { name: Text, root: Text };
pub const Permission = struct {
    source: Text,
    target: Text,
    /// A nonempty explanation marks this exact edge as a temporary exception.
    exception: ?Text = null,

    fn order(x: Permission, y: Permission) std.math.Order {
        return switch (std.mem.order(u8, x.source, y.source)) {
            .eq => std.mem.order(u8, x.target, y.target),
            else => |v| v,
        };
    }
    fn less(_: void, x: Permission, y: Permission) bool {
        return order(x, y) == .lt;
    }
};
pub const Policy = struct {
    domains: []const Domain,
    /// Omit for observation only. An empty list disallows every crossing.
    permissions: ?[]const Permission = null,
    forbid_cycles: bool = false,
};
pub const Edge = struct { source: Text, target: Text };
pub const Pair = struct { from: Text, to: Text, count: usize, example: Edge };
pub const Cycle = struct { members: []const Text, witness: []const Pair };
pub const Violation = struct {
    kind: enum { unapproved_import, stale_permission, stale_exception, unresolved_import, unmapped_module },
    source: Text,
    target: Text,
    exception: ?Text = null,
};
pub const Result = struct {
    domains: []const Text,
    pairs: []const Pair,
    cycles: []const Cycle,
    approved: usize,
    exceptions: []const Permission,
    violations: []const Violation,
    failed: bool,
};

fn equal(x: Text, y: Text) bool {
    return std.mem.eql(u8, x, y);
}

fn owner(roots: std.StringHashMap(usize), path: Text) !usize {
    var segment = path;
    while (true) {
        if (roots.get(segment)) |id| return id;
        segment = std.fs.path.dirnamePosix(segment) orelse break;
    }
    return roots.get(".") orelse error.UnassignedSource;
}

const Crossing = struct {
    from: usize,
    to: usize,
    edge: Edge,

    fn less(_: void, x: Crossing, y: Crossing) bool {
        if (x.from != y.from) return x.from < y.from;
        if (x.to != y.to) return x.to < y.to;
        if (!equal(x.edge.source, y.edge.source)) return std.mem.lessThan(u8, x.edge.source, y.edge.source);
        return std.mem.lessThan(u8, x.edge.target, y.edge.target);
    }
};

/// The graph must outlive the result. Use a report arena for all allocations.
pub fn evaluate(a: A, files: imports.Graph, policy: Policy) !Result {
    if (policy.domains.len == 0) return error.EmptyDomains;
    const domains = try a.dupe(Domain, policy.domains);
    std.mem.sort(Domain, domains, {}, struct {
        fn less(_: void, x: Domain, y: Domain) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    const names = try a.alloc(Text, domains.len);
    var roots = std.StringHashMap(usize).init(a);
    defer roots.deinit();
    for (domains, 0..) |domain, i| {
        if (std.mem.trim(u8, domain.name, " \r\n\t").len == 0 or
            (!equal(domain.root, ".") and !validPath(domain.root))) return error.InvalidDomain;
        if (i > 0 and equal(domain.name, names[i - 1])) return error.DuplicateDomain;
        const slot = try roots.getOrPut(domain.root);
        if (slot.found_existing) return error.DuplicateDomainRoot;
        slot.value_ptr.* = i;
        names[i] = try a.dupe(u8, domain.name);
    }
    const owners = try a.alloc(usize, files.entries.len);
    for (files.entries, owners) |file, *id| id.* = try owner(roots, file.path);

    const permissions = try a.dupe(Permission, policy.permissions orelse &.{});
    std.mem.sort(Permission, permissions, {}, Permission.less);
    const used = try a.alloc(bool, permissions.len);
    @memset(used, false);
    for (permissions, 0..) |*p, i| {
        if (!validPath(p.source) or !validPath(p.target)) return error.InvalidPermission;
        if (i > 0 and Permission.order(permissions[i - 1], p.*) == .eq) return error.DuplicatePermission;
        p.source = try a.dupe(u8, p.source);
        p.target = try a.dupe(u8, p.target);
        if (p.exception) |reason| {
            if (std.mem.trim(u8, reason, " \r\n\t").len == 0) return error.EmptyException;
            p.exception = try a.dupe(u8, reason);
        }
    }

    var crossings: std.ArrayList(Crossing) = .empty;
    var violations: std.ArrayList(Violation) = .empty;
    if (policy.permissions != null) {
        for (files.unmapped) |module| {
            try violations.append(a, .{ .kind = .unmapped_module, .source = module.source, .target = module.name });
        }
    }
    for (files.entries, owners) |file, from| {
        if (policy.permissions != null) {
            for (file.unresolved) |problem| {
                try violations.append(a, .{ .kind = .unresolved_import, .source = file.path, .target = problem.name });
            }
        }
        for (file.dependencies) |target| {
            const to = owners[files.index.get(target) orelse continue];
            if (from != to) try crossings.append(a, .{ .from = from, .to = to, .edge = .{ .source = file.path, .target = target } });
        }
    }
    std.mem.sort(Crossing, crossings.items, {}, Crossing.less);
    var pairs: std.ArrayList(Pair) = .empty;
    for (crossings.items) |crossing| {
        const from = names[crossing.from];
        const to = names[crossing.to];
        const edge = crossing.edge;
        if (pairs.items.len == 0 or !equal(pairs.items[pairs.items.len - 1].from, from) or
            !equal(pairs.items[pairs.items.len - 1].to, to))
        {
            try pairs.append(a, .{ .from = from, .to = to, .count = 0, .example = edge });
        }
        pairs.items[pairs.items.len - 1].count += 1;
        if (policy.permissions != null) {
            const key = Permission{ .source = edge.source, .target = edge.target };
            if (std.sort.binarySearch(Permission, permissions, key, Permission.order)) |i| {
                used[i] = true;
            } else try violations.append(a, .{ .kind = .unapproved_import, .source = edge.source, .target = edge.target });
        }
    }
    var approved: usize = 0;
    var exceptions: std.ArrayList(Permission) = .empty;
    for (permissions, used) |permission, found| {
        if (!found) {
            try violations.append(a, .{
                .kind = if (permission.exception == null) .stale_permission else .stale_exception,
                .source = permission.source,
                .target = permission.target,
                .exception = permission.exception,
            });
        } else if (permission.exception != null) {
            try exceptions.append(a, permission);
        } else approved += 1;
    }
    const cycles = try domainCycles(a, names, pairs.items);
    return .{
        .domains = names,
        .pairs = pairs.items,
        .cycles = cycles,
        .approved = approved,
        .exceptions = exceptions.items,
        .violations = violations.items,
        .failed = violations.items.len > 0 or (policy.forbid_cycles and cycles.len > 0),
    };
}

// Both names and pairs are sorted. Reuse the file graph's iterative SCC
// traversal, then find one shortest loop through each group's first member.
fn domainCycles(a: A, names: []const Text, pairs: []const Pair) ![]const Cycle {
    var graph = imports.Graph{
        .entries = try a.alloc(imports.Entry, names.len),
        .index = .init(a),
        .cycles = &.{},
    };
    defer graph.index.deinit();
    const offsets = try a.alloc(usize, names.len);
    const targets = try a.alloc(Text, pairs.len);
    var cursor: usize = 0;
    for (names, 0..) |name, i| {
        try graph.index.putNoClobber(name, i);
        offsets[i] = cursor;
        while (cursor < pairs.len and equal(pairs[cursor].from, name)) : (cursor += 1) {
            targets[cursor] = pairs[cursor].to;
        }
        graph.entries[i] = .{ .path = name, .dependencies = targets[offsets[i]..cursor], .modules = &.{}, .unresolved = &.{} };
    }
    graph.cycles = try imports.findCycles(a, &graph);
    const cycles = try a.alloc(Cycle, graph.cycles.len);
    const previous = try a.alloc(?usize, names.len);
    @memset(previous, null);
    var pending: std.ArrayList(usize) = .empty;
    for (graph.cycles, 0..) |members, group| {
        const start = graph.index.get(members[0]).?;
        pending.clearRetainingCapacity();
        try pending.append(a, start);
        cursor = 0;
        // Components are disjoint, so prior searches never mark these nodes.
        search: while (cursor < pending.items.len) : (cursor += 1) {
            const i = pending.items[cursor];
            for (graph.entries[i].dependencies, offsets[i]..) |name, edge| {
                const target = graph.index.get(name).?;
                if (graph.entries[target].cycle != group or previous[target] != null) continue;
                previous[target] = edge;
                if (target == start) break :search;
                try pending.append(a, target);
            }
        }
        var witness: std.ArrayList(Pair) = .empty;
        var node = start;
        while (true) {
            const pair = pairs[previous[node].?];
            try witness.append(a, pair);
            node = graph.index.get(pair.from).?;
            if (node == start) break;
        }
        std.mem.reverse(Pair, witness.items);
        cycles[group] = .{ .members = members, .witness = witness.items };
    }
    return cycles;
}
