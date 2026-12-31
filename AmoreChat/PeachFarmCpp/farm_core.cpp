// 蜜桃农场核心逻辑：由 fix36 PeachFarmEngine.kt 等价移植（玩法/数值不变），
// 另加金币任务（收获/收集累计达标发奖金）。平台无关，零外部依赖。
#include "farm_core.h"
#include "farm_render_gl.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace peachfarm {
namespace layout {
const std::vector<std::pair<float, float>>& plots() {
    static const std::vector<std::pair<float, float>> v = [] {
        std::vector<std::pair<float, float>> out;
        for (int row = 0; row < 3; row++)
            for (int col = 0; col < 4; col++)
                out.emplace_back(7.0f + col * 3.4f, 9.0f + row * 4.2f);
        return out;
    }();
    return v;
}
const std::vector<std::pair<float, float>>& grapePlots() {
    static const std::vector<std::pair<float, float>> v = {
        {-15.0f, -2.0f}, {-11.5f, -2.0f}, {-15.0f, 2.5f}, {-11.5f, 2.5f}};
    return v;
}
const std::vector<Aabb>& colliders() {
    static const std::vector<Aabb> v = [] {
        std::vector<Aabb> out;
        // 小屋四墙（东墙留门洞 z[-15.4,-13.6]）
        out.push_back({kHouseMinX - 0.3f, kHouseMinX + 0.3f, kHouseMinZ, kHouseMaxZ});
        out.push_back({kHouseMinX, kHouseMaxX, kHouseMinZ - 0.3f, kHouseMinZ + 0.3f});
        out.push_back({kHouseMinX, kHouseMaxX, kHouseMaxZ - 0.3f, kHouseMaxZ + 0.3f});
        out.push_back({kHouseMaxX - 0.3f, kHouseMaxX + 0.3f, kHouseMinZ, -15.4f});
        out.push_back({kHouseMaxX - 0.3f, kHouseMaxX + 0.3f, -13.6f, kHouseMaxZ});
        // 家具（只有四件）
        out.push_back({kBedX - 1.1f, kBedX + 1.1f, kBedZ - 0.8f, kBedZ + 0.8f});
        out.push_back({kSofaX - 1.4f, kSofaX + 1.4f, kSofaZ - 0.55f, kSofaZ + 0.55f});
        out.push_back({kWardrobeX - 0.6f, kWardrobeX + 0.6f, kWardrobeZ - 1.1f, kWardrobeZ + 1.1f});
        out.push_back({kTvX - 1.2f, kTvX + 1.2f, kTvZ - 0.4f, kTvZ + 0.4f});
        // 谷仓 / 花房（不可进入，整栋碰撞）
        out.push_back({kBarnX - 4.0f, kBarnX + 4.0f, kBarnZ - 3.4f, kBarnZ + 3.4f});
        out.push_back({kGreenhouseX - 3.4f, kGreenhouseX + 3.4f,
                       kGreenhouseZ - 2.8f, kGreenhouseZ + 2.8f});
        // 畜栏四边（东边留栅门 z[13.8,15.2]）
        out.push_back({kPenMinX - 0.2f, kPenMinX + 0.2f, kPenMinZ, kPenMaxZ});
        out.push_back({kPenMinX, kPenMaxX, kPenMinZ - 0.2f, kPenMinZ + 0.2f});
        out.push_back({kPenMinX, kPenMaxX, kPenMaxZ - 0.2f, kPenMaxZ + 0.2f});
        out.push_back({kPenMaxX - 0.2f, kPenMaxX + 0.2f, kPenMinZ, 13.8f});
        out.push_back({kPenMaxX - 0.2f, kPenMaxX + 0.2f, 15.2f, kPenMaxZ});
        // 风车与水井
        out.push_back({13.2f, 14.8f, 23.2f, 24.8f});
        out.push_back({-6.8f, -5.2f, 22.2f, 23.8f});
        return out;
    }();
    return v;
}
}  // namespace layout

const CropInfo& cropInfo(CropKind kind) {
    static const CropInfo kInfos[kCropCount] = {
        {"草莓", "STRAWBERRY", 45.0f, 8},
        {"玉米", "CORN", 70.0f, 12},
        {"向日葵", "SUNFLOWER", 60.0f, 10},
        {"桃子", "PEACH", 90.0f, 16},
        {"葡萄", "GRAPE", 100.0f, 20},
    };
    return kInfos[static_cast<int>(kind)];
}
const AnimalInfo& animalInfo(AnimalKind kind) {
    static const AnimalInfo kInfos[5] = {
        {"鸡", "鸡蛋", 6, 50.0f}, {"羊", "羊毛", 10, 80.0f},
        {"牛", "牛奶", 12, 90.0f}, {"狗", "", 0, 0.0f}, {"猫", "", 0, 0.0f},
    };
    return kInfos[static_cast<int>(kind)];
}
const char* taPoseName(TaPose pose) {
    switch (pose) {
        case TaPose::Walk: return "walk";
        case TaPose::Farm: return "farm";
        case TaPose::Feed: return "feed";
        case TaPose::Sit: return "sit";
        case TaPose::Sleep: return "sleep";
        default: return "stand";
    }
}

int64_t nowMsSteady() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

