const std = @import("std");

pub const ClassFile = struct {
    version: Version,
    constant_pool: std.MultiArrayList(ConstantPoolTagsPayload),
    access_flags: AccessFlags,

    pub const Version = packed struct(u32) {
        major: u16,
        minor: u16,
    };
    // TODO properly space fields
    // pub const AccessFlags = packed struct(u16) { public: bool, final: bool, super: bool, interface: bool, abstract: bool, synthetic: bool, annotation: bool, @"enum": bool, module: bool, _: u7 };
    pub const AccessFlags = u16;
    pub const ConstantPoolTags = enum(u8) { // sorted by tags, not by sections
        CONSTANT_Utf8 = 1,
        //CONSTANT_Integer = 3,
        //CONSTANT_Float = 4,
        //CONSTANT_Long = 5,
        //CONSTANT_Double = 6,
        CONSTANT_Class = 7,
        CONSTANT_String = 8,
        CONSTANT_Fieldref = 9,
        CONSTANT_Methodref = 10,
        //CONSTANT_InterfaceMethodref = 11,
        CONSTANT_NameAndType = 12,
        //CONSTANT_MethodHandle = 15,
        //CONSTANT_MethodType = 16,
        //CONSTANT_Dynamic = 17,
        //CONSTANT_InvokeDynamic = 18,
        //CONSTANT_Module = 19,
        //CONSTANT_Package = 20,
    };
    pub const ConstantPoolTagsPayload = union(ConstantPoolTags) {
        CONSTANT_Utf8: struct {
            length: u16,
            bytes: []u8,
        },
        CONSTANT_Class: packed struct(u16) {
            name_index: u16,
        },
        CONSTANT_String: packed struct(u16) {
            string_index: u16,
        },
        CONSTANT_Fieldref: packed struct(u32) {
            class_index: u16,
            name_and_type_index: u16,
        },
        CONSTANT_Methodref: packed struct(u32) {
            class_index: u16,
            name_and_type_index: u16,
        },
        CONSTANT_NameAndType: packed struct(u32) {
            name_index: u16,
            descriptor_index: u16,
        },

        pub fn format(value: @This(), comptime fmt: []const u8, options: std.fmt.FormatOptions, writer: anytype) !void {
            _ = fmt;
            _ = options;
            switch (value) {
                inline else => |payload, tag| {
                    try writer.print("\x1b[32m{s}\x1b[0m = .{{ ", .{@tagName(tag)});
                    inline for (@typeInfo(@TypeOf(payload)).Struct.fields) |field| {
                        try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{any}\x1b[0m, ", .{ field.name, field.type, @field(payload, field.name) });
                    }
                    try writer.writeAll("}}");
                },
            }
        }
    };

    pub fn read(reader: anytype, allocator: std.mem.Allocator) error{ InvalidFile, EndOfStream, OutOfMemory }!ClassFile {
        const magic = try reader.readInt(u32, std.builtin.Endian.Big);
        {
            const magic_hex = std.fmt.bytesToHex(std.mem.toBytes(std.mem.bigToNative(u32, magic)), std.fmt.Case.upper);
            std.log.debug("magic = 0x{s}", .{magic_hex});
        }
        if (magic != 0xCAFEBABE) {
            return error.InvalidFile;
        }

        const version = @bitCast(Version, try reader.readInt(u32, std.builtin.Endian.Big));
        std.log.debug("version = {}", .{version});

        const constant_pool_count = try reader.readInt(u16, std.builtin.Endian.Big);
        std.log.debug("constant_pool_count = {}", .{constant_pool_count});

        var constant_pool: std.MultiArrayList(ConstantPoolTagsPayload) = .{};
        try constant_pool.ensureTotalCapacity(allocator, constant_pool_count);

        for (0..constant_pool_count) |i| {
            const enum_tag = reader.readEnum(ConstantPoolTags, std.builtin.Endian.Big) catch break;
            switch (enum_tag) {
                inline else => |tag| {
                    const payload_type = std.meta.TagPayload(ConstantPoolTagsPayload, tag);
                    const info = switch (tag) {
                        .CONSTANT_Utf8 => blk: {
                            const length = try reader.readInt(u16, std.builtin.Endian.Big);
                            var buf = try allocator.alloc(u8, length);
                            try reader.readNoEof(buf[0..]);
                            const info = payload_type{ .length = length, .bytes = buf };
                            break :blk info;
                        },
                        else => blk: {
                            const info = try reader.readStructBig(payload_type);
                            break :blk info;
                        },
                    };
                    const constant_pool_entry = @unionInit(ConstantPoolTagsPayload, @tagName(tag), info);
                    std.log.debug("Adding {}: {}", .{ i, constant_pool_entry });
                    constant_pool.appendAssumeCapacity(constant_pool_entry);
                },
            }
        }

        const result = ClassFile{ .version = version, .constant_pool = constant_pool, .access_flags = 0 };
        std.log.debug("\nresult = {}", .{result});
        return result;
    }

    pub fn deinit(self: *const ClassFile, allocator: std.mem.Allocator) void {
        var constant_pool = self.constant_pool;
        for (constant_pool.items(.tags), 0..) |tag, i| {
            _ = tag;
            const constant_pool_entry = self.constant_pool.get(i);
            std.log.debug("Freeing {}: {}", .{ i, constant_pool_entry });
            switch (constant_pool_entry) {
                .CONSTANT_Utf8 => |payload| {
                    allocator.free(payload.bytes);
                },
                inline else => continue,
            }
        }
        constant_pool.deinit(allocator);
    }
};
