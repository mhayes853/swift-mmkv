# CMHKVCrypto

What the library needs of C. Most of it is the cryptography of MMKV's format: AES-128 and AES-256
in CFB-128 mode, MD5, which MMKV uses to name the files of a store whose identifier contains
special characters, and the CRC-32 MMKV checksums its data with.

The code is the OpenSSL-derived code MMKV v2.4.3 ships in `Core/aes/openssl`, ported once from
C++ to C. Using the same code as the copy of MMKV that react-native-mmkv links is what guarantees
both read and write the same bytes.
The licenses are in `LICENSE.TXT` (MMKV's, which includes OpenSSL's).

Beside the cryptography are three things Swift cannot do, or not on every platform the library
runs on: a recursive lock and atomic integers (in the header), and `log.c`, which writes the
library's log messages to standard error, or to the system log on Android, when nothing else
takes them.

| File | Source | Changes |
| --- | --- | --- |
| `aes_core.c` | `openssl_aes_core.cpp` | The `openssl` namespace and the per-platform function selection removed; functions renamed `mhkv_aes_portable_*`; only encryption kept, since CFB runs the cipher forwards in both directions |
| `aes_internal.h` | `openssl_aes_locl.h` | Only the macros and types the AES sources use |
| `aesv8-armx.S` | `openssl_aesv8-armx.S` | Routines renamed `mhkv_aes_armv8_*`; the crypto extension enabled with a directive rather than a compiler flag; only encryption kept |
| `aes_cfb128.c` | `openssl_cfb128.cpp` and `secureWipe` in `AESCrypt.cpp` | Loops that read through unaligned `size_t` pointers are byte loops, with identical results |
| `aes_dispatch.c` | MMKV's `initialize()` in `MMKV.cpp` | The same choice between the ARMv8 instructions and the portable code |
| `crc32.c` | `crc32/Checksum.h`, `crc32/crc32_armv8.cpp`, and the CRC32 check in MMKV's `initialize()` | The instructions are used on 64-bit ARM Apple platforms too, where MMKV uses zlib's `crc32`; 64-bit x86 uses its carry-less multiplication; WASI, which has no zlib, computes the checksum from tables; loads go through `memcpy` |
| `md5.c` | `openssl_md5_dgst.cpp`, `openssl_md5_locl.h`, `openssl_md32_common.h`, `openssl_md5_one.cpp` | Combined into one file, functions made `static` |

Every global symbol starts with `mhkv_`; `Scripts/check-symbols.sh` checks this. The code is
tested against the NIST SP 800-38A CFB-128 vectors and the RFC 1321 MD5 vectors in
`swift/Tests/MHKVCoreTests`, and on 64-bit ARM the assembly is checked against the portable code.
The CRC-32 is checked against zlib, however it is computed.

These files are not re-vendored when MMKV is updated. AES, CFB, MD5, and CRC-32 do not change; if
upstream's copies ever do, port the change by hand.
