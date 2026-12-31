// 蜜桃农场 OpenGL ES 渲染（平台无关，Android/iOS 共用）：
// 主路径 ES 3.0（GLSL ES 3.00 + VAO），fix53 起 ES3 着色器失败
// 自动回退 GLSL ES 1.00、ES2 上下文走无 VAO 降级路径；方向光 +
// 1024 阴影贴图 PCF、昼夜天空/雾、EGL MSAA 抗锯齿配合（宿主选
// MSAA 配置）、全分辨率、帧率自适应降档（1/0.85/0.7）。
#pragma once

#include "farm_core.h"
#include "farm_geometry.h"

#include <string>

namespace peachfarm {

class FarmRenderer {
  public:
    // GL 上下文内调用；上下文丢失重建时再次调用即可（旧 GL 对象直接弃用）。
    void surfaceCreated(uint32_t taColorArgb);
    void surfaceChanged(int width, int height);
    // 一帧全流程（逻辑推进在 FarmGame::update，渲染在此）。
    // hud 出参：气泡投影坐标/自适应倍率等。返回刚走近 TA。
    bool drawFrame(FarmGame& game, float dt, float joyX, float joyY,
                   float camYaw, float camPitch, bool firstPerson, PfHud& hud);
    // 渲染诊断：空串=正常；降级在用/着色器或 GL 错误时为说明原文。
    const std::string& lastError() const { return lastError_; }
    int framesDrawn() const { return framesDrawn_; }

  private:
    struct Program {
        unsigned id = 0;
        int uVP = -1, uLightVP = -1, uSunDir = -1, uSunColor = -1;
        int uAmbient = -1, uFogColor = -1, uCamPos = -1, uEmissive = -1;
        int uShadow = -1, uShadowOn = -1, uTop = -1, uHorizon = -1;
    };
    Program mainProg_, depthProg_, skyProg_;
    unsigned staticVao_ = 0, staticVbo_ = 0;
    unsigned dynamicVao_ = 0, dynamicVbo_ = 0;
    unsigned emissiveVao_ = 0, emissiveVbo_ = 0;
    unsigned skyVao_ = 0, skyVbo_ = 0;
    size_t staticCount_ = 0;
    unsigned shadowFbo_ = 0, shadowTex_ = 0, dummyTex_ = 0;
    bool shadowReady_ = false, ready_ = false;
    bool es3_ = false, degraded_ = false;
    int framesDrawn_ = 0;
    std::string lastError_;
    int width_ = 1, height_ = 1;
    float elapsed_ = 0;
    Color taColor_ = rgb(0xFF5C9A);
    MeshBuilder staticBuilder_, dynamicBuilder_, emissiveBuilder_;
    float frameEmaMs_ = 16.0f, qualityTimer_ = 0;
    int qualityTier_ = 0;

    void adaptQuality(float dt, PfHud& hud);
};

}  // namespace peachfarm

// C API 句柄实体（farm_core.cpp / farm_render_gl.cpp 共用定义）。
struct PfGame {
    explicit PfGame(uint64_t seed) : game(seed) {}
    peachfarm::FarmGame game;
    peachfarm::FarmRenderer renderer;
    PfHud hud{};
};
