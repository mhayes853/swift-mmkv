#pragma once

#import <Foundation/Foundation.h>
#import <React/RCTBridgeModule.h>

#ifdef RCT_NEW_ARCH_ENABLED
#import <RNSwiftMMKVSpec/RNSwiftMMKVSpec.h>
@interface SwiftMMKVModule : NSObject <NativeSwiftMMKVSpec>
#else
@interface SwiftMMKVModule : NSObject <RCTBridgeModule>
#endif

@end