namespace {
float clampf(float v, float lo, float hi) { return std::max(lo, std::min(hi, v)); }
float lerpf(float a, float b, float t) { return a + (b - a) * t; }
struct Rgb { float r, g, b; };
Rgb hexRgb(uint32_t hex) {
    return {((hex >> 16) & 0xFF) / 255.0f, ((hex >> 8) & 0xFF) / 255.0f,
            (hex & 0xFF) / 255.0f};
}
Rgb lerpRgb(Rgb a, Rgb b, float t) {
    return {lerpf(a.r, b.r, t), lerpf(a.g, b.g, t), lerpf(a.b, b.b, t)};
}
std::string jsonEscape(const std::string& s) {
    std::string out;
    for (char c : s) {
        if (c == '"' || c == '\\') { out += '\\'; out += c; }
        else if (static_cast<unsigned char>(c) < 0x20) {
            char buf[8];
            std::snprintf(buf, sizeof(buf), "\\u%04x", c);
            out += buf;
        } else out += c;
    }
    return out;
}
// 极简 JSON 取值（存档格式由本核心写出，字段名固定；容忍缺失/损坏）。
size_t keyPos(const std::string& s, const char* key, size_t from = 0) {
    std::string pat = std::string("\"") + key + "\"";
    size_t p = s.find(pat, from);
    if (p == std::string::npos) return p;
    size_t colon = s.find(':', p + pat.size());
    return colon == std::string::npos ? colon : colon + 1;
}
bool jsonNumber(const std::string& s, const char* key, double& out, size_t from = 0) {
    size_t p = keyPos(s, key, from);
    if (p == std::string::npos) return false;
    const char* begin = s.c_str() + p;
    char* end = nullptr;
    double v = std::strtod(begin, &end);
    if (end == begin) return false;
    out = v;
    return true;
}
bool jsonBool(const std::string& s, const char* key, bool& out, size_t from = 0) {
    size_t p = keyPos(s, key, from);
    if (p == std::string::npos) return false;
    while (p < s.size() && (s[p] == ' ' || s[p] == '\t')) p++;
    if (s.compare(p, 4, "true") == 0) { out = true; return true; }
    if (s.compare(p, 5, "false") == 0) { out = false; return true; }
    return false;
}
}  // namespace

SunState sunStateForHour(float hour) {
    // 6 点日出、18 点日落；夜间月光（与 fix36 渲染器一致）。
    float dayT = clampf((hour - 6.0f) / 12.0f, 0.0f, 1.0f);
    bool isDay = hour >= 5.5f && hour <= 18.5f;
    float elev = isDay ? std::sin(dayT * 3.14159f) : 0.35f;
    float azimuth = lerpf(-1.2f, 1.2f, dayT);
    SunState sun;
    sun.dir[0] = std::sin(azimuth) * std::cos(elev * 1.2f);
    sun.dir[1] = std::sin(elev * 1.35f) + 0.12f;
    sun.dir[2] = -std::cos(azimuth) * 0.55f;
    float len = std::sqrt(sun.dir[0] * sun.dir[0] + sun.dir[1] * sun.dir[1] +
                          sun.dir[2] * sun.dir[2]);
    for (float& d : sun.dir) d /= len;
    float warmth = clampf(1.0f - elev, 0.0f, 1.0f);
    float dayFactor;
    if (hour < 5.5f || hour > 19.0f) dayFactor = 0.0f;
    else if (hour < 7.0f) dayFactor = (hour - 5.5f) / 1.5f;
    else if (hour > 17.5f) dayFactor = (19.0f - hour) / 1.5f;
    else dayFactor = 1.0f;
    dayFactor = clampf(dayFactor, 0.0f, 1.0f);
    Rgb sunColor = lerpRgb(hexRgb(0x8FA8D8),
                           lerpRgb(hexRgb(0xFFF3E0), hexRgb(0xFFB37A), warmth * 0.75f),
                           dayFactor);
    float intensity = lerpf(0.28f, 0.95f, dayFactor);
    sun.color[0] = sunColor.r * intensity;
    sun.color[1] = sunColor.g * intensity;
    sun.color[2] = sunColor.b * intensity;
    Rgb ambient = lerpRgb(hexRgb(0x2A3350), hexRgb(0x9DB8A6), dayFactor);
    sun.ambient[0] = ambient.r * 0.62f;
    sun.ambient[1] = ambient.g * 0.62f;
    sun.ambient[2] = ambient.b * 0.62f;
    Rgb skyTop = lerpRgb(hexRgb(0x101A38),
                         lerpRgb(hexRgb(0x6EC3F2), hexRgb(0x7A86C8), warmth * 0.6f),
                         dayFactor);
    Rgb horizon = lerpRgb(hexRgb(0x2B3558),
                          lerpRgb(hexRgb(0xDFF4E8), hexRgb(0xFFD9B0), warmth * 0.8f),
                          dayFactor);
    sun.skyTop[0] = skyTop.r; sun.skyTop[1] = skyTop.g; sun.skyTop[2] = skyTop.b;
    sun.horizon[0] = horizon.r; sun.horizon[1] = horizon.g; sun.horizon[2] = horizon.b;
    sun.elevation = isDay ? elev : 0.3f;
    sun.night = 1.0f - dayFactor;
    return sun;
}

