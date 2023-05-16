const std = @import("std");

pub fn ClassFileParser(comptime backing_reader_type: anytype) type {
    return struct {
        allocator: std.mem.Allocator,
        reader: backing_reader_type,

        pub fn read(self: *const @This(), comptime T: type) !T {
            const result = switch (@typeInfo(T)) {
                .Bool => @bitCast(bool, try self.read(u1)),
                .Int => try self.reader.readInt(T, std.builtin.Endian.Big),
                .Enum => try self.reader.readEnum(T, std.builtin.Endian.Big),
                .Float => |float| blk: {
                    const uN = std.meta.Int(.unsigned, float.bits);
                    break :blk @bitCast(T, try self.read(uN));
                },

                .Struct => |s| blk: {
                    if (s.backing_integer) |backing_integer| break :blk @bitCast(T, try self.read(backing_integer));

                    var result: T = undefined;
                    inline for (s.fields) |field| {
                        @field(result, field.name) = try self.read(field.type);
                    }
                    break :blk result;
                },
                else => @compileError("Type " ++ @typeName(T) ++ " is not supported"),
            };
            return result;
        }

        pub fn parse(self: *const @This()) error{ InvalidFile, EndOfStream, OutOfMemory }!ClassFile {
            const allocator = self.allocator;

            const magic = try self.read(u32);
            {
                const magic_hex = std.fmt.bytesToHex(std.mem.toBytes(std.mem.bigToNative(u32, magic)), std.fmt.Case.upper);
                std.log.debug("magic = 0x{s}", .{magic_hex});
            }
            if (magic != 0xCAFEBABE) {
                return error.InvalidFile;
            }

            const version = try self.read(ClassFile.Version);
            std.log.debug("version = {}", .{version});

            const constant_pool_count = try self.read(u16); // size of table + 1
            std.log.debug("constant_pool_count = {}", .{constant_pool_count});

            var constant_pool: std.MultiArrayList(ClassFile.ConstantPoolTagsPayload) = .{};
            try constant_pool.ensureTotalCapacity(allocator, constant_pool_count);
            var i: u16 = 1;
            while (i < constant_pool_count) : (i += 1) {
                const enum_tag = self.read(ClassFile.ConstantPoolTags) catch
                    @panic("This type of constant pool element is unknown");
                switch (enum_tag) {
                    inline else => |tag| {
                        const payload_type = std.meta.TagPayload(ClassFile.ConstantPoolTagsPayload, tag);

                        const info = switch (tag) {
                            .CONSTANT_Utf8 => blk: {
                                const length = try self.read(u16);
                                var buf = try allocator.alloc(u8, length);
                                try self.reader.readNoEof(buf[0..]);
                                const info = payload_type{ .length = length, .bytes = buf };
                                break :blk info;
                            },
                            .CONSTANT_Reserved => unreachable,
                            else => try self.read(payload_type),
                        };
                        const constant_pool_entry = @unionInit(ClassFile.ConstantPoolTagsPayload, @tagName(tag), info);
                        std.debug.print("    Adding {:>2}: {}\n", .{ i, constant_pool_entry });
                        constant_pool.appendAssumeCapacity(constant_pool_entry);
                        if (tag == .CONSTANT_Long or tag == .CONSTANT_Double) {
                            i += 1;
                            const reserved = @unionInit(ClassFile.ConstantPoolTagsPayload, "CONSTANT_Reserved", void{});
                            std.debug.print("    Reserving {:>2}: {}\n", .{ i, reserved });
                            try constant_pool.append(allocator, reserved);
                        }
                    },
                }
            }

            const access_flags = try self.read(ClassFile.AccessFlags);
            std.log.debug("access_flags = {}", .{access_flags});

            const this_class_index = try self.read(u16);
            std.log.debug("this_class_index = {}", .{this_class_index});
            const this_class = constant_pool.get(this_class_index - 1);
            std.log.debug("this_class = {}", .{this_class});
            const this_class_name = constant_pool.get(this_class.CONSTANT_Class.name_index - 1);
            std.log.debug("this_class_name = {}", .{this_class_name});

            const super_class_index = try self.read(u16);
            std.log.debug("super_class_index = {}", .{super_class_index});
            const super_class = constant_pool.get(super_class_index - 1);
            std.log.debug("super_class = {}", .{super_class});
            const super_class_name = constant_pool.get(super_class.CONSTANT_Class.name_index - 1);
            std.log.debug("super_class_name = {}", .{super_class_name});

            const interfaces_count = try self.read(u16); // size of `interfaces` array
            std.log.debug("interfaces_count = {}", .{interfaces_count});
            var interfaces = try std.ArrayList(u16).initCapacity(allocator, interfaces_count);
            defer interfaces.deinit();
            for (0..interfaces_count) |interface_i| {
                std.log.debug("interface {}: ", .{interface_i});
                const interface_index = try self.read(u16);
                interfaces.appendAssumeCapacity(interface_index);

                std.debug.print("    interface_index = {}\n", .{interface_index});
                const interface = constant_pool.get(interface_index - 1);
                std.debug.print("    interface = {}\n", .{interface});
                const interface_name = constant_pool.get(interface.CONSTANT_Class.name_index - 1);
                std.debug.print("    interface_name = {}\n", .{interface_name});
            }

            const fields_count = try self.read(u16); // size of `fields` table
            std.log.debug("fields_count = {}", .{fields_count});
            var fields = try std.ArrayList(ClassFile.FieldInfo).initCapacity(allocator, fields_count);
            defer fields.deinit();
            for (0..fields_count) |field_i| {
                std.log.debug("field {}: ", .{field_i});
                const field_access_flags = try self.read(ClassFile.FieldInfo.AccessFlags);
                std.debug.print("    access_flags = {}\n", .{field_access_flags});
                const name_index = try self.read(u16);
                std.debug.print("    name = {}\n", .{constant_pool.get(name_index - 1)});
                const descriptor_index = try self.read(u16);
                std.debug.print("    descriptor = {}\n", .{constant_pool.get(descriptor_index - 1)});
                const attributes_count = try self.read(u16);
                std.debug.print("    attributes count = {}\n", .{attributes_count});

                var attributes = try std.ArrayList(ClassFile.AttributeInfo).initCapacity(allocator, attributes_count);
                defer attributes.deinit();
                for (0..attributes_count) |attribute_i| {
                    std.debug.print("    attribute {}: \n", .{attribute_i});
                    const attribute_name_index = try self.read(u16);
                    std.debug.print("       name = {}\n", .{constant_pool.get(attribute_name_index - 1)});
                    const attribute_length = try self.read(u32);
                    std.debug.print("       length = {}\n", .{attribute_length});
                    var attribute_info = blk: {
                        var buf = try allocator.alloc(u8, attribute_length);
                        try self.reader.readNoEof(buf[0..]);
                        break :blk buf;
                    };
                    std.debug.print("       info = {any}\n", .{attribute_info});
                    const attribute = ClassFile.AttributeInfo{ .attribute_name_index = attribute_name_index, .attribute_length = attribute_length, .info = attribute_info };
                    attributes.appendAssumeCapacity(attribute);
                }
                const field = ClassFile.FieldInfo{ .access_flags = field_access_flags, .name_index = name_index, .descriptor_index = descriptor_index, .attributes_count = attributes_count, .attributes = try attributes.toOwnedSlice() };
                fields.appendAssumeCapacity(field);
            }

            const methods_count = try self.read(u16); // size of `methods` table
            std.log.debug("methods_count = {}", .{methods_count});
            var methods = try std.ArrayList(ClassFile.MethodInfo).initCapacity(allocator, methods_count);
            defer methods.deinit();
            for (0..methods_count) |method_i| {
                std.log.debug("method {}: ", .{method_i});
                const method_access_flags = try self.read(ClassFile.MethodInfo.AccessFlags);
                std.debug.print("    access_flags = {}\n", .{method_access_flags});
                const name_index = try self.read(u16);
                std.debug.print("    name = {}\n", .{constant_pool.get(name_index - 1)});
                const descriptor_index = try self.read(u16);
                std.debug.print("    descriptor = {}\n", .{constant_pool.get(descriptor_index - 1)});
                const attributes_count = try self.read(u16);
                std.debug.print("    attributes count = {}\n", .{attributes_count});

                var attributes = try std.ArrayList(ClassFile.AttributeInfo).initCapacity(allocator, attributes_count);
                defer attributes.deinit();
                for (0..attributes_count) |attribute_i| {
                    std.debug.print("    attribute {}: \n", .{attribute_i});
                    const attribute_name_index = try self.read(u16);
                    std.debug.print("       name = {}\n", .{constant_pool.get(attribute_name_index - 1)});
                    const attribute_length = try self.read(u32);
                    std.debug.print("       length = {}\n", .{attribute_length});
                    var attribute_info = blk: {
                        var buf = try allocator.alloc(u8, attribute_length);
                        try self.reader.readNoEof(buf[0..]);
                        break :blk buf;
                    };
                    std.debug.print("       info = {any}\n", .{attribute_info});
                    const attribute = ClassFile.AttributeInfo{ .attribute_name_index = attribute_name_index, .attribute_length = attribute_length, .info = attribute_info };
                    attributes.appendAssumeCapacity(attribute);
                }
                const method = ClassFile.MethodInfo{ .access_flags = method_access_flags, .name_index = name_index, .descriptor_index = descriptor_index, .attributes_count = attributes_count, .attributes = try attributes.toOwnedSlice() };
                methods.appendAssumeCapacity(method);
            }

            const attributes_count = try self.read(u16); // size of `attributes` table
            std.log.debug("attributes_count = {}", .{methods_count});
            var attributes = try std.ArrayList(ClassFile.AttributeInfo).initCapacity(allocator, attributes_count);
            defer attributes.deinit();
            for (0..attributes_count) |attribute_i| {
                std.debug.print("    attribute {}: \n", .{attribute_i});
                const attribute_name_index = try self.read(u16);
                std.debug.print("       name = {}\n", .{constant_pool.get(attribute_name_index - 1)});
                const attribute_length = try self.read(u32);
                std.debug.print("       length = {}\n", .{attribute_length});
                var attribute_info = blk: {
                    var buf = try allocator.alloc(u8, attribute_length);
                    try self.reader.readNoEof(buf[0..]);
                    break :blk buf;
                };
                std.debug.print("       info = {any}\n", .{attribute_info});
                const attribute = ClassFile.AttributeInfo{ .attribute_name_index = attribute_name_index, .attribute_length = attribute_length, .info = attribute_info };
                attributes.appendAssumeCapacity(attribute);
            }

            const result = ClassFile{
                .version = version,
                .constant_pool = constant_pool,
                .access_flags = access_flags,
                .this_class_index = this_class_index,
                .super_class_index = super_class_index,
                .interfaces = try interfaces.toOwnedSlice(),
                .fields = try fields.toOwnedSlice(),
                .methods = try methods.toOwnedSlice(),
                .attributes = try attributes.toOwnedSlice(),
            };
            return result;
        }
    };
}

