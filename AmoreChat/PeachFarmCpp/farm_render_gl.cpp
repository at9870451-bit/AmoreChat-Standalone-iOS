// OpenGL ES 3.0 渲染 + GL 相关 C API。由 fix36 Kotlin 渲染器等价移植，
// 着色器升级到 GLSL ES 3.00，VAO/VBO 管理，阴影/昼夜/自适应逻辑不变。
#include "farm_render_gl.h"

#include <GLES3/gl3.h>

#include <algorithm>
#include <cmath>
#include <cstring>

namespace peachfarm {
namespace {

const char* kVertSrc = R"(#version 300 es
layout(location = 0) in vec3 aPos;
layout(location = 1) in vec3 aNormal;
layout(location = 2) in vec4 aColor;
uniform mat4 uVP;
uniform mat4 uLightVP;
out vec3 vNormal;
out vec4 vColor;
out vec3 vWorld;
out vec4 vLightPos;
void main() {
  vNormal = aNormal; vColor = aColor; vWorld = aPos;
  vLightPos = uLightVP * vec4(aPos, 1.0);
  gl_Position = uVP * vec4(aPos, 1.0);
}
)";

const char* kFragSrc = R"(#version 300 es
precision mediump float;
in vec3 vNormal;
in vec4 vColor;
in vec3 vWorld;
in vec4 vLightPos;
uniform vec3 uSunDir;
uniform vec3 uSunColor;
uniform vec3 uAmbient;
uniform vec3 uFogColor;
uniform vec3 uCamPos;
uniform float uEmissive;
uniform sampler2D uShadow;
uniform float uShadowOn;
out vec4 fragColor;
float shadowFactor() {
  if (uShadowOn < 0.5) return 1.0;
  vec3 p = vLightPos.xyz / vLightPos.w * 0.5 + 0.5;
  if (p.x < 0.0 || p.x > 1.0 || p.y < 0.0 || p.y > 1.0 || p.z > 1.0) return 1.0;
  float bias = 0.0018;
  float sum = 0.0;
  float texel = 1.0 / 1024.0;
  for (int dx = -1; dx <= 1; dx++)
    for (int dy = -1; dy <= 1; dy++) {
      float d = texture(uShadow, p.xy + vec2(float(dx), float(dy)) * texel).r;
      sum += (p.z - bias > d) ? 0.0 : 1.0;
    }
  return sum / 9.0;
}
void main() {
  vec3 n = normalize(vNormal);
  float diff = max(dot(n, normalize(uSunDir)), 0.0);
  vec3 lit = vColor.rgb * (uAmbient + uSunColor * diff * shadowFactor());
  vec3 col = mix(lit, vColor.rgb, uEmissive);
  float fog = smoothstep(55.0, 130.0, length(uCamPos - vWorld));
  col = mix(col, uFogColor, fog * (1.0 - uEmissive));
  fragColor = vec4(col, vColor.a);
}
)";

const char* kDepthVert = R"(#version 300 es
layout(location = 0) in vec3 aPos;
uniform mat4 uVP;
void main() { gl_Position = uVP * vec4(aPos, 1.0); }
)";

const char* kDepthFrag = R"(#version 300 es
precision mediump float;
void main() {}
)";

const char* kSkyVert = R"(#version 300 es
layout(location = 0) in vec2 aPos;
out vec2 vUv;
void main() { vUv = aPos * 0.5 + 0.5; gl_Position = vec4(aPos, 0.999, 1.0); }
)";

const char* kSkyFrag = R"(#version 300 es
precision mediump float;
in vec2 vUv;
uniform vec3 uTop;
uniform vec3 uHorizon;
out vec4 fragColor;
void main() { fragColor = vec4(mix(uHorizon, uTop, pow(vUv.y, 1.4)), 1.0); }
)";

GLuint compileShader(GLenum type, const char* src) {
    GLuint id = glCreateShader(type);
    glShaderSource(id, 1, &src, nullptr);
    glCompileShader(id);
    return id;
}
GLuint buildProgram(const char* vert, const char* frag) {
    GLuint id = glCreateProgram();
    glAttachShader(id, compileShader(GL_VERTEX_SHADER, vert));
    glAttachShader(id, compileShader(GL_FRAGMENT_SHADER, frag));
    glLinkProgram(id);
    return id;
}