FarmGame::FarmGame(uint64_t seed) : rng_(seed == 0 ? 20261231u : static_cast<uint32_t>(seed)) {
    for (auto& p : layout::plots()) plots.push_back(Plot{p.first, p.second, false});
    for (auto& p : layout::grapePlots()) plots.push_back(Plot{p.first, p.second, true});
    struct Spawn { AnimalKind kind; float x, z; };
    const Spawn spawns[] = {
        {AnimalKind::Chicken, -18, 12}, {AnimalKind::Chicken, -16, 15},
        {AnimalKind::Chicken, -13, 11.5f}, {AnimalKind::Sheep, -19, 17.5f},
        {AnimalKind::Sheep, -14.5f, 18}, {AnimalKind::Cow, -17, 14},
        {AnimalKind::Dog, 1.6f, 5.6f}, {AnimalKind::Cat, -1.4f, 5.8f},
    };
    for (auto& s : spawns) {
        Animal a;
        a.kind = s.kind; a.x = s.x; a.z = s.z;
        a.heading = rand01() * 6.28f;
        a.wanderIn = rand01() * 4.0f;
        a.productIn = animalInfo(s.kind).everySeconds * (0.4f + rand01() * 0.6f);
        animals.push_back(a);
    }
}

float FarmGame::rand01() {
    return std::uniform_real_distribution<float>(0.0f, 1.0f)(rng_);
}
void FarmGame::toastMsg(const std::string& text) { toast = text; toastSeq++; }
const char* FarmGame::seedLabel() const {
    return cropInfo(static_cast<CropKind>(seedIndex)).label;
}
void FarmGame::cycleSeed() {
    seedIndex = (seedIndex + 1) % kCropCount;
    toastMsg(std::string("种子：") + seedLabel());
}
bool FarmGame::bubbleActive(int64_t nowMs) const {
    return !taBubble.empty() && nowMs < taBubbleUntilMs;
}
void FarmGame::taSay(const std::string& text) {
    if (text.empty()) return;
    // 气泡排队：当前条没显示完时排队（上限 3 条，超了丢最旧的排队条），
    // 投影坐标由渲染层每帧算，宿主只按坐标画原生气泡。
    if (bubbleActive(nowMsSteady())) {
        if (bubbleQueue_.size() >= 3) bubbleQueue_.pop_front();
        bubbleQueue_.push_back(text);
        return;
    }
    taBubble = text;
    int64_t hold = 2600 + static_cast<int64_t>(text.size()) * 130;
    taBubbleUntilMs = nowMsSteady() + std::min<int64_t>(hold, 9000);
}

void FarmGame::spawnBurst(float x, float y, float z, uint32_t colorHex, int count) {
    for (int i = 0; i < count && particles.size() < 240; i++) {
        float a = rand01() * 6.283f;
        float speed = 0.8f + rand01() * 1.6f;
        Particle p;
        p.x = x; p.y = y; p.z = z;
        p.vx = std::sin(a) * speed;
        p.vz = std::cos(a) * speed;
        p.vy = 2.2f + rand01() * 2.0f;
        p.life = p.maxLife = 0.7f + rand01() * 0.6f;
        p.size = 0.09f + rand01() * 0.1f;
        p.colorHex = colorHex;
        p.gravity = -5.5f;
        particles.push_back(p);
    }
}

void FarmGame::updateParticles(float dt) {
    for (auto& p : particles) {
        p.life -= dt;
        p.vy += p.gravity * dt;
        p.x += p.vx * dt;
        p.y += p.vy * dt;
        p.z += p.vz * dt;
        if (p.y < 0.08f) { p.y = 0.08f; p.vy = 0; }
    }
    particles.erase(std::remove_if(particles.begin(), particles.end(),
                                   [](const Particle& p) { return p.life <= 0; }),
                    particles.end());
    // 环境粒子：白天飘花瓣、夜里萤火虫（围绕玩家生成）
    ambientParticleIn_ -= dt;
    if (ambientParticleIn_ <= 0 && particles.size() < 200) {
        ambientParticleIn_ = 0.35f;
        bool night = hour < 5.5f || hour > 19.0f;
        Particle p;
        p.x = playerX + (rand01() - 0.5f) * 22.0f;
        p.z = playerZ + (rand01() - 0.5f) * 22.0f;
        p.y = night ? 0.6f + rand01() * 1.6f : 3.5f + rand01() * 2.5f;
        p.vx = (rand01() - 0.5f) * 0.7f;
        p.vz = (rand01() - 0.5f) * 0.7f;
        p.vy = night ? (rand01() - 0.5f) * 0.25f : -0.45f;
        p.life = p.maxLife = night ? 4.0f : 6.0f;
        p.size = night ? 0.07f : 0.11f;
        p.colorHex = night ? 0xFFE98A : 0xFFB3C8;
        p.gravity = 0;
        particles.push_back(p);
    }
}
void FarmGame::taMoveTo(double x, double z) {
    taFollow_ = false;
    routeTa(clampf(static_cast<float>(x), -layout::kWorldX, layout::kWorldX),
            clampf(static_cast<float>(z), -layout::kWorldZ, layout::kWorldZ),
            TaPose::Stand, 0.0f);
}
void FarmGame::taAction(const std::string& action) {
    if (action == "farm") {
        const Plot* best = nullptr;
        float bestDist = 1e9f;
        for (auto& p : plots) {
            float d = std::hypot(p.x - taX, p.z - taZ);
            if (d < bestDist) { bestDist = d; best = &p; }
        }
        if (best) routeTa(best->x, best->z + 1.6f, TaPose::Farm, 7.0f);
    } else if (action == "feed") {
        routeTa(-12.5f, 14.5f, TaPose::Feed, 7.0f);
    } else if (action == "home") {
        routeTa(-13.5f, -14.5f, TaPose::Stand, 0.0f);
    } else if (action == "sit") {
        routeTa(layout::kSofaX, layout::kSofaZ + 1.1f, TaPose::Sit, 25.0f);
    } else if (action == "sleep") {
        routeTa(layout::kBedX + 1.7f, layout::kBedZ, TaPose::Sleep, 40.0f);
    } else if (action == "follow") {
        taFollow_ = true;
        taWaypoints_.clear();
        taPose = TaPose::Stand;
        return;
    } else {
        taWaypoints_.clear();
        taPose = TaPose::Stand;
    }
    taFollow_ = false;
}
// 经门洞路由：进/出小屋先走到门口，避免穿墙。
void FarmGame::routeTa(float tx, float tz, TaPose pose, float hold) {
    taWaypoints_.clear();
    bool taIn = layout::insideHouse(taX, taZ);
    bool targetIn = layout::insideHouse(tx, tz);
    if (taIn != targetIn) {
        taWaypoints_.emplace_back(layout::kDoorX + (taIn ? -1.2f : 1.2f), layout::kDoorZ);
        taWaypoints_.emplace_back(layout::kDoorX, layout::kDoorZ);
        taWaypoints_.emplace_back(layout::kDoorX + (targetIn ? -1.2f : 1.2f), layout::kDoorZ);
    }
    taWaypoints_.emplace_back(tx, tz);
    taArrivePose_ = pose;
    taArriveHold_ = hold;
    taPose = TaPose::Walk;
}

