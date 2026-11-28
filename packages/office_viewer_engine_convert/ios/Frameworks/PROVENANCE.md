# OfficeOxide.xcframework

- Upstream: https://github.com/yfedoseev/office_oxide
- Tag: `v0.1.2` (cloned from the upstream repository above by the build script)
- Built by: `tool/build_ios_oxide.sh`
- License: MIT OR Apache-2.0 (see package THIRD_PARTY_LICENSES.md)
- Form: dynamic `OfficeOxide.framework` slices (`aarch64-apple-ios`, `aarch64-apple-ios-sim`)
- Why dynamic: Rust release LTO/staticlib emits LLVM bitcode Apple's linker
  cannot consume; the cdylib is a normal Mach-O with C FFI exports.

Dart loads via `DynamicLibrary.open('OfficeOxide.framework/OfficeOxide')`
(fallback: `DynamicLibrary.process()`).

Rebuild:
```bash
./tool/build_ios_oxide.sh
```

SHA-256 of the framework binaries as committed:

| Slice | SHA-256 |
|---|---|
| `ios-arm64` | `29bc8b26e041c04e9528fb27ff5d43b9dd42e5c540da84997e5855c9966d4316` |
| `ios-arm64-simulator` | `b3828d89baeb981a18a124f91babf417bfdfdf34aeb5d330c82f54fb26d28d10` |

Other platforms differ: the Android `.so` and the repo-only macOS test dylib
are prebuilt `v0.1.2` binaries from the
[SuiltaPico/office_oxide](https://github.com/SuiltaPico/office_oxide) fork, not
built from upstream. Whether the fork's `v0.1.2` equals upstream `v0.1.2` is
unverified. See `THIRD_PARTY_LICENSES.md`.
