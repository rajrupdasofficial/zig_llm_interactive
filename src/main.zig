const std = @import("std");

var llm_port: u16 = 8000;
var ws_port: u16 = 9000;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const ally = gpa.allocator();

    const args = try std.process.argsAlloc(ally);
    defer std.process.argsFree(ally, args);
    if (args.len > 1) llm_port = std.fmt.parseInt(u16, args[1], 10) catch 8000;
    if (args.len > 2) ws_port = std.fmt.parseInt(u16, args[2], 10) catch 9000;

    const addr = try std.net.Address.parseIp("127.0.0.1", ws_port);
    var listener = try addr.listen(.{ .reuse_address = true });
    defer listener.deinit();

    std.log.info("LLM  -> http://127.0.0.1:{d}", .{llm_port});
    std.log.info("WS   -> ws://127.0.0.1:{d}", .{ws_port});

    while (true) {
        const conn = listener.accept() catch continue;
        const t = try std.Thread.spawn(.{}, clientThread, .{ ally, conn });
        t.detach();
    }
}

fn clientThread(ally: std.mem.Allocator, conn: std.net.Server.Connection) void {
    defer conn.stream.close();
    var arena = std.heap.ArenaAllocator.init(ally);
    defer arena.deinit();
    const a = arena.allocator();

    wsHandshake(conn.stream, a) catch return;
    std.log.info("client connected", .{});

    while (true) {
        const frame = wsRecv(conn.stream, a) catch return;
        switch (frame.op) {
            0x1 => {
                const text = std.mem.trim(u8, frame.data, " \t\n\r");
                if (text.len == 0) continue;
                std.log.info("user: {s}", .{text});
                callLlm(conn.stream, a, text) catch |err| {
                    std.log.err("llm error: {}", .{err});
                    wsSend(conn.stream, "[ERROR] LLM unreachable") catch {};
                };
            },
            0x8 => return,
            0x9 => wsSendRaw(conn.stream, 0xA, frame.data) catch {},
            else => {},
        }
    }
}

fn wsHandshake(s: std.net.Stream, a: std.mem.Allocator) !void {
    var buf: [4096]u8 = undefined;
    var n: usize = 0;
    while (std.mem.indexOf(u8, buf[0..n], "\r\n\r\n") == null) {
        const r = try s.read(buf[n..]);
        if (r == 0) return error.EOF;
        n += r;
    }
    const hdr = "Sec-WebSocket-Key: ";
    const ks = (std.mem.indexOf(u8, buf[0..n], hdr) orelse return error.NoKey) + hdr.len;
    const ke = std.mem.indexOfPos(u8, buf[0..n], ks, "\r\n") orelse return error.NoKey;
    const key = buf[ks..ke];
    const magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
    const cat = try std.fmt.allocPrint(a, "{s}{s}", .{ key, magic });
    var sha: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(cat, &sha, .{});
    const enc = std.base64.standard.Encoder;
    const out_len = enc.calcSize(sha.len);
    const b64 = try a.alloc(u8, out_len);
    _ = enc.encode(b64, &sha);
    const resp = try std.fmt.allocPrint(a, "HTTP/1.1 101 Switching Protocols\r\n" ++
        "Upgrade: websocket\r\nConnection: Upgrade\r\n" ++
        "Sec-WebSocket-Accept: {s}\r\n\r\n", .{b64});
    try s.writeAll(resp);
}

const Frame = struct { op: u8, data: []u8 };

fn wsRecv(s: std.net.Stream, a: std.mem.Allocator) !Frame {
    var h: [2]u8 = undefined;
    try readAll(s, &h);
    const op = h[0] & 0x0F;
    const masked = (h[1] & 0x80) != 0;
    var plen = @as(u64, h[1] & 0x7F);
    if (plen == 126) {
        var e: [2]u8 = undefined;
        try readAll(s, &e);
        plen = (@as(u64, e[0]) << 8) | e[1];
    } else if (plen == 127) {
        var e: [8]u8 = undefined;
        try readAll(s, &e);
        plen = 0;
        for (e) |b| plen = (plen << 8) | b;
    }
    var mask: [4]u8 = .{ 0, 0, 0, 0 };
    if (masked) try readAll(s, &mask);
    const data = try a.alloc(u8, plen);
    try readAll(s, data);
    if (masked) {
        for (data, 0..) |*b, i| b.* ^= mask[i % 4];
    }
    return .{ .op = op, .data = data };
}

fn wsSend(s: std.net.Stream, text: []const u8) !void {
    try wsSendRaw(s, 0x1, text);
}

fn wsSendRaw(s: std.net.Stream, op: u8, data: []const u8) !void {
    var hdr: [10]u8 = undefined;
    hdr[0] = 0x80 | op;
    var hlen: usize = 2;
    const n = data.len;
    if (n <= 125) {
        hdr[1] = @intCast(n);
    } else if (n <= 0xFFFF) {
        hdr[1] = 126;
        hdr[2] = @intCast(n >> 8);
        hdr[3] = @intCast(n & 0xFF);
        hlen = 4;
    } else {
        hdr[1] = 127;
        var i: usize = 0;
        while (i < 8) : (i += 1) hdr[2 + i] = @intCast((n >> @intCast(56 - i * 8)) & 0xFF);
        hlen = 10;
    }
    try s.writeAll(hdr[0..hlen]);
    try s.writeAll(data);
}

