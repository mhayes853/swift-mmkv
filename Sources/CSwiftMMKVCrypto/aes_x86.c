// Hardware-accelerated AES-128/192/256 and CFB-128 using x86_64 AES-NI instructions.
// Compiled only on x86_64 and dispatched at runtime after verifying CPUID leaf 1 ECX bit 25.

#if defined(__x86_64__)

#include "aes_internal.h"

#include <string.h>
#include <wmmintrin.h>

#define TARGET_AES __attribute__((target("aes,sse2")))

TARGET_AES static inline __m128i aes128Assist(__m128i temp1, __m128i temp2) {
  temp2 = _mm_shuffle_epi32(temp2, 0xff);
  __m128i temp3 = _mm_slli_si128(temp1, 0x04);
  temp1 = _mm_xor_si128(temp1, temp3);
  temp3 = _mm_slli_si128(temp3, 0x04);
  temp1 = _mm_xor_si128(temp1, temp3);
  temp3 = _mm_slli_si128(temp3, 0x04);
  temp1 = _mm_xor_si128(temp1, temp3);
  return _mm_xor_si128(temp1, temp2);
}

TARGET_AES static inline void aes192Assist(__m128i *temp1, __m128i *temp3, __m128i temp2) {
  temp2 = _mm_shuffle_epi32(temp2, 0x55);
  __m128i temp4 = _mm_slli_si128(*temp1, 0x04);
  *temp1 = _mm_xor_si128(*temp1, temp4);
  temp4 = _mm_slli_si128(temp4, 0x04);
  *temp1 = _mm_xor_si128(*temp1, temp4);
  temp4 = _mm_slli_si128(temp4, 0x04);
  *temp1 = _mm_xor_si128(*temp1, temp4);
  *temp1 = _mm_xor_si128(*temp1, temp2);
  temp2 = _mm_shuffle_epi32(*temp1, 0xff);
  temp4 = _mm_slli_si128(*temp3, 0x04);
  *temp3 = _mm_xor_si128(*temp3, temp4);
  *temp3 = _mm_xor_si128(*temp3, temp2);
}

TARGET_AES static inline void aes256Assist1(__m128i *temp1, __m128i temp2) {
  temp2 = _mm_shuffle_epi32(temp2, 0xff);
  __m128i temp4 = _mm_slli_si128(*temp1, 0x04);
  *temp1 = _mm_xor_si128(*temp1, temp4);
  temp4 = _mm_slli_si128(temp4, 0x04);
  *temp1 = _mm_xor_si128(*temp1, temp4);
  temp4 = _mm_slli_si128(temp4, 0x04);
  *temp1 = _mm_xor_si128(*temp1, temp4);
  *temp1 = _mm_xor_si128(*temp1, temp2);
}

TARGET_AES static inline void aes256Assist2(__m128i *temp1, __m128i *temp3) {
  __m128i temp4 = _mm_aeskeygenassist_si128(*temp1, 0x00);
  __m128i temp2 = _mm_shuffle_epi32(temp4, 0xaa);
  temp4 = _mm_slli_si128(*temp3, 0x04);
  *temp3 = _mm_xor_si128(*temp3, temp4);
  temp4 = _mm_slli_si128(temp4, 0x04);
  *temp3 = _mm_xor_si128(*temp3, temp4);
  temp4 = _mm_slli_si128(temp4, 0x04);
  *temp3 = _mm_xor_si128(*temp3, temp4);
  *temp3 = _mm_xor_si128(*temp3, temp2);
}

