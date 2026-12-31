// 蜜桃农场 Objective-C++ 桥（fix50，C++ + Swift 薄壳）：
// 游戏逻辑/渲染/几何/动画/碰撞寻路/粒子/昼夜/存档序列化/
// AI 角色状态机/气泡投影排队全在共享 C++17 核心
// （AmoreChat/PeachFarmCpp/farm_*，与安卓 fix37 同一份源码），
// 本桥只把核心 extern "C" API（pf_*）逐一转发给 Swift 宿主，
// 不含任何游戏逻辑。选 Objective-C++ 桥而非 Swift C++ interop：
// interop 需工程级开关且会波及全工程 Swift 编译模式，桥接头
// 是 iOS 老路、编译把握最高，Swift 侧只见普通 ObjC 类。
//
// 线程约定（与核心一致）：所有方法只在 GL 线程串行调用。
// iOS 上 GLKView 的 draw 回调在主线程，宿主把 AI/UI 动作排进
// 命令队列、在每帧 draw 开头排空，故全程单线程、无锁。
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// HUD 快照：GL 线程生成、SwiftUI 原生渲染。
/// bubbleX/bubbleY 为 TA 头顶投影的屏幕比例坐标（0..1）。
@interface PeachFarmHudSnapshot : NSObject
@property(nonatomic, readonly) NSInteger coins;
@property(nonatomic, readonly) NSInteger day;
@property(nonatomic, readonly) float hour;
@property(nonatomic, readonly) NSInteger toastSeq;
@property(nonatomic, readonly) float bubbleX;
@property(nonatomic, readonly) float bubbleY;
@property(nonatomic, readonly) BOOL bubbleVisible;
@property(nonatomic, readonly) BOOL nearTa;
/// 兼容原 PfHud；fix54 固定全分辨率，仅调场景复杂度和宿主帧率。
@property(nonatomic, readonly) float qualityScale;
@property(nonatomic, readonly) BOOL qualityChanged;
@property(nonatomic, readonly, copy) NSString *actionLabel; // 空串=无动作
@property(nonatomic, readonly, copy) NSString *seedLabel;
@property(nonatomic, readonly, copy) NSString *toast;
@property(nonatomic, readonly, copy) NSString *bubble;      // 空串=无气泡
@end

@interface PeachFarmBridge : NSObject

/// seed 传当前时间戳即可（核心内部随机）；taColorARGB 为人设色。
- (instancetype)initWithSeed:(uint64_t)seed taColorARGB:(uint32_t)taColorARGB;

/// 存档：序列化/反序列化在 C++，宿主只负责按人设落盘/读出。
/// json 为 nil 表示无存档；v2/v3 原样透传；只有旧 Swift 对象需适配。
- (void)loadSaveJSON:(nullable NSString *)json;
- (NSString *)saveJSON;
- (NSString *)taStateJSON;
@property(nonatomic, readonly) BOOL saveDirty;
- (void)clearSaveDirty;

/// 同一条口语短句用于 TTS 和气泡；不建立游戏实例。
+ (NSString *)shortSpeech:(NSString *)input NS_SWIFT_NAME(shortSpeech(_:));

/// 玩家/AI 动作（AI 决策结果下发 C++ 状态机）。
- (void)interact;
- (void)cycleSeed;
- (void)taSay:(NSString *)text;
- (void)taMoveX:(double)x z:(double)z;
- (void)taAction:(NSString *)action; // farm/feed/home/sit/sleep/follow/idle
- (void)setTaSpeaking:(BOOL)speaking;

/// GL 生命周期（OpenGL ES 上下文已 current 时调用，ES3 主路径/ES2 降级）。
- (void)glSurfaceCreated;
- (void)glSurfaceChangedWidth:(NSInteger)width height:(NSInteger)height;
/// 一帧：逻辑推进 + C++ 渲染 + 气泡投影。返回 YES=刚走近 TA。
/// joyX/joyY 为摇杆屏幕方向（右/下为正，与安卓宿主同约定）。
- (BOOL)drawFrameWithDt:(float)dt
                   joyX:(float)joyX
                   joyY:(float)joyY
                 camYaw:(float)camYaw
               camPitch:(float)camPitch
            firstPerson:(BOOL)firstPerson;
/// 渲染诊断（fix53）：空串=正常；降级在用或着色器/GL 错误时为说明。
@property(nonatomic, readonly, copy) NSString *renderError;
/// C++ 已实际绘制帧数（宿主自检渲染循环是否在跑）。
@property(nonatomic, readonly) NSInteger framesDrawn;
- (PeachFarmHudSnapshot *)hudSnapshot;

@end

NS_ASSUME_NONNULL_END