bool FarmGame::near(float x, float z, float radius) const {
    return std::hypot(playerX - x, playerZ - z) <= radius;
}
const Plot* FarmGame::nearestPlot() const {
    const Plot* best = nullptr;
    float bestDist = 2.3f;
    for (auto& p : plots) {
        float d = std::hypot(playerX - p.x, playerZ - p.z);
        if (d <= bestDist) { bestDist = d; best = &p; }
    }
    return best;
}
const Animal* FarmGame::nearestProductAnimal() const {
    const Animal* best = nullptr;
    float bestDist = 2.6f;
    for (auto& a : animals) {
        if (!a.productReady) continue;
        float d = std::hypot(playerX - a.x, playerZ - a.z);
        if (d <= bestDist) { bestDist = d; best = &a; }
    }
    return best;
}

std::string FarmGame::contextAction() const {
    if (const Plot* plot = nearestPlot()) {
        switch (plot->stage) {
            case 0:
                return plot->grapeOnly ? "种葡萄（带架）"
                                       : std::string("种") + seedLabel();
            case 1: return "浇水";
            case 3:
                return std::string("收获") +
                       (plot->kind >= 0
                            ? cropInfo(static_cast<CropKind>(plot->kind)).label : "");
            default: return "";
        }
    }
    if (const Animal* a = nearestProductAnimal())
        return std::string("收集") + animalInfo(a->kind).product;
    if (near(layout::kBedX, layout::kBedZ, 2.4f)) return "睡觉";
    if (near(layout::kSofaX, layout::kSofaZ, 2.2f))
        return playerSitting ? "站起" : "坐沙发";
    if (near(layout::kWardrobeX, layout::kWardrobeZ, 2.2f))
        return wardrobeOpen ? "关衣柜" : "打开衣柜";
    if (near(layout::kTvX, layout::kTvZ, 2.4f)) return tvOn ? "关电视" : "开电视";
    return "";
}

// 金币任务：每档收获 3 次 +30、收集 3 次 +20，达标滚动下一档。
void FarmGame::questProgress(bool harvest) {
    if (harvest) {
        if (++questHarvests >= 3) {
            questHarvests = 0;
            coins += 30;
            toastMsg("任务完成：收获 3 次 +30 金币");
        }
    } else {
        if (++questCollects >= 3) {
            questCollects = 0;
            coins += 20;
            toastMsg("任务完成：收集 3 次 +20 金币");
        }
    }
}

