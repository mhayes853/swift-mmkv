// The CRC-32 MMKV checksums its data with, computed as MMKV v2.4.3 does (`crc32/Checksum.h` and
// `crc32_armv8.cpp`): with the ARMv8 CRC32 instructions when the CPU has them, and with zlib's
// `crc32` otherwise. WASI has no zlib, so there the checksum is computed from tables, which 64-bit
// x86 also uses for short records.
//
// MMKV uses the instructions only on 64-bit ARM Linux and Android, and zlib on Apple platforms.
// Here they are used on 64-bit ARM Apple platforms too: Apple's zlib takes longer to set up a
// call than the instructions take over a typical record of a few dozen bytes. Both compute the
// same function, and the tests check that they agree.

#include "CMHKVCrypto.h"

#include <pthread.h>
#include <string.h>

// Slice-by-4 IEEE 802.3 CRC-32 tables (4 KB total, initialized once).
static uint32_t sliceTables[4][256];
static pthread_once_t sliceTablesOnce = PTHREAD_ONCE_INIT;

static void initSliceTables(void) {
  for (uint32_t i = 0; i < 256; ++i) {
    uint32_t c = i;
    for (int bit = 0; bit < 8; ++bit) {
      c = (c & 1) ? (0xedb88320u ^ (c >> 1)) : (c >> 1);
    }
    sliceTables[0][i] = c;
  }
  for (uint32_t i = 0; i < 256; ++i) {
    uint32_t c = sliceTables[0][i];
    for (int t = 1; t < 4; ++t) {
      c = sliceTables[0][c & 0xff] ^ (c >> 8);
      sliceTables[t][i] = c;
    }
  }
}

static inline uint32_t sliceBy4Checksum(uint32_t crc, const uint8_t *buf, size_t length) {
  pthread_once(&sliceTablesOnce, initSliceTables);
  crc = ~crc;
  while (length >= 4) {
    uint32_t word;
    memcpy(&word, buf, 4);
    crc ^= word;
    crc = sliceTables[3][crc & 0xff] ^ sliceTables[2][(crc >> 8) & 0xff]
        ^ sliceTables[1][(crc >> 16) & 0xff] ^ sliceTables[0][crc >> 24];
    buf += 4;
    length -= 4;
  }
  while (length--) {
    crc = sliceTables[0][(crc ^ *buf++) & 0xff] ^ (crc >> 8);
  }
  return ~crc;
}

uint32_t mhkv_crc32_portable(uint32_t crc, const uint8_t *buf, size_t length) {
  return length == 0 ? crc : sliceBy4Checksum(crc, buf, length);
}

#if defined(__wasi__)

uint32_t mhkv_crc32(uint32_t crc, const uint8_t *buf, size_t length) {
  return mhkv_crc32_portable(crc, buf, length);
}

bool mhkv_crc32_uses_hardware(void) { return false; }

#else

#include <limits.h>
#include <zlib.h>

static uint32_t zlibChecksum(uint32_t crc, const uint8_t *buf, size_t length) {
  uLong value = crc;
  // zlib takes an `unsigned int` length.
  while (length > 0) {
    uInt chunk = length > UINT_MAX ? UINT_MAX : (uInt)length;
    value = crc32(value, buf, chunk);
    buf += chunk;
    length -= chunk;
  }
  return (uint32_t)value;
}

uint32_t mhkv_crc32_zlib(uint32_t crc, const uint8_t *buf, size_t length) {
  return length == 0 ? crc : zlibChecksum(crc, buf, length);
}

#if defined(__aarch64__) && (defined(__linux__) || defined(__APPLE__))
#  include <stdatomic.h>
#  if defined(__linux__)
#    include <sys/auxv.h>
#    ifndef HWCAP_CRC32
#      define HWCAP_CRC32 (1 << 7)
#    endif
#  else
#    include <sys/sysctl.h>
#  endif

#  define TARGET_CRC __attribute__((target("crc")))

