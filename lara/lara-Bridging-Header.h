//
//  lara-Bridging-Header.h
//  松果字体（基于 lara-f2，AGPL-3.0）
//

@import UIKit;
#import <Foundation/Foundation.h>

#import "krw_bridge.h"
#import "offsets.h"
#import "offsets_profile.h"
#import "utils.h"
#import "vnode.h"
#import "apfs.h"
#import "vfs.h"
#import "sbx.h"
#import "rc.h"
#import "RemoteCall.h"

// 已删 tweak 的空桩（见 classes/RemovedTweakStubs.m）
void cy_clear_external_proc(void);
void cy_clear_external_proc_preserving_theme(bool preserveTheme);
void cy_clear_external_proc_if_matches(RemoteCall * _Nullable proc, bool preserveTheme);
void cy_quiesce_external_proc(void);
void cy_resume_external_proc(void);
void cy_stop_all_status_overlays(void);
bool ch_remote_begin_operation(void);
void ch_remote_end_operation(void);
void ch_remote_begin_drain(void);
void ch_remote_wait_drain(void);
bool ch_remote_session_is_broken(void);
void ch_remote_set_session(RemoteCall * _Nullable proc);

#import <zlib.h>

@interface UIDevice(Private)
+ (BOOL)_hasHomeButton;
@end
