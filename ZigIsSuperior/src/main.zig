const std = @import("std");
const zigimg = @import("zigimg");

const MAX_DEPTH: u32 = 8;
const COMPRESSION_THRESHOLD: f32 = 20.0;
const MIN_REGION_SIZE: u32 = 2;

const Color = struct {
    r: u8,
    g: u8,
    b: u8,
};

const MeanColor = struct {
    r: f32,
    g: f32,
    b: f32,

    fn toColor(self: MeanColor) Color {
        return .{
            .r = @intFromFloat(@round(std.math.clamp(self.r, 0, 255))),
            .g = @intFromFloat(@round(std.math.clamp(self.g, 0, 255))),
            .b = @intFromFloat(@round(std.math.clamp(self.b, 0, 255))),
        };
    }
};

const QuadNode = struct {
    x: u32,
    y: u32,
    size: u32,
    level: u32,
    mean_color: MeanColor,
    children: [4]?*QuadNode,

    fn isLeaf(self: *const QuadNode) bool {
        return self.children[0] == null;
    }
};

const Args = struct {
    image_path: []const u8,
    output_path: ?[]const u8 = null,
    max_depth: u32 = MAX_DEPTH,
    threshold: f32 = COMPRESSION_THRESHOLD,
    min_size: u32 = MIN_REGION_SIZE,
};

fn usage() void {
    std.debug.print(
        \\Usage:
        \\  quadtree-compress <image> [-o output.png] [--max-depth N] [--threshold N] [--min-size N]
        \\
    , .{});
}

fn parseArgs(allocator: std.mem.Allocator) !Args {
    var it = try std.process.argsWithAllocator(allocator);
    defer it.deinit();

    _ = it.next();

    const image_path = it.next() orelse {
        usage();
        return error.MissingImagePath;
    };

    var args = Args{
        .image_path = image_path,
    };

    while (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
            args.output_path = it.next() orelse return error.MissingOutputPath;
        } else if (std.mem.eql(u8, arg, "--max-depth")) {
            args.max_depth = try std.fmt.parseInt(u32, it.next() orelse return error.MissingValue, 10);
        } else if (std.mem.eql(u8, arg, "--threshold")) {
            args.threshold = try std.fmt.parseFloat(f32, it.next() orelse return error.MissingValue);
        } else if (std.mem.eql(u8, arg, "--min-size")) {
            args.min_size = try std.fmt.parseInt(u32, it.next() orelse return error.MissingValue, 10);
        } else {
            std.debug.print("Unknown argument: {s}\n", .{arg});
            return error.UnknownArgument;
        }
    }

    return args;
}

fn nextLowerPowerOfTwo(n: u32) u32 {
    var p: u32 = 1;
    while (p * 2 <= n) {
        p *= 2;
    }
    return p;
}

fn defaultOutputPath(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const dot = std.mem.lastIndexOfScalar(u8, input, '.') orelse input.len;
    return std.fmt.allocPrint(allocator, "{s}_compressed.png", .{input[0..dot]});
}

fn squareOutputPath(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const dot = std.mem.lastIndexOfScalar(u8, input, '.') orelse input.len;
    return std.fmt.allocPrint(allocator, "{s}_square.png", .{input[0..dot]});
}

fn getPixelRgb(pixels: []const zigimg.color.Rgb24, width: u32, x: u32, y: u32) Color {
    const p = pixels[@as(usize, y) * width + x];
    return .{ .r = p.r, .g = p.g, .b = p.b };
}

fn setPixelRgb(pixels: []zigimg.color.Rgb24, width: u32, x: u32, y: u32, color: Color) void {
    pixels[@as(usize, y) * width + x] = .{
        .r = color.r,
        .g = color.g,
        .b = color.b,
    };
}

fn meanColor(pixels: []const zigimg.color.Rgb24, width: u32, x: u32, y: u32, size: u32) MeanColor {
    var r_sum: u64 = 0;
    var g_sum: u64 = 0;
    var b_sum: u64 = 0;

    var yy: u32 = y;
    while (yy < y + size) : (yy += 1) {
        var xx: u32 = x;
        while (xx < x + size) : (xx += 1) {
            const c = getPixelRgb(pixels, width, xx, yy);
            r_sum += c.r;
            g_sum += c.g;
            b_sum += c.b;
        }
    }

    const count: f32 = @floatFromInt(size * size);

    return .{
        .r = @as(f32, @floatFromInt(r_sum)) / count,
        .g = @as(f32, @floatFromInt(g_sum)) / count,
        .b = @as(f32, @floatFromInt(b_sum)) / count,
    };
}

fn regionError(pixels: []const zigimg.color.Rgb24, width: u32, x: u32, y: u32, size: u32, mean: MeanColor) f32 {
    var max_error: f32 = 0;

    var yy: u32 = y;
    while (yy < y + size) : (yy += 1) {
        var xx: u32 = x;
        while (xx < x + size) : (xx += 1) {
            const c = getPixelRgb(pixels, width, xx, yy);

            max_error = @max(max_error, @abs(@as(f32, @floatFromInt(c.r)) - mean.r));
            max_error = @max(max_error, @abs(@as(f32, @floatFromInt(c.g)) - mean.g));
            max_error = @max(max_error, @abs(@as(f32, @floatFromInt(c.b)) - mean.b));
        }
    }

    return max_error;
}

