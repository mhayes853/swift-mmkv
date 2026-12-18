// The cryptography MMKV's core needs: AES-128 and AES-256 in CFB-128 mode, and MD5. Also the
// CRC-32 it checksums its data with.
//
// This is the OpenSSL-derived code MMKV ships, ported out of its C++ namespace into C. Every
// symbol starts with `swiftmmkv_`, so it cannot collide with the copy of MMKV that
// react-native-mmkv links into the same app. See README.md beside this directory.

#ifndef CSWIFTMMKVCRYPTO_H
#define CSWIFTMMKVCRYPTO_H

#include <pthread.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__APPLE__)
#  include <os/lock.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

/// An expanded AES key. Its layout is shared by the portable C implementation and the ARMv8
/// assembly, but a key expanded by one must only be used with the same one.
typedef struct swiftmmkv_aes_key {
  uint32_t rd_key[60];
  int32_t rounds;
} swiftmmkv_aes_key;

/// Expands `user_key`, of `bits` bits (128, 192, or 256), for encryption.
///
/// - Returns: 0 on success, -1 for a null argument, -2 for an unsupported size.
int swiftmmkv_aes_set_encrypt_key(
  const uint8_t *_Nonnull user_key, int bits, swiftmmkv_aes_key *_Nonnull key);

/// Encrypts one 16-byte block. `in` and `out` may be the same.
void swiftmmkv_aes_encrypt(
  const uint8_t *_Nonnull in, uint8_t *_Nonnull out, const swiftmmkv_aes_key *_Nonnull key);

/// Whether the functions above use the ARMv8 AES instructions rather than the portable C
/// implementation.
bool swiftmmkv_aes_uses_hardware(void);

// The portable C implementation, always available, so tests can compare it with the assembly.

int swiftmmkv_aes_portable_set_encrypt_key(
  const uint8_t *_Nonnull user_key, int bits, swiftmmkv_aes_key *_Nonnull key);
void swiftmmkv_aes_portable_encrypt(
  const uint8_t *_Nonnull in, uint8_t *_Nonnull out, const swiftmmkv_aes_key *_Nonnull key);

/// Encrypts `length` bytes in CFB-128 mode, continuing the stream described by `ivec` and `num`.
///
/// `ivec` is 16 bytes and `num` is how far into the current block the stream is (0 to 15). Both
/// are updated, so successive calls encrypt one continuous stream. `in` and `out` may be the
/// same. This is OpenSSL's `AES_cfb128_encrypt`.
void swiftmmkv_aes_cfb128_encrypt(
  const uint8_t *_Nullable in, uint8_t *_Nullable out, size_t length,
  const swiftmmkv_aes_key *_Nonnull key, uint8_t *_Nonnull ivec, uint32_t *_Nonnull num);

/// Decrypts `length` bytes in CFB-128 mode, continuing the stream described by `ivec` and `num`.
void swiftmmkv_aes_cfb128_decrypt(
  const uint8_t *_Nullable in, uint8_t *_Nullable out, size_t length,
  const swiftmmkv_aes_key *_Nonnull key, uint8_t *_Nonnull ivec, uint32_t *_Nonnull num);

/// Overwrites `length` bytes at `pointer` with zeros in a way the compiler cannot remove, for
/// wiping keys. This is MMKV's `secureWipe` (in `AESCrypt.cpp`).
void swiftmmkv_secure_wipe(void *_Nullable pointer, size_t length);

/// Writes the 16-byte MD5 digest of `length` bytes at `data` to `digest`.
void swiftmmkv_md5_digest(
  const uint8_t *_Nullable data, size_t length, uint8_t *_Nonnull digest);

/// Continues the CRC-32 `crc` over `length` bytes at `data`, as zlib's `crc32` does. Start from 0.
///
/// This uses the ARMv8 CRC32 instructions on 64-bit ARM when the CPU has them, and zlib's `crc32`
/// everywhere else.
uint32_t swiftmmkv_crc32(uint32_t crc, const uint8_t *_Nullable data, size_t length);

/// Whether ``swiftmmkv_crc32`` uses the ARMv8 CRC32 instructions rather than zlib.
bool swiftmmkv_crc32_uses_hardware(void);

/// ``swiftmmkv_crc32`` computed with zlib only, so tests can compare it with the instructions.
uint32_t swiftmmkv_crc32_zlib(uint32_t crc, const uint8_t *_Nullable data, size_t length);

// A recursive lock built over `os_unfair_lock` on Apple platforms and a non-recursive
// `pthread_mutex_t` elsewhere, with an atomic owner check for recursion and an in-use flag for
// `StoreLock`. Defined `static inline` so every call stays in the caller without extra symbols.

typedef struct swiftmmkv_recursive_lock {
#if defined(__APPLE__)
  os_unfair_lock raw_lock;
#else
  pthread_mutex_t raw_lock;
#endif
  uintptr_t owner;
  uint32_t depth;
  bool is_accessing;
} swiftmmkv_recursive_lock;

static inline void swiftmmkv_recursive_lock_init(swiftmmkv_recursive_lock *_Nonnull lock) {
#if defined(__APPLE__)
  lock->raw_lock = OS_UNFAIR_LOCK_INIT;
#else
  pthread_mutexattr_t attr;
  pthread_mutexattr_init(&attr);
  pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_NORMAL);
  pthread_mutex_init(&lock->raw_lock, &attr);
  pthread_mutexattr_destroy(&attr);
#endif
  lock->owner = 0;
  lock->depth = 0;
  lock->is_accessing = false;
}

