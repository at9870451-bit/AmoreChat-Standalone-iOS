// 蜜桃农场共享核心（C++17，平台无关）：游戏逻辑 + 对外 C API。
// Android 经 JNI、iOS 经 Objective-C++ 桥接共用同一份源码；
// 零外部模型/素材文件，全部程序化建模（见 farm_geometry）。
// 线程约定：所有 pf_* 调用必须在同一线程（GL 线程）串行执行，
// 宿主侧用命令队列把 AI/UI 动作投递到 GL 线程（与 fix36 Kotlin 版一致）。
#pragma once

#include <cstdint>
#include <deque>
#include <map>
#include <random>
#include <string>
#include <utility>
#include <vector>

namespace peachfarm {

// ---------- 布局（与 fix36 FarmLayout 一致，花田长街） ----------
struct Aabb { float minX, maxX, minZ, maxZ; };

namespace layout {
constexpr float kWorldX = 27.0f;
constexpr float kWorldZ = 31.0f;
// 小屋（西侧）：外墙 x[-19,-9] z[-19,-10]，门在东墙 z=-14.5 附近，房子不透明。
constexpr float kHouseMinX = -19.0f, kHouseMaxX = -9.0f;
constexpr float kHouseMinZ = -19.0f, kHouseMaxZ = -10.0f;
constexpr float kDoorX = -9.0f, kDoorZ = -14.5f;
// 家里只有四件家具（床/沙发/衣柜/电视），坐标即交互点。
constexpr float kBedX = -17.2f, kBedZ = -17.6f;
constexpr float kSofaX = -13.5f, kSofaZ = -11.6f;
constexpr float kWardrobeX = -17.6f, kWardrobeZ = -12.2f;
constexpr float kTvX = -13.5f, kTvZ = -18.3f;
// 谷仓（东侧北）、花房（东侧中）。
constexpr float kBarnX = 16.0f, kBarnZ = -17.0f;
constexpr float kGreenhouseX = 17.0f, kGreenhouseZ = -3.0f;
// 畜栏（西侧南）：鸡/羊/牛在栏内，狗/猫跟随玩家。
constexpr float kPenMinX = -21.0f, kPenMaxX = -10.0f;
constexpr float kPenMinZ = 9.0f, kPenMaxZ = 20.0f;

inline bool insideHouse(float x, float z) {
    return x > kHouseMinX && x < kHouseMaxX && z > kHouseMinZ && z < kHouseMaxZ;
}
const std::vector<std::pair<float, float>>& plots();       // 菜畦 12 块
const std::vector<std::pair<float, float>>& grapePlots();  // 葡萄架地块 4 块
const std::vector<Aabb>& colliders();                      // 静态碰撞盒
}  // namespace layout

enum class CropKind : int { Strawberry = 0, Corn, Sunflower, Peach, Grape };
struct CropInfo { const char* label; const char* name; float growSeconds; int coins; };
const CropInfo& cropInfo(CropKind kind);
constexpr int kCropCount = 5;

enum class AnimalKind : int { Chicken = 0, Sheep, Cow, Dog, Cat };
struct AnimalInfo { const char* label; const char* product; int coins; float everySeconds; };
const AnimalInfo& animalInfo(AnimalKind kind);

enum class TaPose : int { Stand = 0, Walk, Farm, Feed, Sit, Sleep };
const char* taPoseName(TaPose pose);

struct Plot {
    float x = 0, z = 0;
    bool grapeOnly = false;
    int kind = -1;      // CropKind，-1 空地
    int stage = 0;      // 0 空地 1 已种待浇水 2 生长中 3 可收获
    float progress = 0;
};

struct Animal {
    AnimalKind kind = AnimalKind::Chicken;
    float x = 0, z = 0;
    float heading = 0, wanderIn = 0, productIn = 0;
    bool productReady = false;
    float walkPhase = 0;
    bool moving = false;
};

// 昼夜光照参数（渲染与几何共用）。
struct SunState {
    float dir[3] = {0, 1, 0};
    float color[3] = {1, 1, 1};
    float ambient[3] = {0.5f, 0.5f, 0.5f};
    float skyTop[3] = {0.4f, 0.7f, 0.95f};
    float horizon[3] = {0.9f, 0.95f, 0.9f};
    float elevation = 1, night = 0;
};
SunState sunStateForHour(float hour);

// 游戏状态 + 逻辑。字段公开供 farm_geometry/farm_render_gl 读取，
// 宿主不要直接改字段，走 C API。
class FarmGame {
  public:
    explicit FarmGame(uint64_t seed = 0);

    // 玩家
    float playerX = 0, playerZ = 4, playerHeading = 3.14159f;
    float playerWalkPhase = 0;
    bool playerMoving = false, playerSitting = false;
    int outfit = 0;
    static constexpr int kOutfitCount = 5;

    // TA（AI 接管）
    float taX = 2.5f, taZ = 1, taHeading = -1.2f, taWalkPhase = 0;
    TaPose taPose = TaPose::Stand;
    bool taSpeaking = false;
    std::string taBubble;
    int64_t taBubbleUntilMs = 0;

    // 世界
    int coins = 60, day = 1;
    float hour = 8.5f;
    bool wardrobeOpen = false, tvOn = false;
    int seedIndex = 0;
    std::map<std::string, int> inventory;
    std::vector<Plot> plots;
    std::vector<Animal> animals;
    // 金币任务：收获/收集累计达标发奖金并滚动下一档（存档持久化）。
    int questHarvests = 0, questCollects = 0, questTier = 0;

    std::string toast;
    int toastSeq = 0;
    // 粒子（收获/收集/浇水爆发 + 白天花瓣/夜里萤火虫，C++ 内模拟与绘制）
    struct Particle {
        float x, y, z, vx, vy, vz, life, maxLife, size;
        uint32_t colorHex;
        float gravity;
    };
    std::vector<Particle> particles;
    bool nearTa = false;
    bool saveDirty = false;

