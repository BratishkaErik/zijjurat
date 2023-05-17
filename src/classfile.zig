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
                    // if it is packed struct and we need to read it as int
                    if (s.backing_integer) |backing_integer| break :blk @bitCast(T, try self.read(backing_integer));

                    // if it is our custom slice
                    if (std.meta.fieldIndex(T, "len") == 0 and std.meta.fieldIndex(T, "ptr") == 1) {
                        const len_field = s.fields[0];
                        const ptr_field = s.fields[1];

                        const len = try self.read(len_field.type);
                        const element = @typeInfo(ptr_field.type).Pointer.child;

                        var ptr = if (element == u8) primitive_path: {
                            var buf = try self.allocator.alloc(element, len);
                            errdefer self.allocator.free(buf);
                            try self.reader.readNoEof(buf[0..]);
                            break :primitive_path buf.ptr;
                        } else array_list_path: {
                            var list = try std.ArrayList(element).initCapacity(self.allocator, len);
                            errdefer list.deinit();
                            for (0..len) |_| {
                                const entry = try self.read(element);
                                list.appendAssumeCapacity(entry);
                            }
                            break :array_list_path (try list.toOwnedSlice()).ptr;
                        };

                        break :blk T{ .len = len, .ptr = ptr };
                    }

                    var result: T = undefined;
                    inline for (s.fields) |field| {
                        // special case for `constant_pool`
                        const field_value = if (comptime std.mem.eql(u8, field.name, "constant_pool")) constant_pool: {
                            const count = try self.read(u16); // size of table + 1
                            std.log.debug("constant_pool_count = {}", .{count});

                            var constant_pool_list = try std.ArrayList(ClassFile.ConstantPoolTaggedEntries).initCapacity(self.allocator, count - 1);
                            var constant_pool_i: u16 = 1;
                            constant_pool_loop: while (constant_pool_i < count) : (constant_pool_i += 1) {
                                const constant_pool_entry = try self.read(ClassFile.ConstantPoolTaggedEntries);
                                std.debug.print("    Adding {:>2}: {}\n", .{ constant_pool_i, constant_pool_entry });
                                constant_pool_list.appendAssumeCapacity(constant_pool_entry);
                                switch (constant_pool_entry) {
                                    .CONSTANT_Long, .CONSTANT_Double => {
                                        const reserved_entry: ClassFile.ConstantPoolTaggedEntries = .{ .CONSTANT_Reserved = 0 };
                                        constant_pool_i += 1;
                                        std.debug.print("    Reserving {:>2}: {}\n", .{ constant_pool_i, reserved_entry });
                                        try constant_pool_list.ensureUnusedCapacity(1);
                                        constant_pool_list.appendAssumeCapacity(reserved_entry);
                                    },
                                    else => continue :constant_pool_loop,
                                }
                            }

                            break :constant_pool field.type{ .count = count, .ptr = (try constant_pool_list.toOwnedSlice()).ptr };
                        } else try self.read(field.type);
                        @field(result, field.name) = field_value;
                    }
                    break :blk result;
                },
                .Union => |u| blk: {
                    const int_type_of_runtime_tag = u.tag_type orelse @compileError("no");
                    const runtime_tag = self.read(int_type_of_runtime_tag) catch @panic("This tag is unknown");
                    switch (runtime_tag) {
                        inline else => |comptime_tag| {
                            const payload_type = std.meta.TagPayload(T, comptime_tag);
                            const payload = try self.read(payload_type);
                            const tagged_payload = @unionInit(T, @tagName(comptime_tag), payload);
                            break :blk tagged_payload;
                        },
                    }
                },
                else => @compileError("Type " ++ @typeName(T) ++ " is not supported"),
            };
            return result;
        }

        pub fn parse(self: *const @This()) error{ InvalidFile, OutOfMemory }!ClassFile {
            const magic = self.read(u32) catch return error.InvalidFile;
            {
                const magic_hex = std.fmt.bytesToHex(std.mem.toBytes(std.mem.bigToNative(u32, magic)), std.fmt.Case.upper);
                std.log.debug("magic = 0x{s}", .{magic_hex});
            }
            if (magic != 0xCAFEBABE) {
                return error.InvalidFile;
            }

            const result: ClassFile = self.read(ClassFile) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.EndOfStream => return error.InvalidFile,
            };
            return result;
        }
    };
}

pub fn classFileParser(backing_reader: anytype, allocator: std.mem.Allocator) ClassFileParser(@TypeOf(backing_reader)) {
    return .{ .reader = backing_reader, .allocator = allocator };
}

