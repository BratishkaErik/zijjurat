const std = @import("std");
const types = @import("types.zig");
const classfile = @import("classfile.zig");

pub fn main() !void {
    const stdout = std.io.getStdOut().writer();
    const native_endian = @import("builtin").target.cpu.arch.endian();
    try stdout.print("\x1b[1mEndianess of the host is {}\x1B[0m\n", .{native_endian});

    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var current_dir = std.fs.cwd();
    inline for (.{ "HelloWorldApp.class", "Isomething.class" }) |file_name| {
        var file = try current_dir.openFile(file_name, .{});
        defer file.close();
        try stdout.print("\x1B[1mReading file \"{s}\" into buffer of 4096 bytes...\x1B[0m\n", .{file_name});
        const file_content = try file.readToEndAlloc(allocator, 4096);
        defer allocator.free(file_content);
        var fbs = std.io.fixedBufferStream(file_content);

        try stdout.writeAll("\x1B[1mParsing class file from buffer into \"class_file\" struct...\x1B[0m\n");
        const class_file_parser = classfile.classFileParser(fbs.reader(), allocator);
        const class_file = try class_file_parser.parse();

        {
            std.log.debug("version = {}", .{class_file.version});
            std.log.debug("access_flags = {}", .{class_file.access_flags});
            
            const constant_pool = class_file.constant_pool.ptr[0..class_file.constant_pool.count - 1];

            const this_class = constant_pool[class_file.this_class_index - 1];
            const this_class_name = constant_pool[this_class.CONSTANT_Class.name_index - 1];
            std.log.debug("this_class_name = {}", .{this_class_name});
            
            const super_class = constant_pool[class_file.super_class_index - 1];
            const super_class_name = constant_pool[super_class.CONSTANT_Class.name_index - 1];
            std.log.debug("super_class = {}", .{super_class_name});
            
            const interfaces = class_file.interfaces.ptr[0..class_file.interfaces.len];
            std.log.debug("interfaces = {any}", .{interfaces});
            const fields = class_file.fields.ptr[0..class_file.fields.len];
            std.log.debug("fields = {any}", .{fields});
            const methods = class_file.methods.ptr[0..class_file.methods.len];
            std.log.debug("methods = {any}", .{methods});
            const attributes = class_file.attributes.ptr[0..class_file.attributes.len];
            std.log.debug("attributes = {any}", .{attributes});

            std.log.debug("Size of class_file struct is {} ({} bits)", .{ @sizeOf(@TypeOf(class_file)), @bitSizeOf(@TypeOf(class_file)) });
        }

        try stdout.writeAll("\x1B[1mFreeing our \"class_file\" struct...\x1B[0m\n");
        class_file.deinit(allocator);
    }
}

test {
    std.testing.refAllDeclsRecursive(@This());
}
