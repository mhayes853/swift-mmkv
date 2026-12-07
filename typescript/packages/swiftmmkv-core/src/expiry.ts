import { SWIFTMMKV_EXPIRY_DEFAULT, type RawExpiry, type SwiftMMKVRaw } from './raw.js';

/** How long a store keeps a written value. */
export type Expiry =
  | { readonly kind: 'never' }
  | { readonly kind: 'after'; readonly seconds: number }
  | { readonly kind: 'at'; readonly secondsSince1970: number };

export const Expiry = {
  /** Keep the value until it is explicitly removed. */
  never(): Expiry {
    return { kind: 'never' };
  },

  /** Keep the value for `seconds` from the moment it is written. */
  after(seconds: number): Expiry {
    return { kind: 'after', seconds };
  },

  /** Keep the value until `dateOrSecondsSince1970` (a `Date` or Unix timestamp in seconds). */
  at(dateOrSecondsSince1970: Date | number): Expiry {
    const secondsSince1970 =
      dateOrSecondsSince1970 instanceof Date
        ? dateOrSecondsSince1970.getTime() / 1000
        : dateOrSecondsSince1970;
    return { kind: 'at', secondsSince1970 };
  },
} as const;

export function encodeExpiry(raw: SwiftMMKVRaw, expiry: Expiry | undefined): RawExpiry {
  if (expiry === undefined) {
    return SWIFTMMKV_EXPIRY_DEFAULT;
  }
  switch (expiry.kind) {
    case 'never':
      return raw.swiftmmkv_expiry_never();
    case 'after':
      return raw.swiftmmkv_expiry_after(expiry.seconds);
    case 'at':
      return raw.swiftmmkv_expiry_at(expiry.secondsSince1970);
  }
}
