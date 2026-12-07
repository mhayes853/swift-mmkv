import { throwIfNotOk } from './errors.js';
import type { SwiftMMKVRaw } from './raw.js';

export function resolveDirectoryPath(dir: string | MMKVDirectory): string {
  return typeof dir === 'string' ? dir : dir.path;
}

/** Operations on the stores inside a directory, without opening them. */
export class MMKVDirectory {
  readonly path: string;
  readonly #raw: SwiftMMKVRaw;

  constructor(raw: SwiftMMKVRaw, path: string) {
    this.#raw = raw;
    this.path = path;
  }

  containsStore(id: string): boolean {
    return this.#raw.swiftmmkv_directory_contains_store(this.path, id);
  }

  isStoreValid(id: string): boolean {
    return this.#raw.swiftmmkv_directory_is_store_valid(this.path, id);
  }

  removeStore(id: string): boolean {
    const { status, removed } = this.#raw.swiftmmkv_directory_remove_store(this.path, id);
    throwIfNotOk(this.#raw, status);
    return removed;
  }

  removeAllStores(): number {
    const { status, count } = this.#raw.swiftmmkv_directory_remove_all_stores(this.path);
    throwIfNotOk(this.#raw, status);
    return count;
  }

  backUpStore(id: string, backup: string | MMKVDirectory): boolean {
    const { status, backedUp } = this.#raw.swiftmmkv_directory_back_up_store(
      this.path,
      id,
      resolveDirectoryPath(backup),
    );
    throwIfNotOk(this.#raw, status);
    return backedUp;
  }

  backUpAllStores(backup: string | MMKVDirectory): number {
    const { status, count } = this.#raw.swiftmmkv_directory_back_up_all_stores(
      this.path,
      resolveDirectoryPath(backup),
    );
    throwIfNotOk(this.#raw, status);
    return count;
  }

  restoreStore(id: string, backup: string | MMKVDirectory): boolean {
    const { status, restored } = this.#raw.swiftmmkv_directory_restore_store(
      this.path,
      id,
      resolveDirectoryPath(backup),
    );
    throwIfNotOk(this.#raw, status);
    return restored;
  }

  restoreAllStores(backup: string | MMKVDirectory): number {
    const { status, count } = this.#raw.swiftmmkv_directory_restore_all_stores(
      this.path,
      resolveDirectoryPath(backup),
    );
    throwIfNotOk(this.#raw, status);
    return count;
  }
}
