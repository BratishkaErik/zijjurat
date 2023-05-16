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
                    inline for (s.fields, 0..) |field, i| {
                        if ((i + 1) < s.fields.len) {
                            const next_field = s.fields[i + 1];
                            const next_typeinfo = @typeInfo(next_field.type);
                            switch (next_typeinfo) {
                                .Pointer => |ptr| {
                                    if (ptr.size != .Slice) @compileError("no");
                                    if (ptr.is_const or ptr.sentinel != null) @compileError("no");
                                    const length = try self.read(field.type);
                                    const element = ptr.child;

                                    var list = try std.ArrayList(element).initCapacity(self.allocator, length);
                                    defer list.deinit();
                                    for (0..length) |_| {
                                        const entry = try self.read(element);
                                        list.appendAssumeCapacity(entry);
                                    }

                                    @field(result, field.name) = length;
                                    @field(result, next_field.name) = try list.toOwnedSlice();
                                    break;
                                },
                                else => {},
                            }
                        }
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
            if (magic != 0xCAFEBABE) {
                return error.InvalidFile;
            }

            const version = try self.read(ClassFile.Version);

            const constant_pool_count = try self.read(u16); // size of table + 1
            var constant_pool: std.MultiArrayList(ClassFile.ConstantPoolTagsPayload) = .{};
            try constant_pool.ensureTotalCapacity(allocator, constant_pool_count);
            var i: u16 = 1;
            while (i < constant_pool_count) : (i += 1) {
                const enum_tag = self.read(ClassFile.ConstantPoolTags) catch @panic("This type of constant pool element is unknown");
                switch (enum_tag) {
                    inline else => |tag| {
                        const payload_type = std.meta.TagPayload(ClassFile.ConstantPoolTagsPayload, tag);
                        const info = try self.read(payload_type);
                        const constant_pool_entry = @unionInit(ClassFile.ConstantPoolTagsPayload, @tagName(tag), info);
                        constant_pool.appendAssumeCapacity(constant_pool_entry);
                        switch (tag) {
                            .CONSTANT_Long, .CONSTANT_Double => {
                                const reserved_entry: ClassFile.ConstantPoolTagsPayload = .{ .CONSTANT_Reserved = 0 };
                                i += 1;
                                try constant_pool.ensureUnusedCapacity(allocator, 1);
                                constant_pool.appendAssumeCapacity(reserved_entry);
                            },
                            else => {},
                        }
                    },
                }
            }

            const access_flags = try self.read(ClassFile.AccessFlags);

            const this_class_index = try self.read(u16);

            const super_class_index = try self.read(u16);

            const interfaces_count = try self.read(u16); // size of `interfaces` array
            var interfaces = try std.ArrayList(u16).initCapacity(allocator, interfaces_count);
            defer interfaces.deinit();
            for (0..interfaces_count) |_| {
                const interface_index = try self.read(u16);
                interfaces.appendAssumeCapacity(interface_index);
            }

            const fields_count = try self.read(u16); // size of `fields` table
            var fields = try std.ArrayList(ClassFile.FieldInfo).initCapacity(allocator, fields_count);
            defer fields.deinit();
            for (0..fields_count) |_| {
                const field = try self.read(ClassFile.FieldInfo);
                fields.appendAssumeCapacity(field);
            }

            const methods_count = try self.read(u16); // size of `methods` table
            var methods = try std.ArrayList(ClassFile.MethodInfo).initCapacity(allocator, methods_count);
            defer methods.deinit();
            for (0..methods_count) |_| {
                const method = try self.read(ClassFile.MethodInfo);
                methods.appendAssumeCapacity(method);
            }

            const attributes_count = try self.read(u16); // size of `attributes` table
            var attributes = try std.ArrayList(ClassFile.AttributeInfo).initCapacity(allocator, attributes_count);
            defer attributes.deinit();
            for (0..attributes_count) |_| {
                const attribute = try self.read(ClassFile.AttributeInfo);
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
        CONSTANT_Reserved: u0,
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
        for (constant_pool.items(.tags), 0..) |_, i| {
            const constant_pool_entry = self.constant_pool.get(i);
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
};
