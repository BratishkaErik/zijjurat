const std = @import("std");
const types = @import("types.zig");
const classfile = @import("classfile.zig");

pub const std_options = struct {
    pub const fmt_max_depth = 7;

    pub const log_level = switch (@import("builtin").mode) {
        .Debug => .debug,
        .ReleaseSafe, .ReleaseFast, .ReleaseSmall => .info,
    };

    pub fn logFn(
        comptime message_level: std.log.Level,
        comptime scope: @TypeOf(.enum_literal),
        comptime format: []const u8,
        args: anytype,
    ) void {
        const stderr = std.io.getStdErr();
        std.debug.getStderrMutex().lock();
        defer std.debug.getStderrMutex().unlock();

        const config = std.io.tty.detectConfig(stderr);

        const level_txt = comptime switch (message_level) {
            .err => "[ERROR]: ",
            .warn => "[WARN ]: ",
            .info => "[INFO ]: ",
            .debug => "[DEBUG]: ",
        };
        nosuspend stderr.writeAll(level_txt) catch return;

        if (scope != .default) {
            nosuspend stderr.writeAll("[") catch return;
            nosuspend config.setColor(stderr, .bright_black) catch return;
            nosuspend stderr.writeAll(@tagName(scope)) catch return;
            nosuspend config.setColor(stderr, .reset) catch return;
            nosuspend stderr.writeAll("] ") catch return;
        }

        nosuspend stderr.writer().print(format, args) catch return;
        nosuspend config.setColor(stderr, .reset) catch return;
        nosuspend stderr.writeAll("\n") catch return;
    }
};

pub fn main() !void {
    var timer = try std.time.Timer.start();

    const native_endian = @import("builtin").target.cpu.arch.endian();
    std.log.debug("\x1b[1mEndianess of the host is {}\x1B[0m", .{native_endian});

    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var current_dir = std.fs.cwd();
    inline for (.{ "HelloWorldApp.class", "Isomething.class" }) |file_name| {
        var file = try current_dir.openFile(file_name, .{});
        defer file.close();
        const log_scoped = std.log.scoped(.FileReadingStep);

        log_scoped.info("\x1B[1mReading file \"{s}\" into buffer of 4096 bytes...", .{file_name});
        const file_content = try file.readToEndAlloc(allocator, 4096);
        defer allocator.free(file_content);
        var fbs = std.io.fixedBufferStream(file_content);

        log_scoped.info("\x1B[1mParsing class file from buffer into \"class_file\" struct...", .{});
        const class_file_parser = classfile.classFileParser(fbs.reader(), allocator);
        const class_file = try class_file_parser.parse();

        {
            std.log.debug("version = {}", .{class_file.version});
            std.log.debug("access_flags = {}", .{class_file.access_flags});

            const constant_pool = class_file.constant_pool.ptr[0 .. class_file.constant_pool.count - 1];

            const this_class = constant_pool[class_file.this_class_index - 1];
            const this_class_name = constant_pool[this_class.payload.CONSTANT_Class.name_index - 1];
            std.log.debug("this_class_name = {}", .{this_class_name});

            const super_class = constant_pool[class_file.super_class_index - 1];
            const super_class_name = constant_pool[super_class.payload.CONSTANT_Class.name_index - 1];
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

        log_scoped.info("\x1B[1mFreeing our \"class_file\" struct...", .{});
        class_file.deinit(allocator);
    }

    const time_passed = timer.read();
    std.log.debug("All operations took {} ms ({} ns)", .{ time_passed / std.time.ns_per_ms, time_passed });
}

test {
    std.testing.refAllDeclsRecursive(@This());
}
