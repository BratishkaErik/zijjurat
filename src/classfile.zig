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
                    // if it is our custom tagged union
                    if (std.meta.fieldIndex(T, "tag") == 0 and std.meta.fieldIndex(T, "payload") == 1) {
                        const tag_field = s.fields[0];
                        const payload_field = s.fields[1];

                        const runtime_tag = self.read(tag_field.type) catch @panic("This tag is unknown");
                        switch (runtime_tag) {
                            inline else => |comptime_tag| {
                                const payload_type = std.meta.TagPayloadByName(payload_field.type, @tagName(comptime_tag));
                                const payload_value = try self.read(payload_type);
                                const payload = @unionInit(payload_field.type, @tagName(comptime_tag), payload_value);
                                break :blk T{ .tag = comptime_tag, .payload = payload };
                            },
                        }
                    }

                    var result: T = undefined;
                    inline for (s.fields) |field| {
                        // special case for `constant_pool`
                        const field_value = if (comptime std.mem.eql(u8, field.name, "constant_pool")) constant_pool: {
                            const log_scoped = std.log.scoped(.FillConstantPool);

                            const count_type = std.meta.fields(field.type)[0].type;
                            const ptr_child_type = std.meta.Child(std.meta.fields(field.type)[1].type);

                            const count = try self.read(count_type); // size of table + 1
                            log_scoped.debug("constant_pool_count = {}", .{count});

                            var constant_pool_list = try std.ArrayList(ptr_child_type).initCapacity(self.allocator, count - 1);
                            var constant_pool_i: u16 = 1;
                            constant_pool_loop: while (constant_pool_i < count) : (constant_pool_i += 1) {
                                const constant_pool_entry = try self.read(ptr_child_type);
                                log_scoped.debug("Adding {:>2}: {}", .{ constant_pool_i, constant_pool_entry });
                                constant_pool_list.appendAssumeCapacity(constant_pool_entry);
                                switch (constant_pool_entry.tag) {
                                    .CONSTANT_Long, .CONSTANT_Double => {
                                        const reserved_entry: ptr_child_type = .{ .tag = .CONSTANT_Reserved, .payload = .{ .CONSTANT_Reserved = {} } };
                                        constant_pool_i += 1;
                                        log_scoped.debug("Reserving {:>2}: {}", .{ constant_pool_i, reserved_entry });
                                        try constant_pool_list.ensureUnusedCapacity(1);
                                        constant_pool_list.appendAssumeCapacity(reserved_entry);
                                    },
                                    else => continue :constant_pool_loop,
                                }
                            }

                            break :constant_pool field.type{ .count = count, .ptr = (try constant_pool_list.toOwnedSlice()).ptr };
                        } else try self.read(field.type);

                        if (field.default_value) |default_value_ptr| {
                            const default_value = @ptrCast(*align(1) const field.type, default_value_ptr).*;
                            if (field_value != default_value) return @field(anyerror, &[_]u8{std.ascii.toUpper(field.name[0])} ++ field.name[1..] ++ "NotEqualToDefault");
                        }
                        @field(result, field.name) = field_value;
                    }
                    break :blk result;
                },
                .Void => void{},
                else => @compileError("Type " ++ @typeName(T) ++ " is not supported"),
            };
            return result;
        }

        pub fn parse(self: *const @This()) !ClassFile {
            const result: ClassFile = self.read(ClassFile) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => |e| return e,
            };
            return result;
        }
    };
}

pub fn classFileParser(backing_reader: anytype, allocator: std.mem.Allocator) ClassFileParser(@TypeOf(backing_reader)) {
    return .{ .reader = backing_reader, .allocator = allocator };
}

pub const ClassFile = struct {
    magic: u32 = 0xCAFEBABE,
    version: struct {
        minor: u16,
        major: u16,
    },
    constant_pool: struct {
        count: u16, // len + 1
        ptr: [*]struct {
            tag: ConstantPoolTags,
            payload: ConstantPoolPayloads,

            pub fn format(value: @This(), comptime fmt: []const u8, options: std.fmt.FormatOptions, writer: anytype) !void {
                _ = fmt;
                _ = options;
                const tagged_payload: ConstantPoolTaggedPayloads = switch (value.tag) {
                    inline else => |comptime_tag| @unionInit(ConstantPoolTaggedPayloads, @tagName(comptime_tag), @field(value.payload, @tagName(comptime_tag))),
                };
                switch (tagged_payload) {
                    inline .CONSTANT_Reserved => |payload, tag| {
                        try writer.print("\x1b[31m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m ", .{ @tagName(tag), @TypeOf(payload), payload });
                    },
                    inline .CONSTANT_Integer, .CONSTANT_Float, .CONSTANT_Long, .CONSTANT_Double => |payload, tag| {
                        const basic_value = switch (tag) {
                            .CONSTANT_Integer => @bitCast(u32, payload.bytes),
                            .CONSTANT_Float => @bitCast(f32, @bitCast(u32, payload.bytes)),
                            .CONSTANT_Long => (@as(u64, payload.high_bytes) << 32) + payload.low_bytes,
                            .CONSTANT_Double => @bitCast(f64, (@as(u64, payload.high_bytes) << 32) + payload.low_bytes),
                            else => unreachable,
                        };
                        try writer.print("\x1b[36m{s}\x1b[0m: \x1b[33m{}\x1b[0m = \x1b[35m{}\x1b[0m ", .{ @tagName(tag), @TypeOf(basic_value), basic_value });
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
        },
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
    pub const ConstantPoolPayloads = union {
        CONSTANT_Reserved: void,
        CONSTANT_Utf8: struct {
            len: u16,
            ptr: [*]u8,
        },
        CONSTANT_Integer: struct {
            bytes: u32,
        },
        CONSTANT_Float: struct {
            bytes: u32,
        },
        CONSTANT_Long: struct {
            high_bytes: u32,
            low_bytes: u32,
        },
        CONSTANT_Double: struct {
            high_bytes: u32,
            low_bytes: u32,
        },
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
    };
    pub const ConstantPoolTaggedPayloads = blk: {
        var payloads_info = @typeInfo(ConstantPoolPayloads);
        payloads_info.Union.tag_type = ConstantPoolTags;
        break :blk @Type(payloads_info);
    };
    comptime {
        inline for (std.meta.fields(ConstantPoolTags), std.meta.fields(ConstantPoolPayloads)) |tag, payload| {
            if (!std.mem.eql(u8, tag.name, payload.name)) @compileError(tag.name ++ " from enum and " ++ payload.name ++ " from union are different names ");
        }
    }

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
            const log_scoped = std.log.scoped(.FreeConstantPool);
            log_scoped.debug("Freeing {:>2}: {}", .{ i + 1, constant_pool_entry });
            switch (constant_pool_entry.tag) {
                .CONSTANT_Utf8 => {
                    const payload = constant_pool_entry.payload.CONSTANT_Utf8;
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
