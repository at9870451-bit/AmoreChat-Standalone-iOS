// Avenue 双端共享逻辑。每个人设一个实例；在游戏线程串行调用，宿主负责按人设落盘。
#pragma once
#include <cstdint>
#include <deque>
#include <map>
#include <random>
#include <string>
#include <utility>
#include <vector>

namespace peachfarm {
int roomIndex(float x, float z); // -1 户外；0 家、1 谷仓、2 花房、3 磨坊
float terrainHeight(float x, float z);
float footHeight(float x, float z);
bool canWalk(float x, float z);
int64_t nowMsSteady();

enum class CropKind : int { Wheat, Grape, Corn, Sunflower, Strawberry, Carrot, Tomato, Pumpkin };
constexpr int kCropCount = 8;
struct CropInfo { const char* label; const char* name; float growSeconds; int coins; };
const CropInfo& cropInfo(CropKind kind);
enum class AnimalKind : int { Chicken, Sheep, Cow, Dog, Cat };
struct AnimalInfo { const char* label; const char* product; int coins; float everySeconds; };
const AnimalInfo& animalInfo(AnimalKind kind);
enum class TaPose : int { Stand, Walk, Farm, Feed, Sit, Sleep };
const char* taPoseName(TaPose pose);
enum class WorkKind : int { None, Plant, Water, Harvest, Feed, Collect };
struct Plot {
    float x, z;
    int kind = -1, stage = 0; // 空地 kind=-1；苗/叶/花/果 = 1..4
    float progress = 0;      // 浇水后已生长秒数
    bool wet = false, byPlayer = false, legacyPeach = false;
};
struct Animal {
    AnimalKind kind;
    float x, z, heading = 0, wanderIn = 0, productIn = 0;
    bool productReady = false;
    float walkPhase = 0;
    bool moving = false;
    float fed = 0, eating = 0; // 剩余秒数
};
struct SunState {
    float dir[3]{}, color[3]{}, ambient[3]{}, skyTop[3]{}, horizon[3]{};
    float elevation = 1, night = 0;
};
SunState sunStateForHour(float hour);

class FarmGame {
  public:
    explicit FarmGame(uint64_t seed = 0);
    bool vista = true;
    float playerX = -3.84f, playerZ = 3.60f, playerHeading = .35f, playerWalkPhase = 0;
    bool playerMoving = false, playerSitting = false, playerSleeping = false;
    int outfit = 0;
    static constexpr int kOutfitCount = 5;
    float taX = -1.51f, taZ = 2.81f, taHeading = -.22f, taWalkPhase = 0;
    TaPose taPose = TaPose::Stand;
    WorkKind playerWork = WorkKind::None, taWork = WorkKind::None;
    float playerWorkT = 0, taWorkT = 0, playerPoseBlend = 0, taPoseBlend = 0;
    bool taSpeaking = false, nearTa = false, saveDirty = false;
    std::string taBubble, toast;
    int64_t taBubbleUntilMs = 0;
    int toastSeq = 0, coins = 60, day = 1;
    float hour = 8.5f;
    bool wardrobeOpen = false, tvOn = false;
    int seedIndex = 4;
    std::map<std::string, int> inventory;
    std::vector<Plot> plots;
    std::vector<Animal> animals;
    int questHarvests = 0, questCollects = 0, questTier = 0;
    struct Particle {
        float x, y, z, vx, vy, vz, life, maxLife, size;
        uint32_t colorHex;
        float gravity;
    };
    std::vector<Particle> particles;
    const char* seedLabel() const;
    void cycleSeed();
    void taSay(const std::string& text);
    void taMoveTo(double x, double z);
    void taAction(const std::string& action);
    std::string contextAction() const;
    void interact();
    // 世界坐标摇杆，+Z 向屏幕下；返回刚走近 TA 的单次事件。
    bool update(float dt, float moveX, float moveZ);
    std::string taStateJson() const;
    std::string toSaveJson() const;
    void loadSaveJson(const std::string& raw);
    bool bubbleActive(int64_t nowMs) const;
    static std::pair<float,float> collide(float x, float z, float radius);

  private:
    using Route = std::deque<std::pair<float,float>>;
    enum class Goal { Auto, Idle, Move, Farm, Feed, Follow, Sit, Sleep };
    struct Task { int index = -1, seed = 0; } jobs_[2];
    struct Rest { bool bed = false, leaving = false; float stay = 0; } rest_[2];
    struct Target { std::string label; int id = -1; WorkKind job = WorkKind::None; };
    std::mt19937 rng_;
    Route playerPath_, taPath_, petPaths_[2];
    std::deque<std::string> bubbleQueue_;
    Goal goal_ = Goal::Auto;
    int aim_ = -1, fieldsDone_ = 0, tired_ = 0, seedTurn_ = 0, fedMask_ = 0;
    float vx_ = 0, vz_ = 0, pause_ = 0, wait_ = 1.5f, cooldown_ = 0;
    float saveTimer_ = 0, particlesIn_ = 0, replan_ = 0, goalTime_ = 0;
    float rand01();
    void notice(const std::string& text);
    void burst(float x, float y, float z, uint32_t color, int count);
    void updateParticles(float dt);
    Target target() const;
    void earn(const char* label, int price, bool crop, bool bot);
    bool locked(int index, bool livestock) const;
    void work(bool bot, WorkKind type, int index);
    void advanceWork(bool bot, float dt);
    void grow(float dt);
    void produce(float dt);
    void updateAnimals(float dt);
    void startRest(bool bot, bool bed);
    bool resting(bool bot, float dt);
    void updatePlayer(float dt, float mx, float mz);
    void setGoal(Goal goal);
    void choosePlot();
    void chooseAnimal();
    void updateTa(float dt);
};
} // namespace peachfarm

#if defined(_WIN32)
#define PF_EXPORT __declspec(dllexport)
#elif defined(__GNUC__)
#define PF_EXPORT __attribute__((visibility("default")))
#else
#define PF_EXPORT
#endif

extern "C" {
typedef struct PfGame PfGame;
typedef struct PfHud {
    int coins;
    int day;
    float hour;
    int toastSeq;
    float bubbleX;
    float bubbleY;
    int bubbleVisible;
    int nearTa;
    float qualityScale;
    int qualityChanged;
} PfHud;

PF_EXPORT PfGame* pf_create(uint64_t seed);
PF_EXPORT void pf_destroy(PfGame* game);
PF_EXPORT void pf_load_save(PfGame* game, const char* json);
// 字符串接口均返回所需字节数（不含 NUL），容量不足不写半截。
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
PF_EXPORT int pf_short_speech(const char* input, char* out, int cap);
PF_EXPORT int pf_update(PfGame* game, float dt, float moveX, float moveZ);
// 0 动作、1 种子、2 提示、3 头顶气泡
PF_EXPORT int pf_hud_text(PfGame* game, int which, char* buf, int cap);
PF_EXPORT void pf_hud(PfGame* game, PfHud* out);
PF_EXPORT void pf_gl_surface_created(PfGame* game, uint32_t taColorArgb);
PF_EXPORT void pf_gl_surface_changed(PfGame* game, int width, int height);
PF_EXPORT int pf_gl_draw_frame(PfGame* game, float dt, float joyX, float joyY,
                               float camYaw, float camPitch, int firstPerson);
PF_EXPORT int pf_gl_last_error(PfGame* game, char* buf, int cap);
PF_EXPORT int pf_gl_frames_drawn(PfGame* game);
}