    const char* seedLabel() const;
    void cycleSeed();
    void taSay(const std::string& text);
    void taMoveTo(double x, double z);
    void taAction(const std::string& action);  // farm/feed/home/sit/sleep/follow/idle
    std::string contextAction() const;         // 空串 = 附近没可做的
    void interact();
    // moveX/moveZ 世界方向移动向量（-1..1，宿主按相机朝向换算）。
    // 返回本帧是否刚走近 TA（触发 AI 决策，带 25 秒冷却）。
    bool update(float dt, float moveX, float moveZ);
    std::string taStateJson() const;
    std::string toSaveJson() const;
    void loadSaveJson(const std::string& raw);  // 旧存档只继承 coins/day，不崩
    bool bubbleActive(int64_t nowMs) const;

    // 圆形角色与 AABB 碰撞推出 + 世界边界（自测/几何共用）。
    static std::pair<float, float> collide(float x, float z, float radius);

  private:
    std::mt19937 rng_;
    std::deque<std::pair<float, float>> taWaypoints_;
    std::deque<std::string> bubbleQueue_;  // 气泡排队：逐条显示不互相覆盖
    float ambientParticleIn_ = 0;
    void spawnBurst(float x, float y, float z, uint32_t colorHex, int count);
    void updateParticles(float dt);
    TaPose taArrivePose_ = TaPose::Stand;
    float taArriveHold_ = 0, taIdleIn_ = 6;
    bool taFollow_ = false;
    float saveTimer_ = 0, nearCooldown_ = 0;

    float rand01();
    void toastMsg(const std::string& text);
    void markSave() { saveDirty = true; }
    void routeTa(float tx, float tz, TaPose pose, float hold);
    void updateTa(float dt);
    bool moveTaToward(float tx, float tz, float dt, float speed);
    void updateAnimals(float dt);
    const Plot* nearestPlot() const;
    const Animal* nearestProductAnimal() const;
    bool near(float x, float z, float radius) const;
    void questProgress(bool harvest);
};

int64_t nowMsSteady();

}  // namespace peachfarm

// ---------- 对外 C API（JNI / iOS 桥接共用，句柄为不透明指针） ----------
#if defined(_WIN32)
#define PF_EXPORT __declspec(dllexport)
#elif defined(__GNUC__)
#define PF_EXPORT __attribute__((visibility("default")))
#else
#define PF_EXPORT
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PfGame PfGame;  // 实际为 peachfarm::FarmGame + 渲染状态

// HUD 快照：宿主 Compose/SwiftUI 原生渲染，气泡坐标为屏幕比例（0..1）。
typedef struct PfHud {
    int coins;
    int day;
    float hour;
    int toastSeq;
    float bubbleX;      // TA 头顶投影（比例坐标）
    float bubbleY;
    int bubbleVisible;
    int nearTa;
    float qualityScale;   // 自适应分辨率倍率 1/0.85/0.7
    int qualityChanged;   // 本帧倍率变化，宿主据此改 surface 固定尺寸
} PfHud;

PF_EXPORT PfGame* pf_create(uint64_t seed);  // seed=0 用固定种子（可复现）
PF_EXPORT void pf_destroy(PfGame* game);
PF_EXPORT void pf_load_save(PfGame* game, const char* json);  // 可为 NULL
// 返回写入长度（不含结尾 0）；buf 不足时返回所需长度且不写半截。
PF_EXPORT int pf_save_json(PfGame* game, char* buf, int cap);
PF_EXPORT int pf_ta_state_json(PfGame* game, char* buf, int cap);
PF_EXPORT int pf_save_dirty(PfGame* game);
PF_EXPORT void pf_clear_save_dirty(PfGame* game);

PF_EXPORT void pf_interact(PfGame* game);
PF_EXPORT void pf_cycle_seed(PfGame* game);
PF_EXPORT void pf_ta_say(PfGame* game, const char* text);
PF_EXPORT void pf_ta_move_to(PfGame* game, double x, double z);
PF_EXPORT void pf_ta_action(PfGame* game, const char* action);
PF_EXPORT void pf_set_ta_speaking(PfGame* game, int speaking);

// 纯逻辑推进（无头自测/iOS 预演用）；返回 1 = 刚走近 TA。
PF_EXPORT int pf_update(PfGame* game, float dt, float moveX, float moveZ);

// HUD 文本：which 0=动作标签 1=种子 2=toast 3=气泡。返回长度语义同 pf_save_json。
PF_EXPORT int pf_hud_text(PfGame* game, int which, char* buf, int cap);
PF_EXPORT void pf_hud(PfGame* game, PfHud* out);

// GL 生命周期（OpenGL ES 上下文内调用，ES3 主路径/ES2 降级，见 farm_render_gl）。
PF_EXPORT void pf_gl_surface_created(PfGame* game, uint32_t taColorArgb);
PF_EXPORT void pf_gl_surface_changed(PfGame* game, int width, int height);
// 一帧：摇杆->世界方向、逻辑推进、渲染、气泡投影、帧率自适应。
// 返回 1 = 刚走近 TA（宿主触发 AI 决策）。
PF_EXPORT int pf_gl_draw_frame(PfGame* game, float dt, float joyX, float joyY,
                               float camYaw, float camPitch, int firstPerson);
// 渲染诊断（fix53）：长度语义同 pf_save_json，空串=无异常（含降级说明）。
PF_EXPORT int pf_gl_last_error(PfGame* game, char* buf, int cap);
PF_EXPORT int pf_gl_frames_drawn(PfGame* game);

#ifdef __cplusplus
}  // extern "C"
#endif
