# zijjurat — A JVM in Zig

**zijjurat** is a Java Virtual Machine implementation from scratch, written in
[Zig](https://ziglang.org/). It is in its earliest days — right now it parses
compiled `.class` files, validates the `0xCAFEBABE` magic, and walks every
corner of the class file format: the constant pool, access flags, fields,
methods, and attributes.

Why Zig? Because the intersection of “systems-level control” and “modern
ergonomics” makes it an unusually interesting language to build a runtime in.
This project is both a learning vehicle and a serious attempt at a minimal,
correct JVM.

---

## Quick Start

**Prerequisites:** [Zig 0.14](https://ziglang.org/download/)

```shell
git clone https://github.com/<you>/zijjurat
cd zijjurat
zig build run
```

The program reads `Add.class` (a tiny compiled Java class with one method),
parses it, and prints the full structure to the terminal — constant pool entries,
method tables, `Code` attributes, exception tables, and all.

To try your own class:

1. Compile it: `javac YourClass.java`
2. Change the filename in `src/main.zig` from `"Add.class"` to `"YourClass.class"`
3. Run `zig build run`

---

## Project Status

**Implemented**

The parser reads the top-level class file structure — magic, version,
constant pool (10 of 17 JVM‑specified tag types), access flags, class
hierarchy, fields, and methods. All attributes are stored as raw byte
arrays; the `Code` attribute receives partial inline decoding in the
driver program.

**Under exploration**

The engine that would load, link, and execute the parsed bytecode
has not yet been built.

See [`docs/status.md`](docs/status.md) for the technical breakdown.

---

## License

Copyright © The zijjurat contributors.

This project is **Free Software** — it is distributed under the terms of the
**GNU Affero General Public License v3.0 or later** (SPDX: AGPL‑3.0‑or‑later).
See the [`LICENSE`](./LICENSE) file for the full text.