fn callLlm(s: std.net.Stream, a: std.mem.Allocator, user: []const u8) !void {
    const eu = try jsonEsc(a, user);
    const es = try jsonEsc(a, "You are a helpful AI assistant powered by IBM Granite.");

    const body = try std.fmt.allocPrint(a,
        \\{{"model":"granite-4.0-micro","messages":[{{"role":"system","content":"{s}"}},{{"role":"user","content":"{s}"}}],"max_tokens":2048,"temperature":0.7,"stream":true}}
    , .{ es, eu });

    const llm_addr = try std.net.Address.parseIp("127.0.0.1", llm_port);
    var tcp = try std.net.tcpConnectToAddress(llm_addr);
    defer tcp.close();

    const req = try std.fmt.allocPrint(a, "POST /v1/chat/completions HTTP/1.1\r\n" ++
        "Host: 127.0.0.1:{d}\r\n" ++
        "Content-Type: application/json\r\n" ++
        "Content-Length: {d}\r\n" ++
        "Accept: text/event-stream\r\n" ++
        "Connection: close\r\n" ++
        "\r\n{s}", .{ llm_port, body.len, body });
    try tcp.writeAll(req);

    // Read entire response into memory
    var resp_buf = std.ArrayListUnmanaged(u8){};
    var read_buf: [4096]u8 = undefined;
    while (true) {
        const n = tcp.read(&read_buf) catch break;
        if (n == 0) break;
        try resp_buf.appendSlice(a, read_buf[0..n]);
    }

    const resp = resp_buf.items;
    std.log.info("response bytes: {d}", .{resp.len});

    // Split headers / body
    const hend_idx = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse {
        try wsSend(s, "[ERROR] no HTTP headers");
        return;
    };
    const headers = resp[0..hend_idx];
    std.log.info("status: {s}", .{headers[0..@min(50, headers.len)]});

    if (std.mem.indexOf(u8, headers, "200") == null) {
        try wsSend(s, "[ERROR] LLM non-200");
        return;
    }

    var raw_body: []const u8 = resp[hend_idx + 4 ..];

    // Decode chunked encoding if present
    var decoded = std.ArrayListUnmanaged(u8){};
    if (std.mem.indexOf(u8, headers, "chunked") != null) {
        var pos: usize = 0;
        while (pos < raw_body.len) {
            const nl = std.mem.indexOfPos(u8, raw_body, pos, "\r\n") orelse break;
            const size_str = std.mem.trim(u8, raw_body[pos..nl], " \r\n");
            const chunk_size = std.fmt.parseInt(usize, size_str, 16) catch break;
            if (chunk_size == 0) break;
            pos = nl + 2;
            if (pos + chunk_size > raw_body.len) break;
            try decoded.appendSlice(a, raw_body[pos .. pos + chunk_size]);
            pos += chunk_size + 2;
        }
        raw_body = decoded.items;
    }

    std.log.info("body preview: {s}", .{raw_body[0..@min(400, raw_body.len)]});

    // Parse SSE line by line
    var line = std.ArrayListUnmanaged(u8){};
    var pos: usize = 0;

    outer: while (pos < raw_body.len) {
        const b = raw_body[pos];
        pos += 1;
        if (b == '\n') {
            const l = line.items;
            std.log.info("SSE: [{s}]", .{l});
            if (std.mem.startsWith(u8, l, "data: ")) {
                const d = std.mem.trim(u8, l[6..], " \r");
                if (std.mem.eql(u8, d, "[DONE]")) break :outer;
                if (try sseToken(a, d)) |tok| {
                    if (tok.len > 0) {
                        const safe = try jsonEsc(a, tok);
                        const msg = try std.fmt.allocPrint(a, "{{\"token\":\"{s}\"}}", .{safe});
                        std.log.info("sending: {s}", .{msg});
                        try wsSend(s, msg);
                    }
                }
            }
            line.clearRetainingCapacity();
        } else if (b != '\r') {
            try line.append(a, b);
        }
    }

    try wsSend(s, "{\"done\":true}");
    std.log.info("done streaming", .{});
}

fn sseToken(a: std.mem.Allocator, d: []const u8) !?[]const u8 {
    const k = "\"content\": \"";
    const si = (std.mem.indexOf(u8, d, k) orelse return null) + k.len;
    if (si >= d.len) return null;
    var out: [4096]u8 = undefined;
    var n: usize = 0;
    var i: usize = si;
    while (i < d.len and n < out.len) : (i += 1) {
        if (d[i] == '"') break;
        if (d[i] == '\\' and i + 1 < d.len) {
            i += 1;
            out[n] = switch (d[i]) {
                'n' => '\n',
                't' => '\t',
                'r' => '\r',
                '"' => '"',
                '\\' => '\\',
                else => d[i],
            };
        } else {
            out[n] = d[i];
        }
        n += 1;
    }
    return try a.dupe(u8, out[0..n]);
}

fn readAll(s: std.net.Stream, buf: []u8) !void {
    var n: usize = 0;
    while (n < buf.len) {
        const r = try s.read(buf[n..]);
        if (r == 0) return error.EOF;
        n += r;
    }
}

fn jsonEsc(a: std.mem.Allocator, s: []const u8) ![]u8 {
    var b = std.ArrayListUnmanaged(u8){};
    for (s) |c| switch (c) {
        '"' => try b.appendSlice(a, "\\\""),
        '\\' => try b.appendSlice(a, "\\\\"),
        '\n' => try b.appendSlice(a, "\\n"),
        '\r' => try b.appendSlice(a, "\\r"),
        '\t' => try b.appendSlice(a, "\\t"),
        else => try b.append(a, c),
    };
    return try b.toOwnedSlice(a);
}
