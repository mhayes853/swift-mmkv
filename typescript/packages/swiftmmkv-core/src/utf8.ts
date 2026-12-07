// Portable UTF-8 encoding without depending on Node Buffer or DOM lib types.

interface MinimalTextEncoder {
  encode(input: string): Uint8Array;
}

let cachedEncoder: MinimalTextEncoder | null | undefined;

export function encodeUtf8(text: string): Uint8Array {
  if (cachedEncoder === undefined) {
    const ctor = (globalThis as { TextEncoder?: new () => MinimalTextEncoder }).TextEncoder;
    cachedEncoder = typeof ctor === 'function' ? new ctor() : null;
  }
  if (cachedEncoder !== null) {
    return cachedEncoder.encode(text);
  }
  // Pure-JS UTF-8 fallback (e.g. Hermes configurations without TextEncoder).
  const out: number[] = [];
  for (let i = 0; i < text.length; i++) {
    let code = text.charCodeAt(i);
    if (code < 0x80) {
      out.push(code);
    } else if (code < 0x800) {
      out.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f));
    } else if ((code & 0xfc00) === 0xd800 && i + 1 < text.length) {
      const next = text.charCodeAt(i + 1);
      if ((next & 0xfc00) === 0xdc00) {
        i++;
        code = 0x10000 + (((code & 0x3ff) << 10) | (next & 0x3ff));
        out.push(
          0xf0 | (code >> 18),
          0x80 | ((code >> 12) & 0x3f),
          0x80 | ((code >> 6) & 0x3f),
          0x80 | (code & 0x3f),
        );
      } else {
        out.push(0xef, 0xbf, 0xbd);
      }
    } else if ((code & 0xf800) === 0xd800) {
      out.push(0xef, 0xbf, 0xbd);
    } else {
      out.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f));
    }
  }
  return new Uint8Array(out);
}