fn buildQuadtree(
    allocator: std.mem.Allocator,
    pixels: []const zigimg.color.Rgb24,
    width: u32,
    x: u32,
    y: u32,
    size: u32,
    level: u32,
    max_depth: u32,
    threshold: f32,
    min_size: u32,
) !*QuadNode {
    const mean = meanColor(pixels, width, x, y, size);
    const err = regionError(pixels, width, x, y, size, mean);

    var node = try allocator.create(QuadNode);
    node.* = .{
        .x = x,
        .y = y,
        .size = size,
        .level = level,
        .mean_color = mean,
        .children = .{ null, null, null, null },
    };

    const should_stop =
        level >= max_depth or
        size <= min_size or
        err <= threshold;

    if (should_stop) {
        return node;
    }

    const half = size / 2;

    node.children[0] = try buildQuadtree(allocator, pixels, width, x, y, half, level + 1, max_depth, threshold, min_size);
    node.children[1] = try buildQuadtree(allocator, pixels, width, x + half, y, half, level + 1, max_depth, threshold, min_size);
    node.children[2] = try buildQuadtree(allocator, pixels, width, x, y + half, half, level + 1, max_depth, threshold, min_size);
    node.children[3] = try buildQuadtree(allocator, pixels, width, x + half, y + half, half, level + 1, max_depth, threshold, min_size);

    return node;
}

fn renderNode(node: *const QuadNode, output: []zigimg.color.Rgb24, width: u32, leaf_count: *usize) void {
    if (node.isLeaf()) {
        leaf_count.* += 1;
        const color = node.mean_color.toColor();

        var yy: u32 = node.y;
        while (yy < node.y + node.size) : (yy += 1) {
            var xx: u32 = node.x;
            while (xx < node.x + node.size) : (xx += 1) {
                setPixelRgb(output, width, xx, yy, color);
            }
        }

        return;
    }

    for (node.children) |maybe_child| {
        if (maybe_child) |child| {
            renderNode(child, output, width, leaf_count);
        }
    }
}

fn cropToSquarePowerOfTwo(
    allocator: std.mem.Allocator,
    image: *zigimg.Image,
) !struct { pixels: []zigimg.color.Rgb24, size: u32 } {
    try image.convert(allocator, .rgb24);

    const width: u32 = @intCast(image.width);
    const height: u32 = @intCast(image.height);

    const side = @min(width, height);
    const power = nextLowerPowerOfTwo(side);

    const left = (width - side) / 2;
    const top = (height - side) / 2;

    const src = image.pixels.rgb24;
    const dst = try allocator.alloc(zigimg.color.Rgb24, @as(usize, power) * power);

    var y: u32 = 0;
    while (y < power) : (y += 1) {
        var x: u32 = 0;
        while (x < power) : (x += 1) {
            const src_x = left + (x * side) / power;
            const src_y = top + (y * side) / power;
            dst[@as(usize, y) * power + x] = src[@as(usize, src_y) * width + src_x];
        }
    }

    return .{ .pixels = dst, .size = power };
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    const args = try parseArgs(allocator);

    var read_buffer: [zigimg.io.DEFAULT_BUFFER_SIZE]u8 = undefined;
    var image = try zigimg.Image.fromFilePath(allocator, init.io, args.image_path, read_buffer[0..]);
    defer image.deinit(allocator);

    const square = try cropToSquarePowerOfTwo(allocator, &image);
    defer allocator.free(square.pixels);

    const square_path = try squareOutputPath(allocator, args.image_path);
    defer allocator.free(square_path);

    var square_image = try zigimg.Image.fromRawPixels(
        allocator,
        square.size,
        square.size,
        std.mem.sliceAsBytes(square.pixels),
        .rgb24,
    );
    defer square_image.deinit(allocator);

    var write_buffer_1: [zigimg.io.DEFAULT_BUFFER_SIZE]u8 = undefined;
    try square_image.writeToFilePath(allocator, init.io, square_path, write_buffer_1[0..], .{ .png = .{} });

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const tree = try buildQuadtree(
        arena.allocator(),
        square.pixels,
        square.size,
        0,
        0,
        square.size,
        0,
        args.max_depth,
        args.threshold,
        args.min_size,
    );

    const output_pixels = try allocator.alloc(zigimg.color.Rgb24, @as(usize, square.size) * square.size);
    defer allocator.free(output_pixels);

    var leaf_count: usize = 0;
    renderNode(tree, output_pixels, square.size, &leaf_count);

    var output_image = try zigimg.Image.fromRawPixels(
        allocator,
        square.size,
        square.size,
        std.mem.sliceAsBytes(output_pixels),
        .rgb24,
    );
    defer output_image.deinit(allocator);

    const out_path = if (args.output_path) |p|
        p
    else
        try defaultOutputPath(allocator, args.image_path);

    defer if (args.output_path == null) allocator.free(out_path);

    var write_buffer_2: [zigimg.io.DEFAULT_BUFFER_SIZE]u8 = undefined;
    try output_image.writeToFilePath(allocator, init.io, out_path, write_buffer_2[0..], .{ .png = .{} });

    std.debug.print("Saved compressed image to {s} ({d} leaf nodes)\n", .{ out_path, leaf_count });
}