void FarmGame::interact() {
    if (const Plot* found = nearestPlot()) {
        Plot& plot = plots[static_cast<size_t>(found - plots.data())];
        switch (plot.stage) {
            case 0: {
                CropKind kind = plot.grapeOnly
                    ? CropKind::Grape : static_cast<CropKind>(seedIndex);
                plot.kind = static_cast<int>(kind);
                plot.stage = 1;
                plot.progress = 0;
                toastMsg(kind == CropKind::Grape
                             ? "葡萄种下啦，架子搭好了 · 记得浇水"
                             : std::string("种下") + cropInfo(kind).label + "啦 · 记得浇水");
                markSave();
                break;
            }
            case 1:
                spawnBurst(plot.x, 1.4f, plot.z, 0x7EC8E8, 16);
                plot.stage = 2;
                plot.progress = 0;
                toastMsg(std::string("浇好水，") +
                         cropInfo(static_cast<CropKind>(plot.kind)).label + "开始生长");
                markSave();
                break;
            case 3: {
                if (plot.kind < 0) return;
                const CropInfo& info = cropInfo(static_cast<CropKind>(plot.kind));
                coins += info.coins;
                inventory[info.label]++;
                toastMsg(std::string("收获") + info.label + " +" +
                         std::to_string(info.coins) + " 金币");
                plot.kind = -1; plot.stage = 0; plot.progress = 0;
                spawnBurst(plot.x, 1.0f, plot.z, 0xFFD166, 18);
                questProgress(true);
                markSave();
                break;
            }
            default:
                toastMsg(std::string(
                             cropInfo(static_cast<CropKind>(plot.kind)).label) +
                         "生长中…");
                break;
        }
        return;
    }
    if (const Animal* found = nearestProductAnimal()) {
        Animal& animal = animals[static_cast<size_t>(found - animals.data())];
        const AnimalInfo& info = animalInfo(animal.kind);
        animal.productReady = false;
        animal.productIn = info.everySeconds;
        coins += info.coins;
        inventory[info.product]++;
        toastMsg(std::string("收集") + info.product + " +" +
                 std::to_string(info.coins) + " 金币");
        spawnBurst(animal.x, 1.2f, animal.z, 0xFF8FB8, 14);
        questProgress(false);
        markSave();
        return;
    }
    if (near(layout::kBedX, layout::kBedZ, 2.4f)) {
        day += 1;
        hour = 7.0f;
        toastMsg("睡了一觉 · 第 " + std::to_string(day) + " 天早上啦");
        markSave();
    } else if (near(layout::kSofaX, layout::kSofaZ, 2.2f)) {
        playerSitting = !playerSitting;
        if (playerSitting) {
            playerX = layout::kSofaX;
            playerZ = layout::kSofaZ + 0.15f;
            playerHeading = 3.14159f;
            toastMsg("坐下休息一会儿");
        }
    } else if (near(layout::kWardrobeX, layout::kWardrobeZ, 2.2f)) {
        wardrobeOpen = !wardrobeOpen;
        if (wardrobeOpen) {
            outfit = (outfit + 1) % kOutfitCount;
            toastMsg("打开衣柜 · 换了一身新衣服");
            markSave();
        } else toastMsg("衣柜关上啦");
    } else if (near(layout::kTvX, layout::kTvZ, 2.4f)) {
        tvOn = !tvOn;
        toastMsg(tvOn ? "电视打开啦 · 正在播农场频道" : "电视关啦");
        markSave();
    }
}

bool FarmGame::update(float dt, float moveX, float moveZ) {
    float step = clampf(dt, 0.0f, 0.05f);
    // 昼夜：完整一天约 8 分钟
    hour += step * (24.0f / 480.0f);
    if (hour >= 24.0f) { hour -= 24.0f; day += 1; markSave(); }

    float mag = std::hypot(moveX, moveZ);
    playerMoving = mag > 0.12f;
    if (playerMoving) {
        playerSitting = false;
        float speed = 5.2f * std::min(mag, 1.0f);
        auto resolved = collide(playerX + moveX / mag * speed * step,
                                playerZ + moveZ / mag * speed * step, 0.42f);
        playerX = resolved.first;
        playerZ = resolved.second;
        playerHeading = std::atan2(moveX, moveZ);
        playerWalkPhase += step * 9.0f;
    }

    updateTa(step);
    updateAnimals(step);
    updateParticles(step);
    // 气泡队列推进：当前条到期后显示下一条
    if (!bubbleQueue_.empty() && !bubbleActive(nowMsSteady())) {
        taBubble = bubbleQueue_.front();
        bubbleQueue_.pop_front();
        int64_t hold = 2600 + static_cast<int64_t>(taBubble.size()) * 130;
        taBubbleUntilMs = nowMsSteady() + std::min<int64_t>(hold, 9000);
    }

    for (auto& plot : plots) {
        if (plot.stage == 2) {
            plot.progress += step;
            float grow = plot.kind >= 0
                ? cropInfo(static_cast<CropKind>(plot.kind)).growSeconds : 60.0f;
            if (plot.progress >= grow) {
                plot.stage = 3;
                toastMsg(std::string(plot.kind >= 0
                                         ? cropInfo(static_cast<CropKind>(plot.kind)).label
                                         : "作物") +
                         "成熟啦，可以收获");
                markSave();
            }
        }
    }

    // 走近 TA 触发（进圈一次，25 秒冷却防刷）
    nearCooldown_ -= step;
    bool nowNear = std::hypot(playerX - taX, playerZ - taZ) <= 3.2f;
    bool entered = nowNear && !nearTa && nearCooldown_ <= 0.0f;
    if (entered) nearCooldown_ = 25.0f;
    nearTa = nowNear;

    saveTimer_ += step;
    if (saveTimer_ > 20.0f) { saveTimer_ = 0; markSave(); }
    return entered;
}

