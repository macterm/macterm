//! `system.stats`: the counters of the CPU, the memory and the network of the
//! server's machine, for the CPU, Memory and Network cards of a remote
//! project. A client asks each 2 s, so the server reads them in its own
//! process: `/proc` and `/sys` on Linux, the calls of the app's readers on
//! macOS. No command runs.

const std = @import("std");
const builtin = @import("builtin");
const protocol = @import("protocol/protocol.zig");
const m = protocol.messages;
const server = @import("server.zig");
const peers = @import("peers.zig");
const lib_posix = @import("posix.zig");
const Server = server.Server;
const Peer = peers.Peer;

/// The most interfaces that a reply has.
const interfaces_max = 64;

pub fn reply(s: *Server, p: *Peer, re: u64) void {
    var list: [interfaces_max]m.InterfaceCounters = undefined;
    peers.reply(s, p.id, re, m.SystemStats, .{
        .time_ms = s.now(),
        .cpu = native.cpu(),
        .memory = native.memory(),
        .interfaces = list[0..native.interfaces(&list)],
    });
}

const native = switch (builtin.os.tag) {
    .linux => linux,
    .macos => macos,
    else => none,
};

const none = struct {
    fn cpu() ?m.CpuTicks {
        return null;
    }
    fn memory() ?m.MemoryUse {
        return null;
    }
    fn interfaces(_: []m.InterfaceCounters) usize {
        return 0;
    }
};

// ── Linux ───────────────────────────────────────────────────────────────────

const linux = struct {
    /// The `cpu` lines come first in `/proc/stat`: this holds those of more
    /// than 512 cores.
    var stat_buf: [64 * 1024]u8 = undefined;

    fn cpu() ?m.CpuTicks {
        return parseStat(read("/proc/stat", &stat_buf) orelse return null);
    }

    fn memory() ?m.MemoryUse {
        var buf: [8 * 1024]u8 = undefined;
        return parseMeminfo(read("/proc/meminfo", &buf) orelse return null);
    }

    fn interfaces(out: []m.InterfaceCounters) usize {
        var buf: [32 * 1024]u8 = undefined;
        const text = read("/proc/net/dev", &buf) orelse return 0;
        // A machine with hardware counts it alone: each other interface
        // (a bridge, a tunnel, the veth of a container) carries bytes that
        // the hardware counts too, or bytes that stay in the machine. A
        // container has no hardware, so its Ethernet interfaces count.
        var hardware = false;
        var names = NetDev.init(text);
        while (names.next()) |line| {
            if (has(line.name, "device")) hardware = true;
        }
        var count: usize = 0;
        var lines = NetDev.init(text);
        while (lines.next()) |line| {
            if (count == out.len) break;
            if (!countedPort(port(line.name), hardware)) continue;
            var buf_index: [32]u8 = undefined;
            const index = attribute(line.name, "ifindex", &buf_index) orelse continue;
            out[count] = line.counters;
            out[count].index = std.fmt.parseInt(u32, index, 10) catch continue;
            count += 1;
        }
        return count;
    }

    fn port(name: []const u8) Port {
        var buf: [32]u8 = undefined;
        return .{
            .device = has(name, "device"),
            .under_device = has(name, "master/device"),
            // 1 is Ethernet: not loopback, and not a tunnel.
            .ethernet = std.mem.eql(u8, attribute(name, "type", &buf) orelse "", "1"),
            .made_by_kernel = has(name, "bridge") or has(name, "bonding") or has(name, "tun_flags"),
        };
    }

    fn has(name: []const u8, entry: []const u8) bool {
        var path: [160]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&path, "/sys/class/net/{s}/{s}", .{ name, entry }, 0) catch return false;
        return std.c.access(z, std.c.F_OK) == 0;
    }

    fn attribute(name: []const u8, entry: []const u8, buf: []u8) ?[]const u8 {
        var path: [160]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&path, "/sys/class/net/{s}/{s}", .{ name, entry }, 0) catch return null;
        return std.mem.trimEnd(u8, read(z, buf) orelse return null, "\n");
    }

    /// The text of a file of the kernel, as much as `buf` holds.
    fn read(path: [*:0]const u8, buf: []u8) ?[]const u8 {
        const fd = std.c.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
        if (fd < 0) return null;
        defer _ = std.c.close(fd);
        var length: usize = 0;
        while (length < buf.len) {
            const n = lib_posix.read(fd, buf[length..]) catch return null;
            if (n == 0) break;
            length += n;
        }
        return buf[0..length];
    }
};