pub const ClassFile = struct {
    version: struct {
        minor: u16,
        major: u16,
    },
    constant_pool: struct {
        count: u16, // len + 1
        ptr: [*]ConstantPoolTaggedEntries,
    },
    access_flags: packed struct(u16) {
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
    },
    this_class_index: u16,
    super_class_index: u16,
    interfaces: struct { // array of `constant_pool_entry` of type `CONSTANT_Class_info`
        len: u16,
        ptr: [*]u16,
    },
    fields: struct { // table of `FieldInfo`
        len: u16,
        ptr: [*]FieldInfo,
    },
    methods: struct { // table of `MethodInfo`
        len: u16,
        ptr: [*]MethodInfo,
    },
    attributes: struct { // table of `AttributeInfo`
        len: u16,
        ptr: [*]AttributeInfo,
    },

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
    pub const ConstantPoolTaggedEntries = union(ConstantPoolTags) {
        CONSTANT_Reserved: u0,
        CONSTANT_Utf8: struct {
            len: u16,
            ptr: [*]u8,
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
                    try writer.print("\x1b[31m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m ", .{ @tagName(tag), @TypeOf(payload), payload });
                },
                inline .CONSTANT_Integer, .CONSTANT_Float, .CONSTANT_Long, .CONSTANT_Double => |payload, tag| {
                    try writer.print("\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m ", .{ @tagName(tag), @TypeOf(payload), payload });
                },
                inline .CONSTANT_Utf8 => |payload, tag| {
                    try writer.print("\x1b[36m{s}\x1b[0m: \x1b[33m[]u8\x1b[0m = \x1b[35m{s}\x1b[0m ", .{ @tagName(tag), payload.ptr[0..payload.len] });
                },
                inline else => |payload, tag| {
                    try writer.print("\x1b[32m{s}\x1b[0m = .{{ ", .{@tagName(tag)});
                    inline for (@typeInfo(@TypeOf(payload)).Struct.fields) |field| {
                        try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m, ", .{ field.name, field.type, @field(payload, field.name) });
                    }
                    try writer.writeAll("}");
                },
            }
        }
    };
    const FieldInfo = struct {
        access_flags: packed struct(u16) {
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
        },
        name_index: u16,
        descriptor_index: u16,
        attributes: struct { // table of `AttributeInfo`
            len: u16,
            ptr: [*]AttributeInfo,
        },

        pub fn format(value: @This(), comptime fmt: []const u8, options: std.fmt.FormatOptions, writer: anytype) !void {
            _ = fmt;
            _ = options;
            try writer.print("\x1b[32m{s}\x1b[0m = .{{ ", .{"ClassFile"});
            inline for (@typeInfo(@TypeOf(value)).Struct.fields) |field| {
                if (comptime std.mem.eql(u8, field.name, "attributes")) {
                    const attributes = @field(value, field.name);
                    try writer.print(".\x1b[36m{s}\x1b[0m = \x1b[35m{any}\x1b[0m ", .{ field.name, attributes.ptr[0..attributes.len] });
                } else try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m, ", .{ field.name, field.type, @field(value, field.name) });
            }
            try writer.writeAll("}");
        }

        pub fn deinit(self: *const FieldInfo, allocator: std.mem.Allocator) void {
            const attributes = self.attributes.ptr[0..self.attributes.len];
            for (attributes) |attribute| attribute.deinit(allocator);
            allocator.free(attributes);
        }
    };
    const MethodInfo = struct {
        access_flags: packed struct(u16) {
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
        },
        name_index: u16,
        descriptor_index: u16,
        attributes: struct { // table of `AttributeInfo`
            len: u16,
            ptr: [*]AttributeInfo,
        },

        pub fn format(value: @This(), comptime fmt: []const u8, options: std.fmt.FormatOptions, writer: anytype) !void {
            _ = fmt;
            _ = options;
            try writer.print("\x1b[32m{s}\x1b[0m = .{{ ", .{"ClassFile"});
            inline for (@typeInfo(@TypeOf(value)).Struct.fields) |field| {
                if (comptime std.mem.eql(u8, field.name, "attributes")) {
                    const attributes = @field(value, field.name);
                    try writer.print(".\x1b[36m{s}\x1b[0m = \x1b[35m{any}\x1b[0m ", .{ field.name, attributes.ptr[0..attributes.len] });
                } else try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m, ", .{ field.name, field.type, @field(value, field.name) });
            }
            try writer.writeAll("}");
        }

        pub fn deinit(self: *const MethodInfo, allocator: std.mem.Allocator) void {
            const attributes = self.attributes.ptr[0..self.attributes.len];
            for (attributes) |attribute| attribute.deinit(allocator);
            allocator.free(attributes);
        }
    };
    pub const AttributeInfo = struct {
        attribute_name_index: u16,
        info: struct { // bytes of information
            len: u32,
            ptr: [*]u8,
        },

        pub fn deinit(self: *const AttributeInfo, allocator: std.mem.Allocator) void {
            const info = self.info.ptr[0..self.info.len];
            allocator.free(info);
        }

        pub fn format(value: @This(), comptime fmt: []const u8, options: std.fmt.FormatOptions, writer: anytype) !void {
            _ = fmt;
            _ = options;
            try writer.print("\x1b[32m{s}\x1b[0m = .{{ ", .{"ClassFile"});
            inline for (@typeInfo(@TypeOf(value)).Struct.fields) |field| {
                if (comptime std.mem.eql(u8, field.name, "info")) {
                    const info = @field(value, field.name);
                    try writer.print(".\x1b[36m{s}\x1b[0m = \x1b[35m{any}\x1b[0m ", .{ field.name, info.ptr[0..info.len] });
                } else try writer.print(".\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m, ", .{ field.name, field.type, @field(value, field.name) });
            }
            try writer.writeAll("}");
        }
    };

    pub fn deinit(self: *const ClassFile, allocator: std.mem.Allocator) void {
        const constant_pool = self.constant_pool.ptr[0 .. self.constant_pool.count - 1];
        for (constant_pool, 0..) |constant_pool_entry, i| {
            std.debug.print("    Freeing {:>2}: {}\n", .{ i + 1, constant_pool_entry });
            switch (constant_pool_entry) {
                .CONSTANT_Utf8 => |payload| {
                    allocator.free(payload.ptr[0..payload.len]);
                },
                inline else => continue,
            }
        }
        allocator.free(constant_pool);

        const methods = self.methods.ptr[0..self.methods.len];
        for (methods) |method| method.deinit(allocator);
        allocator.free(methods);

        const fields = self.fields.ptr[0..self.fields.len];
        for (fields) |field| field.deinit(allocator);
        allocator.free(fields);

        const attributes = self.attributes.ptr[0..self.attributes.len];
        for (attributes) |attribute| attribute.deinit(allocator);
        allocator.free(attributes);

        const interfaces = self.interfaces.ptr[0..self.interfaces.len];
        allocator.free(interfaces);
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
