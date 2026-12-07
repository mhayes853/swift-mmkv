package dev.swiftmmkv.rn

import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.module.annotations.ReactModule
import com.facebook.react.turbomodule.core.CallInvokerHolderImpl
import java.io.File

@ReactModule(name = SwiftMMKVModule.NAME)
class SwiftMMKVModule(reactContext: ReactApplicationContext) :
  NativeSwiftMMKVSpec(reactContext) {

  private var installed = false

  override fun getName(): String = NAME

  override fun install(): Boolean {
    if (installed) {
      return true
    }
    val jsContext = reactApplicationContext.javaScriptContextHolder?.get() ?: 0L
    if (jsContext == 0L) {
      return false
    }
    val callInvokerHolder =
      reactApplicationContext.catalystInstance?.jsCallInvokerHolder as? CallInvokerHolderImpl
        ?: reactApplicationContext.jsCallInvokerHolder as? CallInvokerHolderImpl
        ?: return false
    installed = nativeInstall(jsContext, callInvokerHolder)
    return installed
  }

  override fun defaultDirectory(): String {
    return File(reactApplicationContext.filesDir, "mmkv").absolutePath
  }

  override fun appGroupDirectory(identifier: String): String? = null

  private external fun nativeInstall(
    jsiRuntimePtr: Long,
    callInvokerHolder: CallInvokerHolderImpl,
  ): Boolean

  companion object {
    const val NAME = "SwiftMMKV"

    init {
      System.loadLibrary("react_native_swiftmmkv")
    }
  }
}