/// What `/sys/class/net/<name>` says of an interface.
const Port = struct {
    device: bool = false,
    under_device: bool = false,
    ethernet: bool = true,
    made_by_kernel: bool = false,
};

/// Whether a Linux interface counts. `hardware` is true when the machine has
/// an interface with a device.
fn countedPort(port: Port, hardware: bool) bool {
    // A device under another device (the virtual function of a cloud
    // network card) counts in its master.
    if (hardware) return port.device and !port.under_device;
    return port.ethernet and !port.made_by_kernel;
}

/// The ticks in the `cpu<n>` lines of `/proc/stat`: user, nice, system, idle,
/// iowait, irq, softirq, steal. Guest time is in user and nice already.
fn parseStat(text: []const u8) ?m.CpuTicks {
    var ticks: m.CpuTicks = .{ .cores = 0, .busy = 0, .total = 0 };
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len < 4 or !std.mem.startsWith(u8, line, "cpu") or !std.ascii.isDigit(line[3])) continue;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        _ = words.next();
        var column: usize = 0;
        while (words.next()) |word| : (column += 1) {
            if (column == 8) break;
            const value = std.fmt.parseInt(u64, word, 10) catch return null;
            ticks.total +|= value;
            // idle and iowait are the ticks with no work.
            if (column != 3 and column != 4) ticks.busy +|= value;
        }
        ticks.cores += 1;
    }
    return if (ticks.cores > 0) ticks else null;
}

/// The memory of `/proc/meminfo`, in bytes. Used is MemTotal less
/// MemAvailable: what a new program cannot get. A file cache that the kernel
/// can drop is not used memory.
fn parseMeminfo(text: []const u8) ?m.MemoryUse {
    var total: ?u64 = null;
    var available: ?u64 = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const key = words.next() orelse continue;
        const kib = std.fmt.parseInt(u64, words.next() orelse continue, 10) catch continue;
        if (std.mem.eql(u8, key, "MemTotal:")) total = kib *| 1024;
        if (std.mem.eql(u8, key, "MemAvailable:")) available = kib *| 1024;
    }
    const all = total orelse return null;
    return .{ .total = all, .used = all -| (available orelse return null) };
}

/// The interface lines of `/proc/net/dev`, after its two header lines.
const NetDev = struct {
    lines: std.mem.SplitIterator(u8, .scalar),

    const Line = struct { name: []const u8, counters: m.InterfaceCounters };

    fn init(text: []const u8) NetDev {
        return .{ .lines = std.mem.splitScalar(u8, text, '\n') };
    }

    fn next(self: *NetDev) ?Line {
        while (self.lines.next()) |line| {
            // Only an interface line has a colon.
            const colon = std.mem.findScalar(u8, line, ':') orelse continue;
            const name = std.mem.trim(u8, line[0..colon], " ");
            if (name.len == 0 or name.len > 64) continue;
            var values: [10]u64 = undefined;
            var words = std.mem.tokenizeScalar(u8, line[colon + 1 ..], ' ');
            var count: usize = 0;
            while (words.next()) |word| {
                if (count == values.len) break;
                values[count] = std.fmt.parseInt(u64, word, 10) catch break;
                count += 1;
            }
            if (count < values.len) continue;
            // Received: bytes, packets, then six more. Sent: bytes, packets.
            return .{ .name = name, .counters = .{
                .index = 0,
                .received = values[0],
                .packets_in = values[1],
                .sent = values[8],
                .packets_out = values[9],
            } };
        }
        return null;
    }
};

// ── macOS ───────────────────────────────────────────────────────────────────