void makeMeshVao(GLuint& vao, GLuint& vbo) {
    glGenVertexArrays(1, &vao);
    glGenBuffers(1, &vbo);
    glBindVertexArray(vao);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 40, nullptr);
    glEnableVertexAttribArray(1);
    glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 40,
                          reinterpret_cast<const void*>(12));
    glEnableVertexAttribArray(2);
    glVertexAttribPointer(2, 4, GL_FLOAT, GL_FALSE, 40,
                          reinterpret_cast<const void*>(24));
    glBindVertexArray(0);
}
void uploadMesh(GLuint vao, GLuint vbo, const MeshBuilder& builder, bool dynamic) {
    glBindVertexArray(vao);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glBufferData(GL_ARRAY_BUFFER,
                 static_cast<GLsizeiptr>(builder.data.size() * sizeof(float)),
                 builder.data.empty() ? nullptr : builder.data.data(),
                 dynamic ? GL_DYNAMIC_DRAW : GL_STATIC_DRAW);
    glBindVertexArray(0);
}

// 列主序矩阵（与 Android Matrix 同约定）
void perspective(float out[16], float fovyDeg, float aspect, float nearZ, float farZ) {
    std::memset(out, 0, 16 * sizeof(float));
    float f = 1.0f / std::tan(fovyDeg * 3.14159265f / 360.0f);
    out[0] = f / aspect;
    out[5] = f;
    out[10] = (farZ + nearZ) / (nearZ - farZ);
    out[11] = -1.0f;
    out[14] = 2.0f * farZ * nearZ / (nearZ - farZ);
}
void ortho(float out[16], float l, float r, float b, float t, float n, float f) {
    std::memset(out, 0, 16 * sizeof(float));
    out[0] = 2.0f / (r - l);
    out[5] = 2.0f / (t - b);
    out[10] = -2.0f / (f - n);
    out[12] = -(r + l) / (r - l);
    out[13] = -(t + b) / (t - b);
    out[14] = -(f + n) / (f - n);
    out[15] = 1.0f;
}
void lookAt(float out[16], float ex, float ey, float ez,
            float cx, float cy, float cz) {
    float zx = ex - cx, zy = ey - cy, zz = ez - cz;
    float zl = std::max(std::sqrt(zx * zx + zy * zy + zz * zz), 1e-6f);
    zx /= zl; zy /= zl; zz /= zl;
    // x = up(0,1,0) x z
    float xx = zz, xy = 0.0f, xz = -zx;
    float xl = std::max(std::sqrt(xx * xx + xz * xz), 1e-6f);
    xx /= xl; xz /= xl;
    // y = z x x
    float yx = zy * xz - zz * xy;
    float yy = zz * xx - zx * xz;
    float yz = zx * xy - zy * xx;
    out[0] = xx; out[1] = yx; out[2] = zx; out[3] = 0;
    out[4] = xy; out[5] = yy; out[6] = zy; out[7] = 0;
    out[8] = xz; out[9] = yz; out[10] = zz; out[11] = 0;
    out[12] = -(xx * ex + xy * ey + xz * ez);
    out[13] = -(yx * ex + yy * ey + yz * ez);
    out[14] = -(zx * ex + zy * ey + zz * ez);
    out[15] = 1.0f;
}
void multiply(float out[16], const float a[16], const float b[16]) {
    float r[16];
    for (int col = 0; col < 4; col++)
        for (int row = 0; row < 4; row++) {
            float sum = 0;
            for (int k = 0; k < 4; k++) sum += a[k * 4 + row] * b[col * 4 + k];
            r[col * 4 + row] = sum;
        }
    std::memcpy(out, r, sizeof(r));
}
float clampf(float v, float lo, float hi) { return std::max(lo, std::min(hi, v)); }

}  // namespace

