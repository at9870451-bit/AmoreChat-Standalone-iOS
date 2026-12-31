// 蜜桃农场 Objective-C++ 桥实现：逐一转发核心 pf_* C API，
// 无游戏逻辑。符号与 farm_core.h 对外 C API 一一对应（见文件尾核对表）。
#import "PeachFarmBridge.h"

#include "farm_core.h"

#include <climits>
#include <string>
#include <vector>

namespace {

// pf_save_json/pf_ta_state_json/pf_hud_text 的长度语义：
// 返回写入长度（不含结尾 0）；buf 不足时返回所需长度且不写半截。
// 先用栈缓冲试，超了按所需长度扩容再取一次。
NSString *stringFromPf(int (*fn)(PfGame *, char *, int), PfGame *game) {
    char stackBuf[1024];
    int needed = fn(game, stackBuf, (int)sizeof(stackBuf));
    if (needed < (int)sizeof(stackBuf)) {
        return [NSString stringWithUTF8String:stackBuf] ?: @"";
    }
    std::vector<char> buf((size_t)needed + 1);
    fn(game, buf.data(), (int)buf.size());
    return [NSString stringWithUTF8String:buf.data()] ?: @"";
}

NSString *hudText(PfGame *game, int which) {
    char stackBuf[512];
    int needed = pf_hud_text(game, which, stackBuf, (int)sizeof(stackBuf));
    if (needed < (int)sizeof(stackBuf)) {
        return [NSString stringWithUTF8String:stackBuf] ?: @"";
    }
    std::vector<char> buf((size_t)needed + 1);
    pf_hud_text(game, which, buf.data(), (int)buf.size());
    return [NSString stringWithUTF8String:buf.data()] ?: @"";
}

}  // namespace

@interface PeachFarmHudSnapshot ()
@property(nonatomic, readwrite) NSInteger coins;
@property(nonatomic, readwrite) NSInteger day;
@property(nonatomic, readwrite) float hour;
@property(nonatomic, readwrite) NSInteger toastSeq;
@property(nonatomic, readwrite) float bubbleX;
@property(nonatomic, readwrite) float bubbleY;
@property(nonatomic, readwrite) BOOL bubbleVisible;
@property(nonatomic, readwrite) BOOL nearTa;
@property(nonatomic, readwrite) float qualityScale;
@property(nonatomic, readwrite) BOOL qualityChanged;
@property(nonatomic, readwrite, copy) NSString *actionLabel;
@property(nonatomic, readwrite, copy) NSString *seedLabel;
@property(nonatomic, readwrite, copy) NSString *toast;
@property(nonatomic, readwrite, copy) NSString *bubble;
@end

@implementation PeachFarmHudSnapshot
@end

@implementation PeachFarmBridge {
    PfGame *_game;
    uint32_t _taColorARGB;
}

- (instancetype)initWithSeed:(uint64_t)seed taColorARGB:(uint32_t)taColorARGB {
    self = [super init];
    if (self) {
        _game = pf_create(seed);
        _taColorARGB = taColorARGB;
    }
    return self;
}

- (void)dealloc {
    if (_game) pf_destroy(_game);
}

- (void)loadSaveJSON:(NSString *)json {
    pf_load_save(_game, json ? json.UTF8String : nullptr);
}

- (NSString *)saveJSON {
    return stringFromPf(pf_save_json, _game);
}

- (NSString *)taStateJSON {
    return stringFromPf(pf_ta_state_json, _game);
}

- (BOOL)saveDirty {
    return pf_save_dirty(_game) != 0;
}

- (void)clearSaveDirty {
    pf_clear_save_dirty(_game);
}

- (void)interact {
    pf_interact(_game);
}

- (void)cycleSeed {
    pf_cycle_seed(_game);
}

