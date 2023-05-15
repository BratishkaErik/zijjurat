pub const PrimitiveDataTypes = struct {
    pub const NumericTypes = struct {
        pub const IntegralTypes = struct {
            /// Defaults to `0`
            pub const byte = i8;
            /// Defaults to `0`
            pub const short = i16;
            /// Defaults to `0`
            pub const int = i32;
            /// Defaults to `0`
            pub const long = i64;
            /// Representing Unicode code points in the Basic Multilingual Plane, defaults to `\u{0000}`
            pub const char = u16;
        };

        pub const FloatingPointTypes = struct {
            /// Defaults to `+0`
            pub const float = f32;
            /// Defaults to `+0`
            pub const double = f64;
        };
    };
    // boolean
    // returnAddress
};
