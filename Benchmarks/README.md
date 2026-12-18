# Benchmarks

Times the library, and compares it with MMKV's own C++ core (see
[`Reference/README.md`](../Reference/README.md)), using
[package-benchmark](https://github.com/ordo-one/package-benchmark). It is a package of its own
so that the library never depends on package-benchmark or on the C++ core.

```sh
cd Benchmarks
swift package --disable-sandbox benchmark
```

Every scenario that both can run is registered twice:

- `<scenario>/swift` measures the library through its public API, as an app uses it.
- `<scenario>/cxx` measures the C++ core through its C interface, with nothing of the library's
  in between.

So the `swift` figures include everything the library adds to the core: the gate that suspends
and closes a store, and telling listeners. To run some of them:

```sh
swift package --disable-sandbox benchmark --filter 'read\..*'
```

package-benchmark counts allocations with jemalloc when it is installed (`brew install
jemalloc`). Set `BENCHMARK_DISABLE_JEMALLOC=1` to build without it.

| Scenario | Measures |
| --- | --- |
| `write.int32`, `read.int32`, `write.string`, `read.string` | One operation over 10,000 keys, as in upstream's `MMKVPerformanceTest.mm` and `testGetStringSpeed` |
| `write.int32.singleKey` | A write to a store with one key, which the C++ core rewrites in place and the library appends |
| `write.string.encrypted` | A string write to an encrypted store |
| `write.{int32,string,string.encrypted}.sustained` | The average of 1,000,000 writes in a row to the same 10,000 keys. The median of a write misses most of the cost of the full write-backs that keep a store compact, because few writes pay for one; this includes them |
| `read.string.multiProcess` | A read from a multi-process store, which takes the file lock and checks the metadata |
| `write.{int32,double,string}.multiProcess` | A write to a multi-process store, which takes the file lock |
| `write.double.overwrite` | Writes that keep replacing 100 keys, so the file is compacted regularly |
| `keys` | Listing 10,000 keys |
| `open.plain`, `open.encrypted` | Opening a store of 10,000 strings and reading its count |
| `reload.append` | A read after another instance appended a value |
| `reload.full` | A read after another instance cleared the file and wrote 1,000 values |

Listeners are the library's alone, so these have no `cxx` counterpart. Compare them with the
same write without a listener:

| Scenario | Measures |
| --- | --- |
| `write.{int32,double,string}.subscribed/swift` | A write to a single-process store that something listens to, which keeps no fingerprints: the cost of telling the listener |
| `write.{int32,double,string}.tracked/swift` | A write to a multi-process store that something listens to, which also keeps a fingerprint of every value |
| `reload.full.{int32,double,string}.tracked/swift` | `reload.full` with a listener, so the reader fingerprints every value and compares them with the ones from before |

Results are reported, not gated.

## Baselines

The C++ core's figures say how the library compares with MMKV. Whether a change made the
library slower is a comparison with the library itself, which package-benchmark does with
baselines. Record one before a change, and compare after it:

```sh
swift package --disable-sandbox --allow-writing-to-package-directory \
  benchmark baseline update before --filter '.*/swift'
# make the change, then
swift package --disable-sandbox benchmark baseline compare before --filter '.*/swift'
```

`baseline check before` does the same and fails when a metric is worse by more than its
threshold. Baselines are kept in `.benchmarkBaselines`, per machine, and are not checked in:
figures from one machine say nothing about another.

## Memory

package-benchmark counts allocations but not how many bytes stay allocated, so memory has a tool
of its own, `MemoryReport`, which doesn't depend on package-benchmark and so also builds for
Android:

```sh
cd Benchmarks
swift run -c release MemoryReport              # 10,000 and 100,000 keys
swift run -c release MemoryReport 1000 50000   # other key counts
```

For the library and for the C++ core, plain and encrypted, it writes a store of strings, then
measures in a fresh child process opening and loading a copy of that store, then trimming it,
which rewrites the whole file. It reports:

| Column | Measures |
| --- | --- |
| Heap retained, Per key | Heap bytes still allocated after loading, in total and per key |
| Live allocations | Heap blocks still allocated after loading (Darwin only) |
| Footprint after open, after trim | The change in the process's footprint from before opening |
| Peak footprint | The highest footprint during opening and trimming (Darwin only) |

On Darwin the footprint is `phys_footprint`, what iOS counts against an app's memory limit. On
Linux and Android it is private dirty memory from `/proc/self/smaps_rollup`, which is what
Android's `dumpsys meminfo` reports as private dirty.

To run it on an Android device or emulator, build it with a Swift SDK for Android and push it,
with the NDK's C++ library, to the device:

```sh
swift build -c release --product MemoryReport --static-swift-stdlib \
  --swift-sdk swift-6.4.2-RELEASE_android --triple aarch64-unknown-linux-android28 \
  --scratch-path .build-android
adb push .build-android/out/Products/Release-android-aarch64/MemoryReport /data/local/tmp/
adb push "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so /data/local/tmp/
adb shell 'mkdir -p /data/local/tmp/mmkv && cd /data/local/tmp && LD_LIBRARY_PATH=. TMPDIR=/data/local/tmp/mmkv ./MemoryReport'
```

The SDK compiles C++ against libc++ headers newer than the NDK's library, which lacks
`std::__hash_memory`, so linking the C++ core into an executable for Android fails. The
`AndroidLibcxxShim` target defines it for the benchmark tools.