pub fn classFileParser(backing_reader: anytype, allocator: std.mem.Allocator) ClassFileParser(@TypeOf(backing_reader)) {
    return .{ .reader = backing_reader, .allocator = allocator };
}

pub const ClassFile = struct {
    version: Version,
    constant_pool: std.MultiArrayList(ConstantPoolTagsPayload), // table of structs
    access_flags: AccessFlags,
    this_class_index: u16,
    super_class_index: u16,
    interfaces: []u16, // array of `constant_pool_entry` of type `CONSTANT_Class_info`
    fields: []FieldInfo, // table of `FieldInfo`
    methods: []MethodInfo, // table of `MethodInfo`
    attributes: []AttributeInfo, // table of `AttributeInfo`

    pub const Version = struct {
        minor: u16,
        major: u16,
    };
    pub const AccessFlags = packed struct(u16) {
        public: bool,
        _pad1: u3 = 0,
        final: bool,
        super: bool,
        _pad2: u3 = 0,
        interface: bool,
        abstract: bool,
        synthetic: bool,
        annotation: bool,
        @"enum": bool,
        module: bool,
        _pad3: u1 = 0,
    };
    pub const ConstantPoolTags = enum(u8) { // sorted by tags, not by sections
        /// Next to CONSTANT_Long or CONSTANT_Double
        CONSTANT_Reserved = 0,

        CONSTANT_Utf8 = 1,

        CONSTANT_Integer = 3,
        CONSTANT_Float = 4,
        CONSTANT_Long = 5,
        CONSTANT_Double = 6,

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
        CONSTANT_Reserved: void,
        CONSTANT_Utf8: struct {
            length: u16,
            bytes: []u8,
        },
        CONSTANT_Integer: u32,
        CONSTANT_Float: f32,
        CONSTANT_Long: u64,
        CONSTANT_Double: f64,
        CONSTANT_Class: struct {
            name_index: u16,
        },
        CONSTANT_String: struct {
            string_index: u16,
        },
        CONSTANT_Fieldref: struct {
            class_index: u16,
            name_and_type_index: u16,
        },
        CONSTANT_Methodref: struct {
            class_index: u16,
            name_and_type_index: u16,
        },
        CONSTANT_NameAndType: struct {
            name_index: u16,
            descriptor_index: u16,
        },

        pub fn format(value: @This(), comptime fmt: []const u8, options: std.fmt.FormatOptions, writer: anytype) !void {
            _ = fmt;
            _ = options;
            switch (value) {
                inline .CONSTANT_Reserved => |payload, tag| {
                    try writer.print("\x1b[31m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m", .{ @tagName(tag), @TypeOf(payload), payload });
                },
                inline .CONSTANT_Integer, .CONSTANT_Float, .CONSTANT_Long, .CONSTANT_Double => |payload, tag| {
                    try writer.print("\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m", .{ @tagName(tag), @TypeOf(payload), payload });
                },
                inline else => |payload, tag| {
                    try writer.print("\x1b[32m{s}\x1b[0m = .{{ ", .{@tagName(tag)});
                    inline for (@typeInfo(@TypeOf(payload)).Struct.fields) |field| {
                        if (field.type == []u8 or field.type == []const u8)
                            try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{s}\x1b[0m, ", .{ field.name, field.type, @field(payload, field.name) })
                        else
                            try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m, ", .{ field.name, field.type, @field(payload, field.name) });
                    }
                    try writer.writeAll("}");
                },
            }
        }
    };
    const FieldInfo = struct {
        access_flags: FieldInfo.AccessFlags,
        name_index: u16,
        descriptor_index: u16,
        attributes_count: u16,
        attributes: []AttributeInfo,

        pub const AccessFlags = packed struct(u16) {
            public: bool,
            private: bool,
            protected: bool,
            static: bool,
            final: bool,
            _pad1: u1 = 0,
            @"volatile": bool,
            transient: bool,
            _pad2: u4 = 0,
            synthetic: bool,
            _pad3: u1 = 0,
            @"enum": bool,
            _pad4: u1 = 0,
        };

        pub fn format(value: @This(), comptime fmt: []const u8, options: std.fmt.FormatOptions, writer: anytype) !void {
            _ = fmt;
            _ = options;
            try writer.print("\x1b[32m{s}\x1b[0m = .{{ ", .{"ClassFile"});
            inline for (@typeInfo(@TypeOf(value)).Struct.fields) |field| {
                if (field.type == []u8 or field.type == []const u8)
                    try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{s}\x1b[0m, ", .{ field.name, field.type, @field(value, field.name) })
                else
                    try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m, ", .{ field.name, field.type, @field(value, field.name) });
            }
            try writer.writeAll("}");
        }

        pub fn deinit(self: *const FieldInfo, allocator: std.mem.Allocator) void {
            for (self.attributes) |attribute| attribute.deinit(allocator);
            allocator.free(self.attributes);
        }
    };
    const MethodInfo = struct {
        access_flags: MethodInfo.AccessFlags,
        name_index: u16,
        descriptor_index: u16,
        attributes_count: u16,
        attributes: []AttributeInfo,

        pub const AccessFlags = packed struct(u16) {
            public: bool,
            private: bool,
            protected: bool,
            static: bool,
            final: bool,
            synchronized: bool,
            bridge: bool,
            varargs: bool,
            native: bool,
            _pad1: u1 = 0,
            abstract: bool,
            strict: bool,
            synthethic: bool,
            _pad2: u3 = 0,
    };

        pub fn format(value: @This(), comptime fmt: []const u8, options: std.fmt.FormatOptions, writer: anytype) !void {
            _ = fmt;
            _ = options;
            try writer.print("\x1b[32m{s}\x1b[0m = .{{ ", .{"ClassFile"});
            inline for (@typeInfo(@TypeOf(value)).Struct.fields) |field| {
                if (field.type == []u8 or field.type == []const u8)
                    try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{s}\x1b[0m, ", .{ field.name, field.type, @field(value, field.name) })
                else
                    try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m, ", .{ field.name, field.type, @field(value, field.name) });
            }
            try writer.writeAll("}");
        }

        pub fn deinit(self: *const MethodInfo, allocator: std.mem.Allocator) void {
            for (self.attributes) |attribute| attribute.deinit(allocator);
            allocator.free(self.attributes);
        }
    };
    pub const AttributeInfo = struct {
        attribute_name_index: u16,
        attribute_length: u32,
        info: []u8,

        pub fn deinit(self: *const AttributeInfo, allocator: std.mem.Allocator) void {
            allocator.free(self.info);
        }
    };

    pub fn deinit(self: *const ClassFile, allocator: std.mem.Allocator) void {
        var constant_pool = self.constant_pool;
        for (constant_pool.items(.tags), 0..) |tag, i| {
            _ = tag;
            const constant_pool_entry = self.constant_pool.get(i);
            std.debug.print("    Freeing {:>2}: {}\n", .{ i + 1, constant_pool_entry });
            switch (constant_pool_entry) {
                .CONSTANT_Utf8 => |payload| {
                    allocator.free(payload.bytes);
                },
                inline else => continue,
            }
        }
        constant_pool.deinit(allocator);

        for (self.methods) |method| method.deinit(allocator);
        allocator.free(self.methods);

        for (self.fields) |field| field.deinit(allocator);
        allocator.free(self.fields);

        for (self.attributes) |attribute| attribute.deinit(allocator);
        allocator.free(self.attributes);

        allocator.free(self.interfaces);
    }

    pub fn format(value: @This(), comptime fmt: []const u8, options: std.fmt.FormatOptions, writer: anytype) !void {
        _ = fmt;
        _ = options;
        try writer.print("\x1b[32m{s}\x1b[0m = .{{ ", .{"ClassFile"});
        inline for (@typeInfo(@TypeOf(value)).Struct.fields) |field| {
            if (field.type == []u8 or field.type == []const u8)
                try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{s}\x1b[0m, ", .{ field.name, field.type, @field(value, field.name) })
            else
                try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m, ", .{ field.name, field.type, @field(value, field.name) });
        }
        try writer.writeAll("}");
    }
};
