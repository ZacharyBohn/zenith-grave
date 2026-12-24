//
//  Generated file. Do not edit.
//

// clang-format off

#import "GeneratedPluginRegistrant.h"

#if __has_include(<flutter3d_pointer_lock/Flutter3dPointerLockPlugin.h>)
#import <flutter3d_pointer_lock/Flutter3dPointerLockPlugin.h>
#else
@import flutter3d_pointer_lock;
#endif

#if __has_include(<flutter_soloud/FlutterSoloudPlugin.h>)
#import <flutter_soloud/FlutterSoloudPlugin.h>
#else
@import flutter_soloud;
#endif

#if __has_include(<gamepads_darwin/GamepadsDarwinPlugin.h>)
#import <gamepads_darwin/GamepadsDarwinPlugin.h>
#else
@import gamepads_darwin;
#endif

@implementation GeneratedPluginRegistrant

+ (void)registerWithRegistry:(NSObject<FlutterPluginRegistry>*)registry {
  [Flutter3dPointerLockPlugin registerWithRegistrar:[registry registrarForPlugin:@"Flutter3dPointerLockPlugin"]];
  [FlutterSoloudPlugin registerWithRegistrar:[registry registrarForPlugin:@"FlutterSoloudPlugin"]];
  [GamepadsDarwinPlugin registerWithRegistrar:[registry registrarForPlugin:@"GamepadsDarwinPlugin"]];
}

@end
