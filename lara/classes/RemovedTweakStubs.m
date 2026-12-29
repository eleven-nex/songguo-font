//
//  RemovedTweakStubs.m
//  松果字体（基于 lara-f2，AGPL-3.0）
//
//  cyanide 状态栏/主题等 tweak 已删除；laramgr 生命周期里对它们的
//  清理调用保留为空操作，避免大改核心链。无 tweak 在跑时本就无事可清。
//

#import <Foundation/Foundation.h>
#include <stdbool.h>

@class RemoteCall;

void cy_clear_external_proc(void) {}
void cy_clear_external_proc_preserving_theme(bool preserveTheme) { (void)preserveTheme; }
void cy_clear_external_proc_if_matches(RemoteCall * _Nullable proc, bool preserveTheme) {
    (void)proc; (void)preserveTheme;
}
void cy_quiesce_external_proc(void) {}
void cy_resume_external_proc(void) {}
void cy_stop_all_status_overlays(void) {}
bool ch_remote_begin_operation(void) { return true; }
void ch_remote_end_operation(void) {}
void ch_remote_begin_drain(void) {}
void ch_remote_wait_drain(void) {}
bool ch_remote_session_is_broken(void) { return false; }
void ch_remote_set_session(RemoteCall * _Nullable proc) { (void)proc; }