static inline void swiftmmkv_recursive_lock_destroy(swiftmmkv_recursive_lock *_Nonnull lock) {
#if !defined(__APPLE__)
  pthread_mutex_destroy(&lock->raw_lock);
#else
  (void)lock;
#endif
}

static inline void swiftmmkv_raw_lock(swiftmmkv_recursive_lock *_Nonnull lock) {
#if defined(__APPLE__)
  os_unfair_lock_lock(&lock->raw_lock);
#else
  pthread_mutex_lock(&lock->raw_lock);
#endif
}

static inline bool swiftmmkv_raw_trylock(swiftmmkv_recursive_lock *_Nonnull lock) {
#if defined(__APPLE__)
  return os_unfair_lock_trylock(&lock->raw_lock);
#else
  return pthread_mutex_trylock(&lock->raw_lock) == 0;
#endif
}

static inline void swiftmmkv_raw_unlock(swiftmmkv_recursive_lock *_Nonnull lock) {
#if defined(__APPLE__)
  os_unfair_lock_unlock(&lock->raw_lock);
#else
  pthread_mutex_unlock(&lock->raw_lock);
#endif
}

static inline void swiftmmkv_recursive_lock_lock(swiftmmkv_recursive_lock *_Nonnull lock) {
  uintptr_t self = (uintptr_t)pthread_self();
  if (__atomic_load_n(&lock->owner, __ATOMIC_RELAXED) == self) {
    lock->depth += 1;
    return;
  }
  swiftmmkv_raw_lock(lock);
  __atomic_store_n(&lock->owner, self, __ATOMIC_RELAXED);
  lock->depth = 1;
}

static inline bool swiftmmkv_recursive_lock_trylock(swiftmmkv_recursive_lock *_Nonnull lock) {
  uintptr_t self = (uintptr_t)pthread_self();
  if (__atomic_load_n(&lock->owner, __ATOMIC_RELAXED) == self) {
    lock->depth += 1;
    return true;
  }
  if (!swiftmmkv_raw_trylock(lock)) {
    return false;
  }
  __atomic_store_n(&lock->owner, self, __ATOMIC_RELAXED);
  lock->depth = 1;
  return true;
}

static inline void swiftmmkv_recursive_lock_unlock(swiftmmkv_recursive_lock *_Nonnull lock) {
  lock->depth -= 1;
  if (__builtin_expect(lock->depth == 0, 1)) {
    __atomic_store_n(&lock->owner, 0, __ATOMIC_RELAXED);
    swiftmmkv_raw_unlock(lock);
  }
}

// Acquires the lock if needed and marks the protected state as in use.
// Returns 1 if this call acquired the lock, 2 if this thread already held it, or 0 if the
// protected state is already in use on this thread.
static inline int swiftmmkv_recursive_lock_enter(swiftmmkv_recursive_lock *_Nonnull lock) {
  uintptr_t self = (uintptr_t)pthread_self();
  if (__atomic_load_n(&lock->owner, __ATOMIC_RELAXED) == self) {
    if (__builtin_expect(lock->is_accessing, 0)) {
      return 0;
    }
    lock->is_accessing = true;
    return 2;
  }
  swiftmmkv_raw_lock(lock);
  __atomic_store_n(&lock->owner, self, __ATOMIC_RELAXED);
  lock->depth = 1;
  lock->is_accessing = true;
  return 1;
}

// Non-blocking variant of `swiftmmkv_recursive_lock_enter`.
// Returns 1 if acquired, 2 if already held by this thread, or 0 if contended or already in use.
static inline int swiftmmkv_recursive_lock_try_enter(swiftmmkv_recursive_lock *_Nonnull lock) {
  uintptr_t self = (uintptr_t)pthread_self();
  if (__atomic_load_n(&lock->owner, __ATOMIC_RELAXED) == self) {
    if (lock->is_accessing) {
      return 0;
    }
    lock->is_accessing = true;
    return 2;
  }
  if (!swiftmmkv_raw_trylock(lock)) {
    return 0;
  }
  __atomic_store_n(&lock->owner, self, __ATOMIC_RELAXED);
  lock->depth = 1;
  lock->is_accessing = true;
  return 1;
}

static inline void swiftmmkv_recursive_lock_leave(
  swiftmmkv_recursive_lock *_Nonnull lock, int token) {
  lock->is_accessing = false;
  if (token == 1) {
    swiftmmkv_recursive_lock_unlock(lock);
  }
}

/// Writes a log message to standard error, or on Android to the system log, which is where the
/// core's messages go until the app gives them a handler. `level` is 1 for information, 2 for a
/// warning, and 3 for an error.
void swiftmmkv_log_write(int32_t level, const char *_Nonnull function, const char *_Nonnull message);

// Atomic integers. Swift only has them from the 2024 Apple releases on, and a store counts the
// operations under way on it with one, on every read and write.

static inline int64_t swiftmmkv_atomic_add(int64_t *_Nonnull value, int64_t delta) {
  return __atomic_add_fetch(value, delta, __ATOMIC_SEQ_CST);
}
static inline int64_t swiftmmkv_atomic_load(const int64_t *_Nonnull value) {
  return __atomic_load_n(value, __ATOMIC_SEQ_CST);
}
static inline void swiftmmkv_atomic_store(int64_t *_Nonnull value, int64_t new_value) {
  __atomic_store_n(value, new_value, __ATOMIC_SEQ_CST);
}

#ifdef __cplusplus
}
#endif

#endif
