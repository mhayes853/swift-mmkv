import CMHKVCrypto

#if canImport(Darwin)
  import Darwin
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(WASILibc)
  import WASILibc
#endif

private final class DetachedThreadBox: Sendable {
  let body: @Sendable () -> Void

  init(_ body: @escaping @Sendable () -> Void) {
    self.body = body
  }
}

private func runDetachedThread(_ pointer: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
  guard let pointer else { return nil }
  Unmanaged<DetachedThreadBox>.fromOpaque(pointer).takeRetainedValue().body()
  return nil
}

/// Starts a detached POSIX thread running `body`.
@discardableResult
func startDetachedThread(_ body: @escaping @Sendable () -> Void) -> Bool {
  var attr = pthread_attr_t()
  pthread_attr_init(&attr)
  pthread_attr_setdetachstate(&attr, Int32(PTHREAD_CREATE_DETACHED))
  defer { pthread_attr_destroy(&attr) }

  let box = Unmanaged.passRetained(DetachedThreadBox(body))
  #if canImport(Darwin) || os(WASI)
    var thread: pthread_t?
  #else
    var thread = pthread_t()
  #endif
  if pthread_create(&thread, &attr, { runDetachedThread($0) }, box.toOpaque()) != 0 {
    box.release()
    return false
  }
  return true
}