void FarmGame::updateTa(float dt) {
    if (taFollow_) {
        float dx = playerX - taX, dz = playerZ - taZ;
        float dist = std::hypot(dx, dz);
        if (dist > 2.0f) {
            moveTaToward(playerX, playerZ, dt, 4.6f);
            taPose = TaPose::Walk;
        } else {
            taPose = TaPose::Stand;
            taHeading = std::atan2(dx, dz);
        }
        return;
    }
    if (!taWaypoints_.empty()) {
        auto target = taWaypoints_.front();
        if (moveTaToward(target.first, target.second, dt, 3.6f)) {
            taWaypoints_.pop_front();
            if (taWaypoints_.empty()) {
                taPose = taArrivePose_;
                if (taPose == TaPose::Sit) {
                    taX = layout::kSofaX + 0.7f;
                    taZ = layout::kSofaZ + 0.15f;
                    taHeading = 3.14159f;
                }
                if (taPose == TaPose::Sleep) {
                    taX = layout::kBedX;
                    taZ = layout::kBedZ;
                    taHeading = 1.5708f;
                }
            }
        } else taPose = TaPose::Walk;
        return;
    }
    if (taArriveHold_ > 0.0f) {
        taArriveHold_ -= dt;
        if (taPose == TaPose::Farm) taWalkPhase += dt * 3.0f;
        return;
    }
    if (taPose != TaPose::Stand) taPose = TaPose::Stand;
    // 空闲时小范围溜达（不进屋乱穿墙：目标选同侧）
    taIdleIn_ -= dt;
    if (taIdleIn_ <= 0.0f) {
        taIdleIn_ = 8.0f + rand01() * 10.0f;
        bool inside = layout::insideHouse(taX, taZ);
        float tx = taX + (rand01() - 0.5f) * 7.0f;
        float tz = taZ + (rand01() - 0.5f) * 7.0f;
        if (layout::insideHouse(tx, tz) == inside &&
            std::abs(tx) < layout::kWorldX - 1 && std::abs(tz) < layout::kWorldZ - 1)
            routeTa(tx, tz, TaPose::Stand, 0.0f);
    }
}

bool FarmGame::moveTaToward(float tx, float tz, float dt, float speed) {
    float dx = tx - taX, dz = tz - taZ;
    float dist = std::hypot(dx, dz);
    if (dist < 0.35f) return true;
    float stepLen = std::min(speed * dt, dist);
    auto resolved = collide(taX + dx / dist * stepLen, taZ + dz / dist * stepLen, 0.42f);
    // 被家具/墙挡住且几乎没前进：视为到达，避免卡死。
    float advanced = std::hypot(resolved.first - taX, resolved.second - taZ);
    taX = resolved.first;
    taZ = resolved.second;
    taHeading = std::atan2(dx, dz);
    taWalkPhase += dt * 8.5f;
    return advanced < stepLen * 0.25f && dist < 1.6f;
}

void FarmGame::updateAnimals(float dt) {
    for (auto& animal : animals) {
        if (animal.kind == AnimalKind::Dog || animal.kind == AnimalKind::Cat) {
            float offsetX = animal.kind == AnimalKind::Dog ? 1.3f : -1.3f;
            float tx = playerX + offsetX * std::cos(playerHeading) -
                       1.1f * std::sin(playerHeading);
            float tz = playerZ - offsetX * std::sin(playerHeading) -
                       1.1f * std::cos(playerHeading);
            float dx = tx - animal.x, dz = tz - animal.z;
            float dist = std::hypot(dx, dz);
            animal.moving = dist > 0.7f;
            if (animal.moving) {
                float speed = animal.kind == AnimalKind::Dog ? 5.4f : 5.0f;
                float stepLen = std::min(speed * dt, dist);
                auto resolved = collide(animal.x + dx / dist * stepLen,
                                        animal.z + dz / dist * stepLen, 0.3f);
                animal.x = resolved.first;
                animal.z = resolved.second;
                animal.heading = std::atan2(dx, dz);
                animal.walkPhase += dt * 11.0f;
            }
            continue;
        }
        // 栏内动物：产蛋/毛/奶计时 + 慢悠悠溜达
        if (!animal.productReady) {
            animal.productIn -= dt;
            if (animal.productIn <= 0.0f) {
                animal.productReady = true;
                const AnimalInfo& info = animalInfo(animal.kind);
                toastMsg(std::string(info.label) + "的" + info.product + "好啦，去收集吧");
            }
        }
        animal.wanderIn -= dt;
        if (animal.wanderIn <= 0.0f) {
            animal.wanderIn = 2.5f + rand01() * 4.0f;
            animal.heading = rand01() * 6.283f;
            animal.moving = rand01() < 0.5f;
        }
        if (animal.moving) {
            float speed = animal.kind == AnimalKind::Chicken ? 1.1f
                          : animal.kind == AnimalKind::Sheep ? 0.7f : 0.55f;
            animal.x = clampf(animal.x + std::sin(animal.heading) * speed * dt,
                              layout::kPenMinX + 0.8f, layout::kPenMaxX - 0.8f);
            animal.z = clampf(animal.z + std::cos(animal.heading) * speed * dt,
                              layout::kPenMinZ + 0.8f, layout::kPenMaxZ - 0.8f);
            animal.walkPhase += dt * 7.0f;
        }
    }
}

std::pair<float, float> FarmGame::collide(float x, float z, float radius) {
    float px = clampf(x, -layout::kWorldX, layout::kWorldX);
    float pz = clampf(z, -layout::kWorldZ, layout::kWorldZ);
    for (const Aabb& box : layout::colliders()) {
        float cx = clampf(px, box.minX, box.maxX);
        float cz = clampf(pz, box.minZ, box.maxZ);
        float dx = px - cx, dz = pz - cz;
        float distSq = dx * dx + dz * dz;
        if (distSq >= radius * radius) continue;
        if (distSq > 0.0001f) {
            float dist = std::hypot(dx, dz);
            px = cx + dx / dist * radius;
            pz = cz + dz / dist * radius;
        } else {
            // 圆心进了盒内：从最近边推出
            float left = px - box.minX, right = box.maxX - px;
            float top = pz - box.minZ, bottom = box.maxZ - pz;
            float m = std::min(std::min(left, right), std::min(top, bottom));
            if (m == left) px = box.minX - radius;
            else if (m == right) px = box.maxX + radius;
            else if (m == top) pz = box.minZ - radius;
            else pz = box.maxZ + radius;
        }
    }
    return {px, pz};
}

