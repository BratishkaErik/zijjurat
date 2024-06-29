const std = @import("std");
const types = @import("types.zig");
const classfile = @import("classfile.zig");

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    defer _ = gpa.deinit();

    const allocator = gpa.allocator();

    const stdout = std.io.getStdOut().writer();
    var file = try std.fs.cwd().openFile("Add.class", .{});
    defer file.close();

    const native_endian = @import("builtin").target.cpu.arch.endian();
    try stdout.print("\x1b[1mEndianess of the host is {}\x1b[0m\n", .{native_endian});
    try stdout.writeAll("\x1b[1mReading entire file into buffer of 4096 bytes...\x1b[0m\n");
    const file_content = try file.readToEndAlloc(allocator, 4096);
    defer allocator.free(file_content);
    var fbs = std.io.fixedBufferStream(file_content);

    try stdout.writeAll("\x1b[1mParsing class file from buffer into \"class_file\" struct...\x1b[0m\n");
    const class_file_parser = classfile.classFileParser(fbs.reader(), allocator);
    const class_file = try class_file_parser.parse();

    try stdout.writeAll("\x1b[1mParsing finished, analyzing...\x1b[0m\n");
    const constant_pool = class_file.constant_pool.slice();
    for (class_file.methods) |method| {
        for (method.attributes) |attribute| {
            try stdout.print("attribute = {}\n", .{attribute});
            const attribute_name = constant_pool.get(attribute.attribute_name_index - 1).CONSTANT_Utf8;
            if (std.mem.eql(u8, "Code", attribute_name)) {
                try stdout.print("Code = {any}\n", .{attribute.info});
                const code_data = .{
                    .max_stack = std.mem.bigToNative(u16, @as(u16, @bitCast(attribute.info[0..2].*))),
                    .max_locals = std.mem.bigToNative(u16, @as(u16, @bitCast(attribute.info[2..4].*))),
                    .code_length = std.mem.bigToNative(u32, @as(u32, @bitCast(attribute.info[4..8].*))),
                };
                try stdout.print("code_data = {}\n", .{code_data});
                const code = attribute.info[8..][0..code_data.code_length];
                try stdout.print("code = {any}\n", .{code});

                const exception_table_length = std.mem.bigToNative(u16, @as(u16, @bitCast(attribute.info[8..][code_data.code_length..][0..2].*)));
                try stdout.print("exception_table_length = {}\n", .{exception_table_length});
                const exception_table = if (exception_table_length == 1) .{
                    .start_pc = std.mem.bigToNative(u16, @as(u16, @bitCast(attribute.info[8..][code_data.code_length..][2..4].*))),
                    .end_pc = std.mem.bigToNative(u16, @as(u16, @bitCast(attribute.info[8..][code_data.code_length..][4..6].*))),
                    .handler_pc = std.mem.bigToNative(u16, @as(u16, @bitCast(attribute.info[8..][code_data.code_length..][6..8].*))),
                    .catch_type = std.mem.bigToNative(u16, @as(u16, @bitCast(attribute.info[8..][code_data.code_length..][8..10].*))),
                } else null;
                try stdout.print("exception_table = {?}\n", .{exception_table});

                const attributes_count = if (exception_table_length == 0)
                    std.mem.bigToNative(u16, @as(u16, @bitCast(attribute.info[8..][code_data.code_length..][2..4].*)))
                else
                    std.mem.bigToNative(u16, @as(u16, @bitCast(attribute.info[8..][code_data.code_length..][exception_table_length..][0..2].*)));
                try stdout.print("attributes_count = {}\n", .{attributes_count});

                //var attributes = try std.ArrayList(classfile.ClassFile.AttributeInfo).initCapacity(allocator, attributes_count);
                //defer attributes.deinit();
                //TODO
            }
        }
    }
    try stdout.writeAll("\x1B[1mFreeing our \"class_file\" struct...\x1B[0m\n");
    class_file.deinit(allocator);
}

test {
    std.testing.refAllDeclsRecursive(@This());
}