void FarmRenderer::surfaceCreated(uint32_t taColorArgb) {
    taColor_ = rgb(taColorArgb & 0xFFFFFF);
    mainProg_.id = buildProgram(kVertSrc, kFragSrc);
    depthProg_.id = buildProgram(kDepthVert, kDepthFrag);
    skyProg_.id = buildProgram(kSkyVert, kSkyFrag);
    auto loc = [](GLuint prog, const char* name) {
        return glGetUniformLocation(prog, name);
    };
    mainProg_.uVP = loc(mainProg_.id, "uVP");
    mainProg_.uLightVP = loc(mainProg_.id, "uLightVP");
    mainProg_.uSunDir = loc(mainProg_.id, "uSunDir");
    mainProg_.uSunColor = loc(mainProg_.id, "uSunColor");
    mainProg_.uAmbient = loc(mainProg_.id, "uAmbient");
    mainProg_.uFogColor = loc(mainProg_.id, "uFogColor");
    mainProg_.uCamPos = loc(mainProg_.id, "uCamPos");
    mainProg_.uEmissive = loc(mainProg_.id, "uEmissive");
    mainProg_.uShadow = loc(mainProg_.id, "uShadow");
    mainProg_.uShadowOn = loc(mainProg_.id, "uShadowOn");
    depthProg_.uVP = loc(depthProg_.id, "uVP");
    skyProg_.uTop = loc(skyProg_.id, "uTop");
    skyProg_.uHorizon = loc(skyProg_.id, "uHorizon");

    makeMeshVao(staticVao_, staticVbo_);
    makeMeshVao(dynamicVao_, dynamicVbo_);
    makeMeshVao(emissiveVao_, emissiveVbo_);
    glGenVertexArrays(1, &skyVao_);
    glGenBuffers(1, &skyVbo_);
    glBindVertexArray(skyVao_);
    glBindBuffer(GL_ARRAY_BUFFER, skyVbo_);
    const float quad[8] = {-1, -1, 1, -1, -1, 1, 1, 1};
    glBufferData(GL_ARRAY_BUFFER, sizeof(quad), quad, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, nullptr);
    glBindVertexArray(0);

    // 阴影贴图 FBO（深度纹理，PCF 手工采样）
    glGenTextures(1, &shadowTex_);
    glBindTexture(GL_TEXTURE_2D, shadowTex_);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_MODE, GL_NONE);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT24, 1024, 1024, 0,
                 GL_DEPTH_COMPONENT, GL_UNSIGNED_INT, nullptr);
    glGenFramebuffers(1, &shadowFbo_);
    glBindFramebuffer(GL_FRAMEBUFFER, shadowFbo_);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D,
                           shadowTex_, 0);
    // GLES 3.0 没有桌面 GL 的 glDrawBuffer；用 glDrawBuffers(1, {GL_NONE})
    // 声明颜色附件为空（仅深度阴影 FBO 的标准写法）。
    const GLenum noColor = GL_NONE;
    glDrawBuffers(1, &noColor);
    glReadBuffer(GL_NONE);
    shadowReady_ =
        glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
    staticCount_ = 0;  // 上下文重建：静态网格下帧重新上传
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    ready_ = true;
}

void FarmRenderer::surfaceChanged(int width, int height) {
    width_ = std::max(width, 1);
    height_ = std::max(height, 1);
}

void FarmRenderer::adaptQuality(float dt, PfHud& hud) {
    frameEmaMs_ = frameEmaMs_ * 0.95f + dt * 1000.0f * 0.05f;
    qualityTimer_ += dt;
    hud.qualityChanged = 0;
    if (qualityTimer_ < 2.5f) return;
    qualityTimer_ = 0;
    const float scales[3] = {1.0f, 0.85f, 0.7f};
    if (frameEmaMs_ > 24.0f && qualityTier_ < 2) {
        qualityTier_++;
        hud.qualityScale = scales[qualityTier_];
        hud.qualityChanged = 1;
    } else if (frameEmaMs_ < 13.0f && qualityTier_ > 0) {
        qualityTier_--;
        hud.qualityScale = scales[qualityTier_];
        hud.qualityChanged = 1;
    }
}