TARGET_CRC static inline uint32_t armv8Small(uint32_t crc, const uint8_t *buf, size_t length) {
  if (length >= 4) {
    uint32_t word;
    memcpy(&word, buf, 4);
    crc = __builtin_arm_crc32w(crc, word);
    buf += 4;
    length -= 4;
  }
  if (length >= 2) {
    uint16_t half;
    memcpy(&half, buf, 2);
    crc = __builtin_arm_crc32h(crc, half);
    buf += 2;
    length -= 2;
  }
  if (length >= 1) {
    crc = __builtin_arm_crc32b(crc, *buf);
  }
  return crc;
}

TARGET_CRC static uint32_t armv8Checksum(uint32_t crc, const uint8_t *buf, size_t length) {
  crc = ~crc;
  // Up to an 8-byte boundary, then eight bytes at a time.
  size_t misalignment = (size_t)(-(uintptr_t)buf) & 7;
  size_t head = length < misalignment ? length : misalignment;
  crc = armv8Small(crc, buf, head);
  buf += head;
  length -= head;
  for (; length >= 64; length -= 64, buf += 64) {
    uint64_t words[8];
    memcpy(words, buf, 64);
    crc = __builtin_arm_crc32d(crc, words[0]);
    crc = __builtin_arm_crc32d(crc, words[1]);
    crc = __builtin_arm_crc32d(crc, words[2]);
    crc = __builtin_arm_crc32d(crc, words[3]);
    crc = __builtin_arm_crc32d(crc, words[4]);
    crc = __builtin_arm_crc32d(crc, words[5]);
    crc = __builtin_arm_crc32d(crc, words[6]);
    crc = __builtin_arm_crc32d(crc, words[7]);
  }
  for (; length >= 8; length -= 8, buf += 8) {
    uint64_t word;
    memcpy(&word, buf, 8);
    crc = __builtin_arm_crc32d(crc, word);
  }
  crc = armv8Small(crc, buf, length);
  return ~crc;
}

// 0 until checked, then 1 for the instructions or 2 for zlib. Checking twice is harmless, so the
// race to store it is too.
static _Atomic int hardwareState = 0;

static bool checkHardware(void) {
#  if defined(__linux__)
  return (getauxval(AT_HWCAP) & HWCAP_CRC32) != 0;
#  elif defined(__ARM_FEATURE_CRC32)
  // The target's baseline CPU has them, as every Apple silicon Mac does.
  return true;
#  else
  int value = 0;
  size_t size = sizeof(value);
  return sysctlbyname("hw.optional.armv8_crc32", &value, &size, NULL, 0) == 0 && value != 0;
#  endif
}

static bool hasHardware(void) {
  int state = atomic_load_explicit(&hardwareState, memory_order_relaxed);
  if (state == 0) {
    state = checkHardware() ? 1 : 2;
    atomic_store_explicit(&hardwareState, state, memory_order_relaxed);
  }
  return state == 1;
}

uint32_t mhkv_crc32(uint32_t crc, const uint8_t *buf, size_t length) {
  if (length == 0) {
    return crc;
  }
  return hasHardware() ? armv8Checksum(crc, buf, length) : zlibChecksum(crc, buf, length);
}

bool mhkv_crc32_uses_hardware(void) { return hasHardware(); }

#elif defined(__x86_64__)
#  include <cpuid.h>
#  include <smmintrin.h>
#  include <stdatomic.h>
#  include <wmmintrin.h>

#  define TARGET_PCLMUL __attribute__((target("pclmul,sse4.1")))

TARGET_PCLMUL static inline __m128i fold128(__m128i x, __m128i k) {
  __m128i lo = _mm_clmulepi64_si128(x, k, 0x00);
  __m128i hi = _mm_clmulepi64_si128(x, k, 0x11);
  return _mm_xor_si128(lo, hi);
}