TARGET_AES int swiftmmkv_aes_x86_set_encrypt_key(
  const uint8_t *user_key, int bits, swiftmmkv_aes_key *key) {
  if (!user_key || !key) {
    return -1;
  }
  uint8_t *rk = (uint8_t *)key->rd_key;
  if (bits == 128) {
    __m128i k = _mm_loadu_si128((const __m128i *)user_key);
    _mm_storeu_si128((__m128i *)(rk + 0 * 16), k);
    k = aes128Assist(k, _mm_aeskeygenassist_si128(k, 0x01));
    _mm_storeu_si128((__m128i *)(rk + 1 * 16), k);
    k = aes128Assist(k, _mm_aeskeygenassist_si128(k, 0x02));
    _mm_storeu_si128((__m128i *)(rk + 2 * 16), k);
    k = aes128Assist(k, _mm_aeskeygenassist_si128(k, 0x04));
    _mm_storeu_si128((__m128i *)(rk + 3 * 16), k);
    k = aes128Assist(k, _mm_aeskeygenassist_si128(k, 0x08));
    _mm_storeu_si128((__m128i *)(rk + 4 * 16), k);
    k = aes128Assist(k, _mm_aeskeygenassist_si128(k, 0x10));
    _mm_storeu_si128((__m128i *)(rk + 5 * 16), k);
    k = aes128Assist(k, _mm_aeskeygenassist_si128(k, 0x20));
    _mm_storeu_si128((__m128i *)(rk + 6 * 16), k);
    k = aes128Assist(k, _mm_aeskeygenassist_si128(k, 0x40));
    _mm_storeu_si128((__m128i *)(rk + 7 * 16), k);
    k = aes128Assist(k, _mm_aeskeygenassist_si128(k, 0x80));
    _mm_storeu_si128((__m128i *)(rk + 8 * 16), k);
    k = aes128Assist(k, _mm_aeskeygenassist_si128(k, 0x1b));
    _mm_storeu_si128((__m128i *)(rk + 9 * 16), k);
    k = aes128Assist(k, _mm_aeskeygenassist_si128(k, 0x36));
    _mm_storeu_si128((__m128i *)(rk + 10 * 16), k);
    key->rounds = 10;
    return 0;
  }
  if (bits == 192) {
    __m128i temp1 = _mm_loadu_si128((const __m128i *)user_key);
    __m128i temp3 = _mm_setzero_si128();
    memcpy(&temp3, user_key + 16, 8);
    _mm_storeu_si128((__m128i *)(rk + 0 * 16), temp1);
    __m128i r1 = temp3;

    aes192Assist(&temp1, &temp3, _mm_aeskeygenassist_si128(temp3, 0x01));
    r1 = _mm_castpd_si128(_mm_shuffle_pd(_mm_castsi128_pd(r1), _mm_castsi128_pd(temp1), 0));
    _mm_storeu_si128((__m128i *)(rk + 1 * 16), r1);
    __m128i r2 =
      _mm_castpd_si128(_mm_shuffle_pd(_mm_castsi128_pd(temp1), _mm_castsi128_pd(temp3), 1));
    _mm_storeu_si128((__m128i *)(rk + 2 * 16), r2);

    aes192Assist(&temp1, &temp3, _mm_aeskeygenassist_si128(temp3, 0x02));
    _mm_storeu_si128((__m128i *)(rk + 3 * 16), temp1);
    __m128i r4 = temp3;

    aes192Assist(&temp1, &temp3, _mm_aeskeygenassist_si128(temp3, 0x04));
    r4 = _mm_castpd_si128(_mm_shuffle_pd(_mm_castsi128_pd(r4), _mm_castsi128_pd(temp1), 0));
    _mm_storeu_si128((__m128i *)(rk + 4 * 16), r4);
    __m128i r5 =
      _mm_castpd_si128(_mm_shuffle_pd(_mm_castsi128_pd(temp1), _mm_castsi128_pd(temp3), 1));
    _mm_storeu_si128((__m128i *)(rk + 5 * 16), r5);

    aes192Assist(&temp1, &temp3, _mm_aeskeygenassist_si128(temp3, 0x08));
    _mm_storeu_si128((__m128i *)(rk + 6 * 16), temp1);
    __m128i r7 = temp3;

    aes192Assist(&temp1, &temp3, _mm_aeskeygenassist_si128(temp3, 0x10));
    r7 = _mm_castpd_si128(_mm_shuffle_pd(_mm_castsi128_pd(r7), _mm_castsi128_pd(temp1), 0));
    _mm_storeu_si128((__m128i *)(rk + 7 * 16), r7);
    __m128i r8 =
      _mm_castpd_si128(_mm_shuffle_pd(_mm_castsi128_pd(temp1), _mm_castsi128_pd(temp3), 1));
    _mm_storeu_si128((__m128i *)(rk + 8 * 16), r8);

    aes192Assist(&temp1, &temp3, _mm_aeskeygenassist_si128(temp3, 0x20));
    _mm_storeu_si128((__m128i *)(rk + 9 * 16), temp1);
    __m128i r10 = temp3;

    aes192Assist(&temp1, &temp3, _mm_aeskeygenassist_si128(temp3, 0x40));
    r10 = _mm_castpd_si128(_mm_shuffle_pd(_mm_castsi128_pd(r10), _mm_castsi128_pd(temp1), 0));
    _mm_storeu_si128((__m128i *)(rk + 10 * 16), r10);
    __m128i r11 =
      _mm_castpd_si128(_mm_shuffle_pd(_mm_castsi128_pd(temp1), _mm_castsi128_pd(temp3), 1));
    _mm_storeu_si128((__m128i *)(rk + 11 * 16), r11);

    aes192Assist(&temp1, &temp3, _mm_aeskeygenassist_si128(temp3, 0x80));
    _mm_storeu_si128((__m128i *)(rk + 12 * 16), temp1);
    key->rounds = 12;
    return 0;
  }
  if (bits == 256) {
    __m128i temp1 = _mm_loadu_si128((const __m128i *)user_key);
    __m128i temp3 = _mm_loadu_si128((const __m128i *)(user_key + 16));
    _mm_storeu_si128((__m128i *)(rk + 0 * 16), temp1);
    _mm_storeu_si128((__m128i *)(rk + 1 * 16), temp3);

    aes256Assist1(&temp1, _mm_aeskeygenassist_si128(temp3, 0x01));
    _mm_storeu_si128((__m128i *)(rk + 2 * 16), temp1);
    aes256Assist2(&temp1, &temp3);
    _mm_storeu_si128((__m128i *)(rk + 3 * 16), temp3);

    aes256Assist1(&temp1, _mm_aeskeygenassist_si128(temp3, 0x02));
    _mm_storeu_si128((__m128i *)(rk + 4 * 16), temp1);
    aes256Assist2(&temp1, &temp3);
    _mm_storeu_si128((__m128i *)(rk + 5 * 16), temp3);

    aes256Assist1(&temp1, _mm_aeskeygenassist_si128(temp3, 0x04));
    _mm_storeu_si128((__m128i *)(rk + 6 * 16), temp1);
    aes256Assist2(&temp1, &temp3);
    _mm_storeu_si128((__m128i *)(rk + 7 * 16), temp3);

    aes256Assist1(&temp1, _mm_aeskeygenassist_si128(temp3, 0x08));
    _mm_storeu_si128((__m128i *)(rk + 8 * 16), temp1);
    aes256Assist2(&temp1, &temp3);
    _mm_storeu_si128((__m128i *)(rk + 9 * 16), temp3);

    aes256Assist1(&temp1, _mm_aeskeygenassist_si128(temp3, 0x10));
    _mm_storeu_si128((__m128i *)(rk + 10 * 16), temp1);
    aes256Assist2(&temp1, &temp3);
    _mm_storeu_si128((__m128i *)(rk + 11 * 16), temp3);

    aes256Assist1(&temp1, _mm_aeskeygenassist_si128(temp3, 0x20));
    _mm_storeu_si128((__m128i *)(rk + 12 * 16), temp1);
    aes256Assist2(&temp1, &temp3);
    _mm_storeu_si128((__m128i *)(rk + 13 * 16), temp3);

    aes256Assist1(&temp1, _mm_aeskeygenassist_si128(temp3, 0x40));
    _mm_storeu_si128((__m128i *)(rk + 14 * 16), temp1);
    key->rounds = 14;
    return 0;
  }
  return -2;
}