const macos = struct {
    extern "c" fn mach_host_self() u32;
    extern "c" fn host_processor_info(host: u32, flavor: c_int, count: *u32, info: *[*]u32, info_count: *u32) c_int;
    extern "c" fn host_statistics64(host: u32, flavor: c_int, info: [*]u32, count: *u32) c_int;
    extern "c" fn host_page_size(host: u32, size: *usize) c_int;
    extern "c" fn vm_deallocate(task: u32, address: usize, size: usize) c_int;
    extern "c" var mach_task_self_: u32;
    extern "c" fn sysctl(name: [*]c_int, namelen: c_uint, oldp: ?*anyopaque, oldlenp: *usize, newp: ?*anyopaque, newlen: usize) c_int;
    extern "c" fn sysctlbyname(name: [*:0]const u8, oldp: ?*anyopaque, oldlenp: *usize, newp: ?*anyopaque, newlen: usize) c_int;
    extern "c" fn if_indextoname(index: c_uint, name: [*]u8) ?[*:0]u8;

    /// The host port, taken one time: each `mach_host_self` adds a reference.
    var port: u32 = 0;

    fn host() u32 {
        if (port == 0) port = mach_host_self();
        return port;
    }

    const processor_cpu_load_info = 2;
    const host_vm_info64 = 4;
    /// The words of `vm_statistics64` of the newest SDK. An older kernel
    /// fills fewer.
    const vm_words = 104;

    fn cpu() ?m.CpuTicks {
        var cores: u32 = 0;
        var info: [*]u32 = undefined;
        var words: u32 = 0;
        if (host_processor_info(host(), processor_cpu_load_info, &cores, &info, &words) != 0) return null;
        defer _ = vm_deallocate(mach_task_self_, @intFromPtr(info), @as(usize, words) * @sizeOf(u32));
        var ticks: m.CpuTicks = .{ .cores = cores, .busy = 0, .total = 0 };
        // The states of a core: user, system, idle, nice.
        for (0..cores) |core| {
            const state = info[core * 4 ..][0..4];
            const busy = @as(u64, state[0]) + state[1] + state[3];
            ticks.busy += busy;
            ticks.total += busy + state[2];
        }
        return if (cores > 0) ticks else null;
    }

    fn memory() ?m.MemoryUse {
        var total: u64 = 0;
        var size: usize = @sizeOf(u64);
        if (sysctlbyname("hw.memsize", &total, &size, null, 0) != 0) return null;
        var stats = std.mem.zeroes([vm_words]u32);
        var words: u32 = vm_words;
        if (host_statistics64(host(), host_vm_info64, &stats, &words) != 0) return null;
        var page: usize = 0;
        if (host_page_size(host(), &page) != 0) return null;
        // The offsets of `vm_statistics64`, in words.
        const wired: u64 = stats[3];
        const purgeable: u64 = stats[22];
        const compressed: u64 = stats[32];
        const internal: u64 = stats[35];
        // As the app's `MemoryReader`.
        return .{ .total = total, .used = ((internal -| purgeable) + wired + compressed) * page };
    }

    /// `NET_RT_IFLIST2`: a list of messages, each with its length first.
    fn interfaces(out: []m.InterfaceCounters) usize {
        const ctl_net = 4;
        const pf_route = 17;
        const net_rt_iflist2 = 6;
        const rtm_ifinfo2 = 0x12;
        // `struct if_msghdr2`, whose `if_data64` starts at byte 32.
        const header_size = 160;
        var mib = [_]c_int{ ctl_net, pf_route, 0, 0, net_rt_iflist2, 0 };
        var buf: [64 * 1024]u8 = undefined;
        var length: usize = buf.len;
        if (sysctl(&mib, mib.len, &buf, &length, null, 0) != 0) return 0;
        var offset: usize = 0;
        var count: usize = 0;
        while (offset + 4 <= length and count < out.len) {
            const size = std.mem.readInt(u16, buf[offset..][0..2], .native);
            if (size == 0) break;
            const message = buf[offset..@min(offset + size, length)];
            offset += size;
            if (message.len < header_size or message[3] != rtm_ifinfo2) continue;
            const index = std.mem.readInt(u16, message[12..14], .native);
            var name_buf: [16]u8 = undefined;
            const name = std.mem.span(if_indextoname(index, &name_buf) orelse continue);
            if (!counted(name)) continue;
            out[count] = .{
                .index = index,
                .packets_in = std.mem.readInt(u64, message[56..64], .native),
                .packets_out = std.mem.readInt(u64, message[72..80], .native),
                .received = std.mem.readInt(u64, message[96..104], .native),
                .sent = std.mem.readInt(u64, message[104..112], .native),
            };
            count += 1;
        }
        return count;
    }

    /// The Ethernet and Wi-Fi ports (`en`) and the peer-to-peer Wi-Fi: not
    /// loopback, a bridge, a tunnel or the interface of a VM, whose bytes a
    /// port counts too.
    fn counted(name: []const u8) bool {
        for ([_][]const u8{ "en", "awdl", "llw" }) |prefix| {
            if (std.mem.startsWith(u8, name, prefix) and name.len > prefix.len and std.ascii.isDigit(name[prefix.len])) return true;
        }
        return false;
    }
};

