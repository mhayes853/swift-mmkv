/*
 * Copyright 2008-2016 The OpenSSL Project Authors. All Rights Reserved.
 *
 * Licensed under the OpenSSL license (the "License").  You may not use
 * this file except in compliance with the License.  You can obtain a copy
 * in the file LICENSE in the source distribution or at
 * https://www.openssl.org/source/license.html
 */

/*
 * CFB-128 encryption and decryption, ported to C for swift-mmkv from MMKV v2.4.3
 * (Core/aes/openssl/openssl_cfb128.cpp), and MMKV's `secureWipe` from Core/aes/AESCrypt.cpp
 * (Tencent, BSD 3-Clause). The word-at-a-time
 * loops, which read through unaligned `size_t` pointers, are byte loops here; the results are
 * identical. See README.md.
 */

#include "aes_internal.h"

#include <string.h>

void swiftmmkv_aes_cfb128_encrypt(
  const uint8_t *in, uint8_t *out, size_t len, const swiftmmkv_aes_key *key, uint8_t *ivec,
  uint32_t *num) {
  if (!in || !out || len == 0) {
    return;
  }
#if defined(SWIFTMMKV_HAS_X86_AES)
  if (swiftmmkv_aes_uses_hardware()) {
    swiftmmkv_aes_x86_cfb128_encrypt(in, out, len, key, ivec, num);
    return;
  }
#endif
  uint32_t n = *num;

  while (n && len) {
    *(out++) = ivec[n] ^= *(in++);
    --len;
    n = (n + 1) & 15;
  }
  while (len >= 16) {
    swiftmmkv_aes_encrypt(ivec, ivec, key);
    uint64_t iv0, iv1, in0, in1;
    memcpy(&iv0, ivec, 8);
    memcpy(&iv1, ivec + 8, 8);
    memcpy(&in0, in, 8);
    memcpy(&in1, in + 8, 8);
    iv0 ^= in0;
    iv1 ^= in1;
    memcpy(ivec, &iv0, 8);
    memcpy(ivec + 8, &iv1, 8);
    memcpy(out, &iv0, 8);
    memcpy(out + 8, &iv1, 8);
    len -= 16;
    out += 16;
    in += 16;
  }
  if (len) {
    swiftmmkv_aes_encrypt(ivec, ivec, key);
    while (len--) {
      out[n] = ivec[n] ^= in[n];
      ++n;
    }
  }

  *num = n;
}

void swiftmmkv_aes_cfb128_decrypt(
  const uint8_t *in, uint8_t *out, size_t len, const swiftmmkv_aes_key *key, uint8_t *ivec,
  uint32_t *num) {
  if (!in || !out || len == 0) {
    return;
  }
#if defined(SWIFTMMKV_HAS_X86_AES)
  if (swiftmmkv_aes_uses_hardware()) {
    swiftmmkv_aes_x86_cfb128_decrypt(in, out, len, key, ivec, num);
    return;
  }
#endif
  uint32_t n = *num;

  while (n && len) {
    uint8_t c = *(in++);
    *(out++) = ivec[n] ^ c;
    ivec[n] = c;
    --len;
    n = (n + 1) & 15;
  }
  while (len >= 16) {
    swiftmmkv_aes_encrypt(ivec, ivec, key);
    uint64_t iv0, iv1, c0, c1;
    memcpy(&iv0, ivec, 8);
    memcpy(&iv1, ivec + 8, 8);
    memcpy(&c0, in, 8);
    memcpy(&c1, in + 8, 8);
    uint64_t p0 = iv0 ^ c0;
    uint64_t p1 = iv1 ^ c1;
    memcpy(ivec, &c0, 8);
    memcpy(ivec + 8, &c1, 8);
    memcpy(out, &p0, 8);
    memcpy(out + 8, &p1, 8);
    len -= 16;
    out += 16;
    in += 16;
  }
  if (len) {
    swiftmmkv_aes_encrypt(ivec, ivec, key);
    while (len--) {
      uint8_t c = in[n];
      out[n] = ivec[n] ^ c;
      ivec[n] = c;
      ++n;
    }
  }

  *num = n;
}

void swiftmmkv_secure_wipe(void *pointer, size_t length) {
  if (!pointer || length == 0) {
    return;
  }
  // Volatile writes cannot be removed as dead stores.
  volatile unsigned char *bytes = (volatile unsigned char *)pointer;
  while (length > 0) {
    *bytes++ = 0;
    --length;
  }
}