TARGET_AES static inline __m128i aesniEncryptBlock(__m128i block, const uint8_t *rk, int rounds) {
  block = _mm_xor_si128(block, _mm_loadu_si128((const __m128i *)rk));
  for (int i = 1; i < rounds; ++i) {
    block = _mm_aesenc_si128(block, _mm_loadu_si128((const __m128i *)(rk + i * 16)));
  }
  return _mm_aesenclast_si128(block, _mm_loadu_si128((const __m128i *)(rk + rounds * 16)));
}

TARGET_AES void swiftmmkv_aes_x86_encrypt(
  const uint8_t *in, uint8_t *out, const swiftmmkv_aes_key *key) {
  __m128i block = _mm_loadu_si128((const __m128i *)in);
  block = aesniEncryptBlock(block, (const uint8_t *)key->rd_key, key->rounds);
  _mm_storeu_si128((__m128i *)out, block);
}

TARGET_AES void swiftmmkv_aes_x86_cfb128_encrypt(
  const uint8_t *in, uint8_t *out, size_t len, const swiftmmkv_aes_key *key, uint8_t *ivec,
  uint32_t *num) {
  uint32_t n = *num;
  while (n && len) {
    *(out++) = ivec[n] ^= *(in++);
    --len;
    n = (n + 1) & 15;
  }
  if (len == 0) {
    *num = n;
    return;
  }
  const uint8_t *rk = (const uint8_t *)key->rd_key;
  int rounds = key->rounds;
  __m128i iv = _mm_loadu_si128((const __m128i *)ivec);
  while (len >= 16) {
    iv = aesniEncryptBlock(iv, rk, rounds);
    iv = _mm_xor_si128(iv, _mm_loadu_si128((const __m128i *)in));
    _mm_storeu_si128((__m128i *)out, iv);
    len -= 16;
    in += 16;
    out += 16;
  }
  if (len) {
    iv = aesniEncryptBlock(iv, rk, rounds);
    _mm_storeu_si128((__m128i *)ivec, iv);
    while (len--) {
      out[n] = ivec[n] ^= in[n];
      ++n;
    }
  } else {
    _mm_storeu_si128((__m128i *)ivec, iv);
  }
  *num = n;
}

