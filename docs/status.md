# Project Status

## Implemented

A `.class` file parser targeting parts of the [Java SE 17](https://docs.oracle.com/javase/specs/jvms/se17/html/)
class file format:

- **Magic validation** — confirms the `0xCAFEBABE` header
- **Version** — reads `minor_version` / `major_version` (no range validation)
- **Constant pool** — 10 of 17 spec‑defined tag types:
  `Utf8`, `Integer`, `Float`, `Long`, `Double`, `Class`, `String`,
  `Fieldref`, `Methodref`, `NameAndType`
  (with `CONSTANT_Long` / `CONSTANT_Double` slot reservation)
  — tags `InterfaceMethodref`, `MethodHandle`, `MethodType`, `Dynamic`,
  `InvokeDynamic`, `Module`, and `Package` are **not implemented**;
  encountering them causes a panic
- **Access flags** — class-level, field-level, method-level (packed as Zig
  `packed struct(u16)` bitfields)
- **Interfaces** — array of constant-pool indices resolved to names
- **Fields** — access flags, name, descriptor, and raw attribute table
- **Methods** — access flags, name, descriptor, and raw attribute table
- **Attributes** — all attributes read as raw `[]u8` blobs; no structured
  decoding of any standard attribute (Code, ConstantValue, StackMapTable,
  BootstrapMethods, InnerClasses, etc.)
- **Memory management** — `std.heap.GeneralPurposeAllocator` throughout with
  `deinit` walking constant-pool owned strings, method and field attribute
  slices, and the top-level `ClassFile` struct

## Partially Implemented

- **`Code` attribute** — manually decoded from raw bytes in `src/main.zig`
  (lines 28–63): reads `max_stack`, `max_locals`, `code_length`, and the
  bytecode array. The exception table handling is fragile (only 1 entry
  supported). Sub-attribute parsing is **commented out** (TODO). Offset
  calculations for the exception-table and attributes-count fields contain
  errors.

## Missing

- Constant pool index bounds checks — `constant_pool.get(index - 1)` panics
  on out-of-bounds for malformed input
- No type‑correctness checks on constant pool references
- No version range validation (any minor/major accepted)
- No UTF‑8 well‑formedness check on `CONSTANT_Utf8` strings
- No field/method/interface count sanity checks
- `src/types.zig` defines JVM primitive type aliases (`byte`, `short`,
  `int`, `long`, `char`, `float`, `double`) but is **imported and unused**
  — dead code

## Under Exploration

Beyond parsing, the project does not yet load, link, or execute bytecode.
These areas remain open for investigation:

- Bytecode interpreter or JIT compilation
- Class loading and resolution
- Method area, heap, and garbage collection
- Native method invocation
- Verification and linking passes