TARGET_PCLMUL static uint32_t pclmulChecksum(uint32_t crc, const uint8_t *buf, size_t length) {
  if (length < 16) {
    return sliceBy4Checksum(crc, buf, length);
  }
  const __m128i k1k2 = _mm_set_epi64x(0x1c6e41596LL, 0x154442bd4LL);
  const __m128i k3k4 = _mm_set_epi64x(0x0ccaa009eLL, 0x1751997d0LL);
  const __m128i k5k6 = _mm_set_epi64x(0x163cd6124LL, 0x0ccaa009eLL);
  const __m128i muPoly = _mm_set_epi64x(0x1db710641LL, 0x1f7011641LL);
  const __m128i mask32 = _mm_set_epi32(0, 0, 0, -1);

  __m128i x3;
  __m128i init = _mm_cvtsi32_si128((int)(~crc));
  if (length >= 64) {
    __m128i x0 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(buf + 0)), init);
    __m128i x1 = _mm_loadu_si128((const __m128i *)(buf + 16));
    __m128i x2 = _mm_loadu_si128((const __m128i *)(buf + 32));
    x3 = _mm_loadu_si128((const __m128i *)(buf + 48));
    buf += 64;
    length -= 64;

    while (length >= 64) {
      x0 = _mm_xor_si128(fold128(x0, k1k2), _mm_loadu_si128((const __m128i *)(buf + 0)));
      x1 = _mm_xor_si128(fold128(x1, k1k2), _mm_loadu_si128((const __m128i *)(buf + 16)));
      x2 = _mm_xor_si128(fold128(x2, k1k2), _mm_loadu_si128((const __m128i *)(buf + 32)));
      x3 = _mm_xor_si128(fold128(x3, k1k2), _mm_loadu_si128((const __m128i *)(buf + 48)));
      buf += 64;
      length -= 64;
    }
    x1 = _mm_xor_si128(fold128(x0, k3k4), x1);
    x2 = _mm_xor_si128(fold128(x1, k3k4), x2);
    x3 = _mm_xor_si128(fold128(x2, k3k4), x3);
  } else {
    x3 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)buf), init);
    buf += 16;
    length -= 16;
  }

  while (length >= 16) {
    x3 = _mm_xor_si128(fold128(x3, k3k4), _mm_loadu_si128((const __m128i *)buf));
    buf += 16;
    length -= 16;
  }

  // Fold 128 bits -> 64 bits, then Barrett-reduce to 32 bits.
  __m128i t = _mm_xor_si128(_mm_clmulepi64_si128(x3, k5k6, 0x00), _mm_srli_si128(x3, 8));
  t = _mm_xor_si128(_mm_clmulepi64_si128(_mm_and_si128(t, mask32), k5k6, 0x10), _mm_srli_si128(t, 4));
  __m128i q = _mm_and_si128(_mm_clmulepi64_si128(_mm_and_si128(t, mask32), muPoly, 0x00), mask32);
  __m128i r = _mm_xor_si128(_mm_clmulepi64_si128(q, muPoly, 0x10), t);
  uint32_t result = ~(uint32_t)_mm_extract_epi32(r, 1);

  if (length > 0) {
    result = sliceBy4Checksum(result, buf, length);
  }
  return result;
}

static _Atomic int hardwareState = 0;

static bool hasHardware(void) {
  int state = atomic_load_explicit(&hardwareState, memory_order_relaxed);
  if (state == 0) {
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    const unsigned int needed = (1u << 1) | (1u << 19);  // PCLMULQDQ | SSE4.1
    bool supported = __get_cpuid(1, &eax, &ebx, &ecx, &edx) && ((ecx & needed) == needed);
    state = supported ? 1 : 2;
    atomic_store_explicit(&hardwareState, state, memory_order_relaxed);
  }
  return state == 1;
}

uint32_t mhkv_crc32(uint32_t crc, const uint8_t *buf, size_t length) {
  if (length == 0) {
    return crc;
  }
  return hasHardware() ? pclmulChecksum(crc, buf, length) : sliceBy4Checksum(crc, buf, length);
}

bool mhkv_crc32_uses_hardware(void) { return hasHardware(); }

#else

uint32_t mhkv_crc32(uint32_t crc, const uint8_t *buf, size_t length) {
  return length == 0 ? crc : zlibChecksum(crc, buf, length);
}

bool mhkv_crc32_uses_hardware(void) { return false; }

#endif

#endif