TARGET_AES void swiftmmkv_aes_x86_cfb128_decrypt(
  const uint8_t *in, uint8_t *out, size_t len, const swiftmmkv_aes_key *key, uint8_t *ivec,
  uint32_t *num) {
  uint32_t n = *num;
  while (n && len) {
    uint8_t c = *(in++);
    *(out++) = ivec[n] ^ c;
    ivec[n] = c;
    --len;
    n = (n + 1) & 15;
  }
  if (len == 0) {
    *num = n;
    return;
  }
  const uint8_t *rk = (const uint8_t *)key->rd_key;
  int rounds = key->rounds;
  __m128i iv = _mm_loadu_si128((const __m128i *)ivec);

  // CFB-128 decryption depends only on previous ciphertext blocks, so 4 blocks run in parallel
  // through the AES-NI pipeline.
  if (len >= 64) {
    __m128i r0 = _mm_loadu_si128((const __m128i *)(rk + 0 * 16));
    __m128i rLast = _mm_loadu_si128((const __m128i *)(rk + rounds * 16));
    while (len >= 64) {
      __m128i c0 = _mm_loadu_si128((const __m128i *)(in + 0));
      __m128i c1 = _mm_loadu_si128((const __m128i *)(in + 16));
      __m128i c2 = _mm_loadu_si128((const __m128i *)(in + 32));
      __m128i c3 = _mm_loadu_si128((const __m128i *)(in + 48));

      __m128i b0 = _mm_xor_si128(iv, r0);
      __m128i b1 = _mm_xor_si128(c0, r0);
      __m128i b2 = _mm_xor_si128(c1, r0);
      __m128i b3 = _mm_xor_si128(c2, r0);

      for (int i = 1; i < rounds; ++i) {
        __m128i ri = _mm_loadu_si128((const __m128i *)(rk + i * 16));
        b0 = _mm_aesenc_si128(b0, ri);
        b1 = _mm_aesenc_si128(b1, ri);
        b2 = _mm_aesenc_si128(b2, ri);
        b3 = _mm_aesenc_si128(b3, ri);
      }
      b0 = _mm_aesenclast_si128(b0, rLast);
      b1 = _mm_aesenclast_si128(b1, rLast);
      b2 = _mm_aesenclast_si128(b2, rLast);
      b3 = _mm_aesenclast_si128(b3, rLast);

      _mm_storeu_si128((__m128i *)(out + 0), _mm_xor_si128(b0, c0));
      _mm_storeu_si128((__m128i *)(out + 16), _mm_xor_si128(b1, c1));
      _mm_storeu_si128((__m128i *)(out + 32), _mm_xor_si128(b2, c2));
      _mm_storeu_si128((__m128i *)(out + 48), _mm_xor_si128(b3, c3));

      iv = c3;
      len -= 64;
      in += 64;
      out += 64;
    }
  }

  while (len >= 16) {
    __m128i c = _mm_loadu_si128((const __m128i *)in);
    __m128i ks = aesniEncryptBlock(iv, rk, rounds);
    _mm_storeu_si128((__m128i *)out, _mm_xor_si128(ks, c));
    iv = c;
    len -= 16;
    in += 16;
    out += 16;
  }

  if (len) {
    iv = aesniEncryptBlock(iv, rk, rounds);
    _mm_storeu_si128((__m128i *)ivec, iv);
    while (len--) {
      uint8_t c = in[n];
      out[n] = ivec[n] ^ c;
      ivec[n] = c;
      ++n;
    }
  } else {
    _mm_storeu_si128((__m128i *)ivec, iv);
  }
  *num = n;
}

#else
typedef int swiftmmkv_aes_x86_unused;
#endif
