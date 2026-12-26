// A directory for WASI whose files are kept in the browser's origin private file system (OPFS).
//
// Swift reads and writes files synchronously. OPFS can do that in a worker, but only once a file has
// a handle, and it takes an asynchronous call to get one. So this opens a number of files in
// advance, and gives one a name when the module creates a file. SQLite's `opfs-sahpool` does the
// same.

import { Directory, Fd, Inode, PreopenDirectory, wasi } from "../node_modules/@bjorn3/browser_wasi_shim/dist/index.js";

// Each file in OPFS starts with the name it was given, padded with zeros. A free one has none.
const HEADER_SIZE = 4096;

/**
 * Opens the pool kept in the OPFS directory `name`, for the module to see as the directory `path`.
 *
 * It holds `capacity` files at most. A store uses three: its data, its metadata, and a journal while
 * it rewrites the data.
 */
export async function openPool(name, path, capacity) {
  const root = await navigator.storage.getDirectory();
  const directory = await root.getDirectoryHandle(name, { create: true });
  const files = [];
  try {
    for (let index = 0; index < capacity; index++) {
      const file = await directory.getFileHandle(`${index}`, { create: true });
      files.push(new PooledFile(await openHandle(file)));
    }
  } catch (error) {
    files.forEach((file) => file.handle.close());
    throw error;
  }
  return new Pool(path, files);
}

/**
 * Only one handle to a file can be open, across every tab. A page that was just reloaded can find
 * those of its last worker still open for a moment, so this tries for a second.
 */
async function openHandle(file) {
  for (let attempt = 1; ; attempt++) {
    try {
      return await file.createSyncAccessHandle();
    } catch (error) {
      if (error.name !== "NoModificationAllowedError" || attempt === 20) throw error;
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
  }
}

class Pool extends PreopenDirectory {
  constructor(path, files) {
    super(path, new Map());
    this.dir = new PoolDirectory(files);
  }

  path_unlink_file(name) {
    const file = this.dir.contents.get(name);
    if (file === undefined) return wasi.ERRNO_NOENT;
    this.dir.contents.delete(name);
    file.name = "";
    return wasi.ERRNO_SUCCESS;
  }

  // The shim renames a file by unlinking and linking it, which a page that closes in between would
  // lose the file to. A store does neither, unless it is backed up.
  path_unlink() {
    return { ret: wasi.ERRNO_NOTSUP, inode_obj: null };
  }

  path_link() {
    return wasi.ERRNO_NOTSUP;
  }
}

class PoolDirectory extends Directory {
  constructor(files) {
    super(new Map(files.filter((file) => file.name !== "").map((file) => [file.name, file])));
    this.files = files;
  }

  create_entry_for_path(name, isDirectory) {
    if (isDirectory || name.includes("/")) return { ret: wasi.ERRNO_NOTSUP, entry: null };
    const file = this.files.find((file) => file.isFree);
    if (file === undefined) return { ret: wasi.ERRNO_NOSPC, entry: null };
    const ret = attempt(() => {
      file.size = 0;
      file.name = name;
    });
    if (ret !== wasi.ERRNO_SUCCESS) return { ret, entry: null };
    this.contents.set(name, file);
    return { ret, entry: file };
  }
}

class PooledFile extends Inode {
  descriptorCount = 0;
  #name;

  constructor(handle) {
    super();
    this.handle = handle;
    const header = new Uint8Array(HEADER_SIZE);
    handle.read(header, { at: 0 });
    this.#name = new TextDecoder().decode(header.subarray(0, header.indexOf(0)));
  }

  get name() {
    return this.#name;
  }

  set name(name) {
    const header = new Uint8Array(HEADER_SIZE);
    const { read } = new TextEncoder().encodeInto(name, header.subarray(0, HEADER_SIZE - 1));
    if (read < name.length) throw new RangeError("The file's name is too long.");
    this.handle.write(header, { at: 0 });
    this.#name = name;
  }

  // As on any file system, a file that was deleted lasts until its last descriptor is closed.
  get isFree() {
    return this.name === "" && this.descriptorCount === 0;
  }

  get size() {
    return Math.max(0, this.handle.getSize() - HEADER_SIZE);
  }

  set size(size) {
    this.handle.truncate(HEADER_SIZE + size);
  }

  read(size, position) {
    const data = new Uint8Array(size);
    return data.subarray(0, this.handle.read(data, { at: HEADER_SIZE + position }));
  }

  write(data, position) {
    return this.handle.write(data, { at: HEADER_SIZE + position });
  }

  stat() {
    return new wasi.Filestat(this.ino, wasi.FILETYPE_REGULAR_FILE, BigInt(this.size));
  }

  path_open(flags) {
    const ret = attempt(() => {
      if (flags & wasi.OFLAGS_TRUNC) this.size = 0;
    });
    return { ret, fd_obj: ret === wasi.ERRNO_SUCCESS ? new PooledFileDescriptor(this) : null };
  }
}

class PooledFileDescriptor extends Fd {
  #position = 0;

  constructor(file) {
    super();
    this.file = file;
    file.descriptorCount++;
  }

  fd_close() {
    this.file.descriptorCount--;
    return wasi.ERRNO_SUCCESS;
  }

  fd_fdstat_get() {
    return { ret: wasi.ERRNO_SUCCESS, fdstat: new wasi.Fdstat(wasi.FILETYPE_REGULAR_FILE, 0) };
  }

  fd_filestat_get() {
    return { ret: wasi.ERRNO_SUCCESS, filestat: this.file.stat() };
  }

  fd_filestat_set_size(size) {
    return attempt(() => {
      this.file.size = Number(size);
    });
  }

  fd_sync() {
    return attempt(() => this.file.handle.flush());
  }

  fd_seek(offset, whence) {
    let start = 0;
    if (whence === wasi.WHENCE_CUR) start = this.#position;
    if (whence === wasi.WHENCE_END) start = this.file.size;
    const position = start + Number(offset);
    if (position < 0) return { ret: wasi.ERRNO_INVAL, offset: 0n };
    this.#position = position;
    return this.fd_tell();
  }

  fd_tell() {
    return { ret: wasi.ERRNO_SUCCESS, offset: BigInt(this.#position) };
  }

  fd_read(size) {
    const result = this.fd_pread(size, this.#position);
    this.#position += result.data.length;
    return result;
  }

  fd_pread(size, offset) {
    let data = new Uint8Array();
    const ret = attempt(() => {
      data = this.file.read(size, Number(offset));
    });
    return { ret, data };
  }

  fd_write(data) {
    const result = this.fd_pwrite(data, this.#position);
    this.#position += result.nwritten;
    return result;
  }

  fd_pwrite(data, offset) {
    let nwritten = 0;
    const ret = attempt(() => {
      nwritten = this.file.write(data, Number(offset));
    });
    return { ret, nwritten };
  }
}

/** Runs `body`, and returns what WASI calls the error it throws. */
function attempt(body) {
  try {
    body();
    return wasi.ERRNO_SUCCESS;
  } catch (error) {
    console.error(error);
    return error.name === "QuotaExceededError" ? wasi.ERRNO_NOSPC : wasi.ERRNO_IO;
  }
}
