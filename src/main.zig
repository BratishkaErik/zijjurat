const std = @import("std");

pub fn main() !void {
    const stdout = std.io.getStdOut().writer();
    try stdout.writeAll("\x1B[1m" ++ "Nothing is here...\n");
}