test "the cpu lines of /proc/stat" {
    const text =
        \\cpu  30 2 20 160 10 2 4 2 9 0
        \\cpu0 10 1 10 80 5 1 2 1 5 0
        \\cpu1 20 1 10 80 5 1 2 1 4 0
        \\intr 1 2 3
        \\
    ;
    const ticks = parseStat(text).?;
    try std.testing.expectEqual(@as(u32, 2), ticks.cores);
    try std.testing.expectEqual(@as(u64, 60), ticks.busy);
    try std.testing.expectEqual(@as(u64, 230), ticks.total);
    try std.testing.expect(parseStat("intr 1\n") == null);
}

test "used memory is MemTotal less MemAvailable" {
    const text = "MemTotal:       2000 kB\nMemFree:  100 kB\nMemAvailable:    500 kB\n";
    const use = parseMeminfo(text).?;
    try std.testing.expectEqual(@as(u64, 2000 * 1024), use.total);
    try std.testing.expectEqual(@as(u64, 1500 * 1024), use.used);
    try std.testing.expect(parseMeminfo("MemTotal: 2000 kB\n") == null);
}

test "the interfaces of /proc/net/dev" {
    const text =
        \\Inter-|   Receive                            |  Transmit
        \\ face |bytes    packets errs drop fifo frame compressed multicast|bytes packets errs
        \\    lo: 10 1 0 0 0 0 0 0 10 1 0 0 0 0 0 0
        \\  eth0:123456 100 0 0 0 0 0 0 654 7 0 0 0 0 0 0
        \\
    ;
    var lines = NetDev.init(text);
    try std.testing.expectEqualStrings("lo", lines.next().?.name);
    const eth = lines.next().?;
    try std.testing.expectEqualStrings("eth0", eth.name);
    try std.testing.expectEqual(@as(u64, 123456), eth.counters.received);
    try std.testing.expectEqual(@as(u64, 100), eth.counters.packets_in);
    try std.testing.expectEqual(@as(u64, 654), eth.counters.sent);
    try std.testing.expectEqual(@as(u64, 7), eth.counters.packets_out);
    try std.testing.expect(lines.next() == null);
}

test "a machine with hardware counts its devices alone" {
    try std.testing.expect(countedPort(.{ .device = true }, true));
    // A veth, a bridge or a tunnel next to the hardware.
    try std.testing.expect(!countedPort(.{}, true));
    // The virtual function under a cloud network card.
    try std.testing.expect(!countedPort(.{ .device = true, .under_device = true }, true));
}

test "a container counts its Ethernet interfaces" {
    try std.testing.expect(countedPort(.{}, false));
    try std.testing.expect(!countedPort(.{ .ethernet = false }, false));
    try std.testing.expect(!countedPort(.{ .made_by_kernel = true }, false));
}

test "a Mac counts its ports and the peer-to-peer Wi-Fi" {
    for ([_][]const u8{ "en0", "en12", "awdl0", "llw0" }) |name| try std.testing.expect(macos.counted(name));
    for ([_][]const u8{ "lo0", "bridge100", "utun3", "vmenet0", "en", "gif0" }) |name| try std.testing.expect(!macos.counted(name));
}

test "this machine has its counters" {
    if (builtin.os.tag != .linux and builtin.os.tag != .macos) return error.SkipZigTest;
    const ticks = native.cpu().?;
    try std.testing.expect(ticks.cores > 0 and ticks.busy <= ticks.total);
    const use = native.memory().?;
    try std.testing.expect(use.used > 0 and use.used <= use.total);
}
