#include <ReactCommon/CallInvokerHolder.h>
#include <fbjni/fbjni.h>
#include <jni.h>
#include <jsi/jsi.h>

#include "SwiftMMKVHostObject.h"

namespace {

using facebook::jni::alias_ref;
using facebook::react::CallInvokerHolder;

} // namespace

extern "C" JNIEXPORT jboolean JNICALL
Java_dev_swiftmmkv_rn_SwiftMMKVModule_nativeInstall(
  JNIEnv *env,
  jobject /* thiz */,
  jlong jsiRuntimePtr,
  jobject callInvokerHolderObj) {
  auto *runtime = reinterpret_cast<facebook::jsi::Runtime *>(jsiRuntimePtr);
  if (runtime == nullptr || callInvokerHolderObj == nullptr) {
    return JNI_FALSE;
  }

  auto holder = facebook::jni::make_local(
    reinterpret_cast<CallInvokerHolder::javaobject>(callInvokerHolderObj));
  auto callInvoker = holder->cthis()->getCallInvoker();
  if (!callInvoker) {
    return JNI_FALSE;
  }

  try {
    swiftmmkv::rn::installSwiftMMKVBindings(*runtime, callInvoker);
    return JNI_TRUE;
  } catch (const std::exception &e) {
    jclass exClass = env->FindClass("java/lang/RuntimeException");
    if (exClass != nullptr) {
      env->ThrowNew(exClass, e.what());
    }
    return JNI_FALSE;
  }
}
