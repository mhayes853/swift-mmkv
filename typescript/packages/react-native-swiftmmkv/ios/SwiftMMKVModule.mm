#import "SwiftMMKVModule.h"

#import <React/RCTBridge+Private.h>
#import <React/RCTCallInvokerModule.h>
#import <ReactCommon/RCTTurboModule.h>
#import <ReactCommon/RCTTurboModuleWithJSIBindings.h>

#include "SwiftMMKVHostObject.h"

@interface SwiftMMKVModule () <RCTCallInvokerModule, RCTTurboModuleWithJSIBindings>
@end

@implementation SwiftMMKVModule {
  BOOL _installed;
}

@synthesize bridge = _bridge;
@synthesize callInvoker = _callInvoker;

RCT_EXPORT_MODULE(SwiftMMKV)

+ (BOOL)requiresMainQueueSetup {
  return NO;
}

- (void)installJSIBindingsWithRuntime:(facebook::jsi::Runtime &)runtime
                          callInvoker:(const std::shared_ptr<facebook::react::CallInvoker> &)callInvoker {
  if (!_installed) {
    swiftmmkv::rn::installSwiftMMKVBindings(runtime, callInvoker);
    _installed = YES;
  }
}

- (NSNumber *)install {
  if (_installed) {
    return @YES;
  }
  RCTCxxBridge *cxxBridge = (RCTCxxBridge *)_bridge;
  if (cxxBridge != nil && cxxBridge.runtime != nullptr) {
    auto *runtime = static_cast<facebook::jsi::Runtime *>(cxxBridge.runtime);
    auto invoker = _callInvoker ? _callInvoker.callInvoker : cxxBridge.jsCallInvoker;
    if (runtime != nullptr && invoker != nullptr) {
      swiftmmkv::rn::installSwiftMMKVBindings(*runtime, invoker);
      _installed = YES;
      return @YES;
    }
  }
  return @NO;
}

- (NSString *)defaultDirectory {
  NSArray<NSString *> *paths =
    NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
  NSString *documents = paths.firstObject ?: NSTemporaryDirectory();
  return [documents stringByAppendingPathComponent:@"mmkv"];
}

- (NSString *_Nullable)appGroupDirectory:(NSString *)identifier {
  if (identifier.length == 0) {
    return nil;
  }
  NSURL *container =
    [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:identifier];
  if (container == nil) {
    return nil;
  }
  return [[container URLByAppendingPathComponent:@"mmkv" isDirectory:YES] path];
}

#ifdef RCT_NEW_ARCH_ENABLED
- (std::shared_ptr<facebook::react::TurboModule>)getTurboModule:
    (const facebook::react::ObjCTurboModule::InitParams &)params {
  return std::make_shared<facebook::react::NativeSwiftMMKVSpecJSI>(params);
}
#endif

@end