std::string FarmGame::taStateJson() const {
    char buf[256];
    std::snprintf(buf, sizeof(buf),
                  "{\"x\":%.3f,\"z\":%.3f,\"action\":\"%s\",\"coins\":%d,\"day\":%d}",
                  taX, taZ, taPoseName(taPose), coins, day);
    return buf;
}

// 存档（原生 JSON，按人设分开存由宿主负责；格式与 fix36 v2 兼容，
// 任务字段为附加字段，旧版读档自动忽略）。
std::string FarmGame::toSaveJson() const {
    std::string out = "{\"v\":2";
    char buf[256];
    std::snprintf(buf, sizeof(buf),
                  ",\"coins\":%d,\"day\":%d,\"hour\":%.4f,\"outfit\":%d,"
                  "\"tvOn\":%s,\"wardrobeOpen\":%s,"
                  "\"playerX\":%.4f,\"playerZ\":%.4f,\"taX\":%.4f,\"taZ\":%.4f,"
                  "\"questHarvests\":%d,\"questCollects\":%d,\"questTier\":%d",
                  coins, day, hour, outfit, tvOn ? "true" : "false",
                  wardrobeOpen ? "true" : "false", playerX, playerZ, taX, taZ,
                  questHarvests, questCollects, questTier);
    out += buf;
    out += ",\"plots\":[";
    for (size_t i = 0; i < plots.size(); i++) {
        if (i) out += ",";
        const Plot& p = plots[i];
        std::snprintf(buf, sizeof(buf), "{\"kind\":%s,\"stage\":%d,\"progress\":%.4f}",
                      p.kind >= 0
                          ? (std::string("\"") +
                             cropInfo(static_cast<CropKind>(p.kind)).name + "\"").c_str()
                          : "null",
                      p.stage, p.progress);
        out += buf;
    }
    out += "],\"animals\":[";
    for (size_t i = 0; i < animals.size(); i++) {
        if (i) out += ",";
        std::snprintf(buf, sizeof(buf), "{\"ready\":%s,\"in\":%.4f}",
                      animals[i].productReady ? "true" : "false",
                      animals[i].productIn);
        out += buf;
    }
    out += "],\"inventory\":{";
    bool first = true;
    for (auto& kv : inventory) {
        if (!first) out += ",";
        first = false;
        out += "\"" + jsonEscape(kv.first) + "\":" + std::to_string(kv.second);
    }
    out += "}}";
    return out;
}

