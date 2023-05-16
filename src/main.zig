const std = @import("std");
const types = @import("types.zig");
const classfile = @import("classfile.zig");

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    defer _ = gpa.deinit();

    const allocator = gpa.allocator();

    const stdout = std.io.getStdOut().writer();
    var file = try std.fs.cwd().openFile("HelloWorldApp.class", .{});
    defer file.close();

    const native_endian = @import("builtin").target.cpu.arch.endian();
    try stdout.print("\x1b[1mEndianess of the host is {}\x1B[0m\n", .{native_endian});
    try stdout.writeAll("\x1B[1mReading entire file into buffer of 4096 bytes...\x1B[0m\n");
    const file_content = try file.readToEndAlloc(allocator, 4096);
    defer allocator.free(file_content);
    var fbs = std.io.fixedBufferStream(file_content);

    try stdout.writeAll("\x1B[1mParsing class file from buffer into \"class_file\" struct...\x1B[0m\n");
    const class_file_parser = classfile.classFileParser(fbs.reader(), allocator);
    const class_file = try class_file_parser.parse();

    try stdout.writeAll("\x1B[1mFreeing our \"class_file\" struct...\x1B[0m\n");
    class_file.deinit(allocator);
}

test {
    std.testing.refAllDeclsRecursive(@This());
}