bool FarmRenderer::drawFrame(FarmGame& game, float dtRaw, float joyX, float joyY,
                             float camYaw, float camPitch, bool firstPerson,
                             PfHud& hud) {
    float dt = clampf(dtRaw, 0.001f, 0.05f);
    elapsed_ += dt;

    // 摇杆（屏幕方向）-> 世界方向（按相机偏航）
    float fwdX = std::sin(camYaw), fwdZ = -std::cos(camYaw);
    float rightX = std::cos(camYaw), rightZ = std::sin(camYaw);
    float moveX = rightX * joyX + fwdX * (-joyY);
    float moveZ = rightZ * joyX + fwdZ * (-joyY);
    bool enteredNear = game.update(dt, moveX, moveZ);

    if (hud.qualityScale == 0) hud.qualityScale = 1.0f;
    adaptQuality(dt, hud);

    SunState sun = sunStateForHour(game.hour);

    // 静态场景只构建一次（上下文重建后 staticBuilder 仍在，重新上传）
    if (staticBuilder_.data.empty()) buildStaticScene(staticBuilder_, game);
    if (ready_ && staticCount_ == 0) {
        uploadMesh(staticVao_, staticVbo_, staticBuilder_, false);
        staticCount_ = staticBuilder_.vertexCount();
    }
    buildDynamicScene(dynamicBuilder_, emissiveBuilder_, game, sun, elapsed_,
                      firstPerson, taColor_);

    // 相机：斜45度 / 第一人称（横竖屏由宽高比自适应）
    float cam[6];
    if (firstPerson) {
        float eyeY = game.playerSitting ? 1.25f : 1.62f;
        float pitch = clampf(camPitch, -1.1f, 1.1f);
        cam[0] = game.playerX; cam[1] = eyeY; cam[2] = game.playerZ;
        cam[3] = game.playerX + std::sin(camYaw) * std::cos(pitch) * 6.0f;
        cam[4] = eyeY + std::sin(pitch) * 6.0f;
        cam[5] = game.playerZ - std::cos(camYaw) * std::cos(pitch) * 6.0f;
    } else {
        float dist = 25.0f, pitch = 0.785f;  // 斜45度
        cam[0] = game.playerX - std::sin(camYaw) * std::cos(pitch) * dist;
        cam[1] = std::sin(pitch) * dist + 1.2f;
        cam[2] = game.playerZ + std::cos(camYaw) * std::cos(pitch) * dist;
        cam[3] = game.playerX; cam[4] = 1.2f; cam[5] = game.playerZ;
    }
    float proj[16], view[16], vp[16], lightVp[16];
    perspective(proj, firstPerson ? 68.0f : 46.0f,
                static_cast<float>(width_) / height_, 0.1f, 220.0f);
    lookAt(view, cam[0], cam[1], cam[2], cam[3], cam[4], cam[5]);
    multiply(vp, proj, view);

    // TA 头顶气泡投影（宿主原生气泡跟随此比例坐标）
    hud.coins = game.coins;
    hud.day = game.day;
    hud.hour = game.hour;
    hud.toastSeq = game.toastSeq;
    hud.nearTa = game.nearTa ? 1 : 0;
    hud.bubbleVisible = 0;
    hud.bubbleX = 0.5f;
    hud.bubbleY = 0.3f;
    if (game.bubbleActive(nowMsSteady())) {
        float head[4] = {game.taX, 2.25f, game.taZ, 1.0f};
        float clip[4];
        for (int row = 0; row < 4; row++)
            clip[row] = vp[row] * head[0] + vp[4 + row] * head[1] +
                        vp[8 + row] * head[2] + vp[12 + row] * head[3];
        if (clip[3] > 0.1f) {
            float bx = clip[0] / clip[3] * 0.5f + 0.5f;
            float by = 0.5f - clip[1] / clip[3] * 0.5f;
            hud.bubbleX = bx;
            hud.bubbleY = by;
            hud.bubbleVisible =
                (bx >= -0.1f && bx <= 1.1f && by >= -0.1f && by <= 1.1f) ? 1 : 0;
        }
    }

    if (!ready_) return enteredNear;

    uploadMesh(dynamicVao_, dynamicVbo_, dynamicBuilder_, true);
    uploadMesh(emissiveVao_, emissiveVbo_, emissiveBuilder_, true);

    // 阴影贴图
    bool shadowOn = shadowReady_ && sun.elevation > 0.03f;
    if (shadowOn) {
        float lightProj[16], lightView[16];
        ortho(lightProj, -34, 34, -34, 34, 1, 120);
        lookAt(lightView, game.playerX + sun.dir[0] * 55, sun.dir[1] * 55,
               game.playerZ + sun.dir[2] * 55, game.playerX, 0, game.playerZ);
        multiply(lightVp, lightProj, lightView);
        glBindFramebuffer(GL_FRAMEBUFFER, shadowFbo_);
        glViewport(0, 0, 1024, 1024);
        glClear(GL_DEPTH_BUFFER_BIT);
        glEnable(GL_DEPTH_TEST);
        glUseProgram(depthProg_.id);
        glUniformMatrix4fv(depthProg_.uVP, 1, GL_FALSE, lightVp);
        glBindVertexArray(staticVao_);
        glDrawArrays(GL_TRIANGLES, 0, static_cast<GLsizei>(staticCount_));
        glBindVertexArray(dynamicVao_);
        glDrawArrays(GL_TRIANGLES, 0,
                     static_cast<GLsizei>(dynamicBuilder_.vertexCount()));
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
    } else {
        std::memset(lightVp, 0, sizeof(lightVp));
        lightVp[0] = lightVp[5] = lightVp[10] = lightVp[15] = 1.0f;
    }

    glViewport(0, 0, width_, height_);
    glClearColor(sun.horizon[0], sun.horizon[1], sun.horizon[2], 1.0f);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);

    // 天空渐变
    glDisable(GL_DEPTH_TEST);
    glDepthMask(GL_FALSE);
    glUseProgram(skyProg_.id);
    glUniform3fv(skyProg_.uTop, 1, sun.skyTop);
    glUniform3fv(skyProg_.uHorizon, 1, sun.horizon);
    glBindVertexArray(skyVao_);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glDepthMask(GL_TRUE);
    glEnable(GL_DEPTH_TEST);
    glEnable(GL_BLEND);
    glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);

    auto drawMesh = [&](GLuint vao, size_t count, float emissive, bool useShadow) {
        if (count == 0) return;
        glUseProgram(mainProg_.id);
        glUniformMatrix4fv(mainProg_.uVP, 1, GL_FALSE, vp);
        glUniformMatrix4fv(mainProg_.uLightVP, 1, GL_FALSE, lightVp);
        glUniform3fv(mainProg_.uSunDir, 1, sun.dir);
        glUniform3fv(mainProg_.uSunColor, 1, sun.color);
        glUniform3fv(mainProg_.uAmbient, 1, sun.ambient);
        glUniform3fv(mainProg_.uFogColor, 1, sun.horizon);
        glUniform3f(mainProg_.uCamPos, cam[0], cam[1], cam[2]);
        glUniform1f(mainProg_.uEmissive, emissive);
        glUniform1f(mainProg_.uShadowOn, useShadow ? 1.0f : 0.0f);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, shadowTex_);
        glUniform1i(mainProg_.uShadow, 0);
        glBindVertexArray(vao);
        glDrawArrays(GL_TRIANGLES, 0, static_cast<GLsizei>(count));
    };
    drawMesh(staticVao_, staticCount_, 0.0f, shadowOn);
    drawMesh(dynamicVao_, dynamicBuilder_.vertexCount(), 0.0f, shadowOn);
    drawMesh(emissiveVao_, emissiveBuilder_.vertexCount(), 1.0f, false);
    glBindVertexArray(0);
    return enteredNear;
}

}  // namespace peachfarm

extern "C" {

void pf_gl_surface_created(PfGame* game, uint32_t taColorArgb) {
    if (game) game->renderer.surfaceCreated(taColorArgb);
}
void pf_gl_surface_changed(PfGame* game, int width, int height) {
    if (game) game->renderer.surfaceChanged(width, height);
}
int pf_gl_draw_frame(PfGame* game, float dt, float joyX, float joyY,
                     float camYaw, float camPitch, int firstPerson) {
    if (!game) return 0;
    return game->renderer.drawFrame(game->game, dt, joyX, joyY, camYaw, camPitch,
                                    firstPerson != 0, game->hud)
               ? 1 : 0;
}

}  // extern "C"