void FarmGame::loadSaveJson(const std::string& raw) {
    if (raw.empty() || raw.find('{') == std::string::npos) return;
    double v;
    if (jsonNumber(raw, "coins", v)) coins = std::max(0, static_cast<int>(v));
    if (jsonNumber(raw, "day", v)) day = std::max(1, static_cast<int>(v));
    double version = 0;
    jsonNumber(raw, "v", version);
    if (version < 2) return;  // 旧 HTML 存档只继承金币/天数
    if (jsonNumber(raw, "hour", v)) hour = clampf(static_cast<float>(v), 0.0f, 23.99f);
    if (jsonNumber(raw, "outfit", v))
        outfit = std::max(0, std::min(kOutfitCount - 1, static_cast<int>(v)));
    bool b;
    if (jsonBool(raw, "tvOn", b)) tvOn = b;
    if (jsonBool(raw, "wardrobeOpen", b)) wardrobeOpen = b;
    if (jsonNumber(raw, "playerX", v))
        playerX = clampf(static_cast<float>(v), -layout::kWorldX, layout::kWorldX);
    if (jsonNumber(raw, "playerZ", v))
        playerZ = clampf(static_cast<float>(v), -layout::kWorldZ, layout::kWorldZ);
    if (jsonNumber(raw, "taX", v))
        taX = clampf(static_cast<float>(v), -layout::kWorldX, layout::kWorldX);
    if (jsonNumber(raw, "taZ", v))
        taZ = clampf(static_cast<float>(v), -layout::kWorldZ, layout::kWorldZ);
    if (jsonNumber(raw, "questHarvests", v)) questHarvests = std::max(0, (int)v);
    if (jsonNumber(raw, "questCollects", v)) questCollects = std::max(0, (int)v);
    if (jsonNumber(raw, "questTier", v)) questTier = std::max(0, (int)v);

    // plots 数组：逐个对象段解析 kind/stage/progress
    size_t plotsPos = keyPos(raw, "plots");
    if (plotsPos != std::string::npos) {
        size_t cursor = plotsPos;
        for (size_t i = 0; i < plots.size(); i++) {
            size_t open = raw.find('{', cursor);
            if (open == std::string::npos) break;
            size_t close = raw.find('}', open);
            if (close == std::string::npos) break;
            std::string seg = raw.substr(open, close - open + 1);
            int kind = -1;
            for (int k = 0; k < kCropCount; k++) {
                if (seg.find(std::string("\"") +
                             cropInfo(static_cast<CropKind>(k)).name + "\"") !=
                    std::string::npos)
                    kind = k;
            }
            plots[i].kind = kind;
            double stage = 0, progress = 0;
            jsonNumber(seg, "stage", stage);
            jsonNumber(seg, "progress", progress);
            plots[i].stage = kind < 0 ? 0
                                      : std::max(0, std::min(3, static_cast<int>(stage)));
            plots[i].progress = std::max(0.0f, static_cast<float>(progress));
            cursor = close + 1;
        }
    }
    size_t animalsPos = keyPos(raw, "animals");
    if (animalsPos != std::string::npos) {
        size_t cursor = animalsPos;
        for (size_t i = 0; i < animals.size(); i++) {
            size_t open = raw.find('{', cursor);
            if (open == std::string::npos) break;
            size_t close = raw.find('}', open);
            if (close == std::string::npos) break;
            std::string seg = raw.substr(open, close - open + 1);
            bool ready;
            if (jsonBool(seg, "ready", ready)) animals[i].productReady = ready;
            double in;
            if (jsonNumber(seg, "in", in))
                animals[i].productIn = std::max(0.0f, static_cast<float>(in));
            cursor = close + 1;
        }
    }
    size_t invPos = keyPos(raw, "inventory");
    if (invPos != std::string::npos) {
        size_t open = raw.find('{', invPos);
        size_t close = open == std::string::npos ? open : raw.find('}', open);
        if (open != std::string::npos && close != std::string::npos) {
            size_t cursor = open + 1;
            while (cursor < close) {
                size_t q1 = raw.find('"', cursor);
                if (q1 == std::string::npos || q1 >= close) break;
                size_t q2 = raw.find('"', q1 + 1);
                if (q2 == std::string::npos || q2 >= close) break;
                std::string key = raw.substr(q1 + 1, q2 - q1 - 1);
                size_t colon = raw.find(':', q2);
                if (colon == std::string::npos || colon >= close) break;
                inventory[key] = std::atoi(raw.c_str() + colon + 1);
                cursor = colon + 1;
                while (cursor < close && raw[cursor] != ',') cursor++;
                cursor++;
            }
        }
    }
}

}  // namespace peachfarm

// ---------- C API（非 GL 部分；GL 部分在 farm_render_gl.cpp） ----------

namespace {
int copyOut(const std::string& text, char* buf, int cap) {
    int needed = static_cast<int>(text.size());
    if (!buf || cap <= needed) return needed;
    std::memcpy(buf, text.c_str(), text.size() + 1);
    return needed;
}
}  // namespace

extern "C" {

PfGame* pf_create(uint64_t seed) { return new PfGame(seed); }
void pf_destroy(PfGame* game) { delete game; }
void pf_load_save(PfGame* game, const char* json) {
    if (game && json) game->game.loadSaveJson(json);
}
int pf_save_json(PfGame* game, char* buf, int cap) {
    return game ? copyOut(game->game.toSaveJson(), buf, cap) : 0;
}
int pf_ta_state_json(PfGame* game, char* buf, int cap) {
    return game ? copyOut(game->game.taStateJson(), buf, cap) : 0;
}
int pf_save_dirty(PfGame* game) { return game && game->game.saveDirty ? 1 : 0; }
void pf_clear_save_dirty(PfGame* game) {
    if (game) game->game.saveDirty = false;
}
void pf_interact(PfGame* game) { if (game) game->game.interact(); }
void pf_cycle_seed(PfGame* game) { if (game) game->game.cycleSeed(); }
void pf_ta_say(PfGame* game, const char* text) {
    if (game && text) game->game.taSay(text);
}
void pf_ta_move_to(PfGame* game, double x, double z) {
    if (game) game->game.taMoveTo(x, z);
}
void pf_ta_action(PfGame* game, const char* action) {
    if (game && action) game->game.taAction(action);
}
void pf_set_ta_speaking(PfGame* game, int speaking) {
    if (game) game->game.taSpeaking = speaking != 0;
}
int pf_update(PfGame* game, float dt, float moveX, float moveZ) {
    return game && game->game.update(dt, moveX, moveZ) ? 1 : 0;
}
int pf_hud_text(PfGame* game, int which, char* buf, int cap) {
    if (!game) return 0;
    switch (which) {
        case 0: return copyOut(game->game.contextAction(), buf, cap);
        case 1: return copyOut(game->game.seedLabel(), buf, cap);
        case 2: return copyOut(game->game.toast, buf, cap);
        case 3: {
            bool active = game->game.bubbleActive(peachfarm::nowMsSteady());
            return copyOut(active ? game->game.taBubble : "", buf, cap);
        }
        default: return 0;
    }
}
void pf_hud(PfGame* game, PfHud* out) {
    if (!game || !out) return;
    *out = game->hud;
    // 未跑过渲染帧时也给出当前逻辑值（无头/首帧）。
    out->coins = game->game.coins;
    out->day = game->game.day;
    out->hour = game->game.hour;
    out->toastSeq = game->game.toastSeq;
    out->nearTa = game->game.nearTa ? 1 : 0;
    if (out->qualityScale == 0) out->qualityScale = 1.0f;
}

}  // extern "C"