+ (NSString *)shortSpeech:(NSString *)input {
    const char *source = input.UTF8String ?: "";
    char buf[512] = {};
    const int count = pf_short_speech(source, buf, static_cast<int>(sizeof buf));
    if (count <= 0 || count == INT_MAX) return @"";
    if (count < static_cast<int>(sizeof buf)) {
        return [NSString stringWithUTF8String:buf] ?: @"";
    }
    std::vector<char> extended(static_cast<size_t>(count) + 1);
    if (pf_short_speech(source, extended.data(), count + 1) != count) return @"";
    return [NSString stringWithUTF8String:extended.data()] ?: @"";
}

- (void)taSay:(NSString *)text {
    pf_ta_say(_game, text.UTF8String ?: "");
}

- (void)taMoveX:(double)x z:(double)z {
    pf_ta_move_to(_game, x, z);
}

- (void)taAction:(NSString *)action {
    pf_ta_action(_game, action.UTF8String ?: "");
}

- (void)setTaSpeaking:(BOOL)speaking {
    pf_set_ta_speaking(_game, speaking ? 1 : 0);
}

- (void)glSurfaceCreated {
    pf_gl_surface_created(_game, _taColorARGB);
}

- (void)glSurfaceChangedWidth:(NSInteger)width height:(NSInteger)height {
    pf_gl_surface_changed(_game, (int)width, (int)height);
}

- (BOOL)drawFrameWithDt:(float)dt
                   joyX:(float)joyX
                   joyY:(float)joyY
                 camYaw:(float)camYaw
               camPitch:(float)camPitch
            firstPerson:(BOOL)firstPerson {
    return pf_gl_draw_frame(_game, dt, joyX, joyY, camYaw, camPitch,
                            firstPerson ? 1 : 0) != 0;
}

- (NSString *)renderError {
    return stringFromPf(pf_gl_last_error, _game);
}

- (NSInteger)framesDrawn {
    return pf_gl_frames_drawn(_game);
}

- (PeachFarmHudSnapshot *)hudSnapshot {
    PfHud hud{};
    pf_hud(_game, &hud);
    PeachFarmHudSnapshot *snap = [[PeachFarmHudSnapshot alloc] init];
    snap.coins = hud.coins;
    snap.day = hud.day;
    snap.hour = hud.hour;
    snap.toastSeq = hud.toastSeq;
    snap.bubbleX = hud.bubbleX;
    snap.bubbleY = hud.bubbleY;
    snap.bubbleVisible = hud.bubbleVisible != 0;
    snap.nearTa = hud.nearTa != 0;
    snap.qualityScale = hud.qualityScale > 0 ? hud.qualityScale : 1.0f;
    snap.qualityChanged = hud.qualityChanged != 0;
    snap.actionLabel = hudText(_game, 0);
    snap.seedLabel = hudText(_game, 1);
    snap.toast = hudText(_game, 2);
    snap.bubble = hudText(_game, 3);
    return snap;
}

@end

// 桥接符号核对表（farm_core.h 对外 C API -> 本桥）：
// pf_create/pf_destroy        -> initWithSeed:taColorARGB:/dealloc
// pf_load_save                -> loadSaveJSON:
// pf_save_json                -> saveJSON
// pf_ta_state_json            -> taStateJSON
// pf_save_dirty               -> saveDirty
// pf_clear_save_dirty         -> clearSaveDirty
// pf_interact                 -> interact
// pf_cycle_seed               -> cycleSeed
// pf_ta_say                   -> taSay:
// pf_short_speech             -> +shortSpeech:
// pf_ta_move_to               -> taMoveX:z:
// pf_ta_action                -> taAction:
// pf_set_ta_speaking          -> setTaSpeaking:
// pf_update                   -> 不桥：纯逻辑推进供无头自测，
//                                iOS 走 pf_gl_draw_frame 内含推进
// pf_hud_text / pf_hud        -> hudSnapshot
// pf_gl_surface_created       -> glSurfaceCreated
// pf_gl_surface_changed       -> glSurfaceChangedWidth:height:
// pf_gl_draw_frame            -> drawFrameWithDt:joyX:joyY:camYaw:camPitch:firstPerson:
// pf_gl_last_error            -> renderError（fix53 渲染诊断）
// pf_gl_frames_drawn          -> framesDrawn（fix53 渲染自检）
