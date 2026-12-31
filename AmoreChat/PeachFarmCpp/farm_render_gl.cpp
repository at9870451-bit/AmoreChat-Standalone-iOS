// OpenGL ES 渲染 + GL 相关 C API。由 fix36 Kotlin 渲染器等价移植，
// 主路径 GLSL ES 3.00 + VAO/VBO（ES3 上下文）；fix53 起加双路径
// 降级：ES3 着色器编译/链接失败时自动回退 GLSL ES 1.00 着色器
// （ES3 上下文同样接受），宿主只给到 ES2 上下文时走 ES1.00 着色器
// + 无 VAO 的逐帧属性绑定 + 16 位深度阴影贴图。所有编译/链接/GL
// 错误都记录到 lastError 并打 stderr，不再静默白屏；程序全挂时
// 仍每帧清天空色，宿主可经 pf_gl_last_error 显示诊断。
#include "farm_render_gl.h"

#include <GLES3/gl3.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>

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
out vec4 fragColor;
void main() { fragColor = vec4(1.0); }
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

// ---- GLSL ES 1.00 降级着色器（fix53）：与 ES3 版逐项等价，
// attribute/varying/gl_FragColor/texture2D，属性位置靠链接前
// glBindAttribLocation 钉死 0/1/2，与 VAO/逐帧绑定约定一致。 ----
const char* kVertSrcES2 = R"(
attribute vec3 aPos;
attribute vec3 aNormal;
attribute vec4 aColor;
uniform mat4 uVP;
uniform mat4 uLightVP;
varying vec3 vNormal;
varying vec4 vColor;
varying vec3 vWorld;
varying vec4 vLightPos;
void main() {
  vNormal = aNormal; vColor = aColor; vWorld = aPos;
  vLightPos = uLightVP * vec4(aPos, 1.0);
  gl_Position = uVP * vec4(aPos, 1.0);
}
)";

const char* kFragSrcES2 = R"(
precision mediump float;
varying vec3 vNormal;
varying vec4 vColor;
varying vec3 vWorld;
varying vec4 vLightPos;
uniform vec3 uSunDir;
uniform vec3 uSunColor;
uniform vec3 uAmbient;
uniform vec3 uFogColor;
uniform vec3 uCamPos;
uniform float uEmissive;
uniform sampler2D uShadow;
uniform float uShadowOn;
float shadowFactor() {
  if (uShadowOn < 0.5) return 1.0;
  vec3 p = vLightPos.xyz / vLightPos.w * 0.5 + 0.5;
  if (p.x < 0.0 || p.x > 1.0 || p.y < 0.0 || p.y > 1.0 || p.z > 1.0) return 1.0;
  float bias = 0.0018;
  float sum = 0.0;
  float texel = 1.0 / 1024.0;
  for (int dx = -1; dx <= 1; dx++)
    for (int dy = -1; dy <= 1; dy++) {
      float d = texture2D(uShadow, p.xy + vec2(float(dx), float(dy)) * texel).r;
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
  gl_FragColor = vec4(col, vColor.a);
}
)";

const char* kDepthVertES2 = R"(
attribute vec3 aPos;
uniform mat4 uVP;
void main() { gl_Position = uVP * vec4(aPos, 1.0); }
)";

const char* kDepthFragES2 = R"(
precision mediump float;
void main() { gl_FragColor = vec4(1.0); }
)";

const char* kSkyVertES2 = R"(
attribute vec2 aPos;
varying vec2 vUv;
void main() { vUv = aPos * 0.5 + 0.5; gl_Position = vec4(aPos, 0.999, 1.0); }
)";

const char* kSkyFragES2 = R"(
precision mediump float;
varying vec2 vUv;
uniform vec3 uTop;
uniform vec3 uHorizon;
void main() { gl_FragColor = vec4(mix(uHorizon, uTop, pow(vUv.y, 1.4)), 1.0); }
)";

// 编译/链接一律查状态：失败打日志并把原因写进 errorOut，返回 0。
// fix52 前不查状态，着色器挂了也照常 glUseProgram 一个未链接的
// 程序，画面静默全白且无任何线索。
GLuint compileShader(GLenum type, const char* src, const char* name,
                     std::string& errorOut) {
    GLuint id = glCreateShader(type);
    if (id == 0) {
        errorOut = std::string(name) + ": glCreateShader failed";
        return 0;
    }
    glShaderSource(id, 1, &src, nullptr);
    glCompileShader(id);
    GLint ok = GL_FALSE;
    glGetShaderiv(id, GL_COMPILE_STATUS, &ok);
    if (ok != GL_TRUE) {
        char log[1024] = {0};
        glGetShaderInfoLog(id, sizeof(log) - 1, nullptr, log);
        errorOut = std::string(name) + " compile: " + log;
        std::fprintf(stderr, "[PeachFarm] %s\n", errorOut.c_str());
        glDeleteShader(id);
        return 0;
    }
    return id;
}
GLuint buildProgram(const char* vert, const char* frag, const char* name,
                    std::string& errorOut) {
    GLuint vs = compileShader(GL_VERTEX_SHADER, vert, name, errorOut);
    GLuint fs = compileShader(GL_FRAGMENT_SHADER, frag, name, errorOut);
    if (vs == 0 || fs == 0) {
        if (vs) glDeleteShader(vs);
        if (fs) glDeleteShader(fs);
        return 0;
    }
    GLuint id = glCreateProgram();
    glAttachShader(id, vs);
    glAttachShader(id, fs);
    // ES1.00 着色器无 layout(location)，链接前钉死；ES3.00 已写
    // layout 时同名绑定与之冲突则以 layout 为准，无副作用。
    glBindAttribLocation(id, 0, "aPos");
    glBindAttribLocation(id, 1, "aNormal");
    glBindAttribLocation(id, 2, "aColor");
    glLinkProgram(id);
    glDeleteShader(vs);
    glDeleteShader(fs);
    GLint ok = GL_FALSE;
    glGetProgramiv(id, GL_LINK_STATUS, &ok);
    if (ok != GL_TRUE) {
        char log[1024] = {0};
        glGetProgramInfoLog(id, sizeof(log) - 1, nullptr, log);
        errorOut = std::string(name) + " link: " + log;
        std::fprintf(stderr, "[PeachFarm] %s\n", errorOut.c_str());
        glDeleteProgram(id);
        return 0;
    }
    return id;
}

// 交错顶点 pos3+normal3+color4，步长 40 字节（与 farm_geometry 约定）。
void setMeshAttribs() {
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 40, nullptr);
    glEnableVertexAttribArray(1);
    glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 40,
                          reinterpret_cast<const void*>(12));
    glEnableVertexAttribArray(2);
    glVertexAttribPointer(2, 4, GL_FLOAT, GL_FALSE, 40,
                          reinterpret_cast<const void*>(24));
}
void makeMeshVao(GLuint& vao, GLuint& vbo, bool es3) {
    vao = 0;
    glGenBuffers(1, &vbo);
    if (!es3) return;  // ES2 无 VAO（OES 扩展不依赖），绘制时逐帧绑定
    glGenVertexArrays(1, &vao);
    glBindVertexArray(vao);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    setMeshAttribs();
    glBindVertexArray(0);
}
void uploadMesh(GLuint vao, GLuint vbo, const MeshBuilder& builder,
                bool dynamic, bool es3) {
    if (es3) glBindVertexArray(vao);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glBufferData(GL_ARRAY_BUFFER,
                 static_cast<GLsizeiptr>(builder.data.size() * sizeof(float)),
                 builder.data.empty() ? nullptr : builder.data.data(),
                 dynamic ? GL_DYNAMIC_DRAW : GL_STATIC_DRAW);
    if (es3) glBindVertexArray(0);
}
// 绘制前绑定网格：ES3 绑 VAO；ES2 绑 VBO 并重设属性指针。
// posOnly（阴影深度遍/天空）只开 0 号属性并关 1/2，避免 ES2
// 驱动校验未被着色器使用的启用属性数组。
void bindMesh(GLuint vao, GLuint vbo, bool es3, bool posOnly, bool skyQuad) {
    if (es3) {
        glBindVertexArray(vao);
        return;
    }
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glEnableVertexAttribArray(0);
    if (skyQuad) {
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, nullptr);
    } else {
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 40, nullptr);
    }
    if (posOnly) {
        glDisableVertexAttribArray(1);
        glDisableVertexAttribArray(2);
    } else {
        glEnableVertexAttribArray(1);
        glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 40,
                              reinterpret_cast<const void*>(12));
        glEnableVertexAttribArray(2);
        glVertexAttribPointer(2, 4, GL_FLOAT, GL_FALSE, 40,
                              reinterpret_cast<const void*>(24));
    }
}
void unbindMesh(bool es3) {
    if (es3) glBindVertexArray(0);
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
    lastError_.clear();
    framesDrawn_ = 0;
    // 排掉宿主/上一上下文残留的错误码，避免误报到本帧自检。
    while (glGetError() != GL_NO_ERROR) {
    }
    // 上下文真版本以 GL_VERSION 为准，不信宿主口头声明：
    // ES3 才可用 VAO 与 GLSL ES 3.00，ES2 必须走降级路径，
    // 否则 #version 300 es 着色器编译必挂、画面静默全白。
    const char* version =
        reinterpret_cast<const char*>(glGetString(GL_VERSION));
    es3_ = version != nullptr &&
           std::strstr(version, "OpenGL ES 3") != nullptr;
    std::fprintf(stderr, "[PeachFarm] GL_VERSION=%s es3=%d\n",
                 version ? version : "(null)", es3_ ? 1 : 0);

    std::string err;
    if (es3_) {
        mainProg_.id = buildProgram(kVertSrc, kFragSrc, "main(es3)", err);
        depthProg_.id = buildProgram(kDepthVert, kDepthFrag, "depth(es3)", err);
        skyProg_.id = buildProgram(kSkyVert, kSkyFrag, "sky(es3)", err);
    }
    if (!es3_ || mainProg_.id == 0 || skyProg_.id == 0) {
        // 降级：GLSL ES 1.00（ES3 上下文同样接受）。阴影程序可缺
        // （缺了只关阴影），主/天空程序必须有一个能用。
        if (es3_) {
            std::fprintf(stderr,
                         "[PeachFarm] ES3 shaders failed (%s), "
                         "falling back to GLSL ES 1.00\n", err.c_str());
            if (mainProg_.id) { glDeleteProgram(mainProg_.id); mainProg_.id = 0; }
            if (depthProg_.id) { glDeleteProgram(depthProg_.id); depthProg_.id = 0; }
            if (skyProg_.id) { glDeleteProgram(skyProg_.id); skyProg_.id = 0; }
        }
        std::string err2;
        mainProg_.id = buildProgram(kVertSrcES2, kFragSrcES2, "main(es2)", err2);
        depthProg_.id = buildProgram(kDepthVertES2, kDepthFragES2, "depth(es2)", err2);
        skyProg_.id = buildProgram(kSkyVertES2, kSkyFragES2, "sky(es2)", err2);
        if (mainProg_.id != 0 && skyProg_.id != 0) {
            degraded_ = true;
            lastError_ = es3_ ? ("ES3 shader failed, ES2 fallback in use: " + err)
                              : "ES2 context, GLSL ES 1.00 path in use";
        } else {
            lastError_ = "shader build failed: " + (err2.empty() ? err : err2);
        }
    }
    auto loc = [](GLuint prog, const char* name) {
        return prog ? glGetUniformLocation(prog, name) : -1;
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

    makeMeshVao(staticVao_, staticVbo_, es3_);
    makeMeshVao(dynamicVao_, dynamicVbo_, es3_);
    makeMeshVao(emissiveVao_, emissiveVbo_, es3_);
    skyVao_ = 0;
    if (es3_) glGenVertexArrays(1, &skyVao_);
    glGenBuffers(1, &skyVbo_);
    if (es3_) glBindVertexArray(skyVao_);
    glBindBuffer(GL_ARRAY_BUFFER, skyVbo_);
    const float quad[8] = {-1, -1, 1, -1, -1, 1, 1, 1};
    glBufferData(GL_ARRAY_BUFFER, sizeof(quad), quad, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, nullptr);
    if (es3_) glBindVertexArray(0);

    // 阴影贴图 FBO（深度纹理，PCF 手工采样）
    glGenTextures(1, &shadowTex_);
    glBindTexture(GL_TEXTURE_2D, shadowTex_);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    if (es3_) {
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_MODE, GL_NONE);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT24, 1024, 1024, 0,
                     GL_DEPTH_COMPONENT, GL_UNSIGNED_INT, nullptr);
    } else {
        // ES2 深度纹理（OES_depth_texture）：16 位 + UNSIGNED_SHORT。
        glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT, 1024, 1024, 0,
                     GL_DEPTH_COMPONENT, GL_UNSIGNED_SHORT, nullptr);
    }
    glGenFramebuffers(1, &shadowFbo_);
    GLint viewFbo = 0;
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &viewFbo);
    glBindFramebuffer(GL_FRAMEBUFFER, shadowFbo_);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D,
                           shadowTex_, 0);
    if (es3_) {
        // GLES 3.0 没有桌面 GL 的 glDrawBuffer；用 glDrawBuffers(1, {GL_NONE})
        // 声明颜色附件为空（仅深度阴影 FBO 的标准写法）。ES2 无此 API。
        const GLenum noColor = GL_NONE;
        glDrawBuffers(1, &noColor);
        glReadBuffer(GL_NONE);
    }
    shadowReady_ = depthProg_.id != 0 &&
        glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
    if (!shadowReady_) {
        std::fprintf(stderr, "[PeachFarm] shadow FBO incomplete, shadows off\n");
    }
    glBindFramebuffer(GL_FRAMEBUFFER, static_cast<GLuint>(viewFbo));
    // 1x1 白纹理：阴影关时绑它，避免采样未完整深度纹理
    // （ES2 未完整纹理采样返回黑，部分驱动还会报错）。
    glGenTextures(1, &dummyTex_);
    glBindTexture(GL_TEXTURE_2D, dummyTex_);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    const unsigned char white[4] = {255, 255, 255, 255};
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 1, 1, 0, GL_RGBA,
                 GL_UNSIGNED_BYTE, white);
    staticCount_ = 0;  // 上下文重建：静态网格下帧重新上传
    // ready_ 只表示主/天空程序可用；不可用时 drawFrame 仍清天空色
    // 并保留 lastError_ 给宿主显示，绝不再静默白屏。
    ready_ = mainProg_.id != 0 && skyProg_.id != 0;
    GLenum glErr = glGetError();
    if (glErr != GL_NO_ERROR && lastError_.empty()) {
        char buf[96];
        std::snprintf(buf, sizeof(buf), "glGetError 0x%x after surfaceCreated",
                      static_cast<unsigned>(glErr));
        lastError_ = buf;
        std::fprintf(stderr, "[PeachFarm] %s\n", lastError_.c_str());
    }
    std::fprintf(stderr,
                 "[PeachFarm] surfaceCreated ready=%d degraded=%d shadow=%d\n",
                 ready_ ? 1 : 0, degraded_ ? 1 : 0, shadowReady_ ? 1 : 0);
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
        uploadMesh(staticVao_, staticVbo_, staticBuilder_, false, es3_);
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

    framesDrawn_++;
    if (!ready_) {
        // 程序全挂也每帧清天空色 + 留诊断，绝不留白屏（fix52 前
        // 直接 return，连清屏都没有，宿主白底透出来就是整屏白）。
        glViewport(0, 0, width_, height_);
        glClearColor(sun.horizon[0], sun.horizon[1], sun.horizon[2], 1.0f);
        glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
        return enteredNear;
    }

    uploadMesh(dynamicVao_, dynamicVbo_, dynamicBuilder_, true, es3_);
    uploadMesh(emissiveVao_, emissiveVbo_, emissiveBuilder_, true, es3_);

    // 阴影贴图
    bool shadowOn = shadowReady_ && sun.elevation > 0.03f;
    if (shadowOn) {
        float lightProj[16], lightView[16];
        ortho(lightProj, -34, 34, -34, 34, 1, 120);
        lookAt(lightView, game.playerX + sun.dir[0] * 55, sun.dir[1] * 55,
               game.playerZ + sun.dir[2] * 55, game.playerX, 0, game.playerZ);
        multiply(lightVp, lightProj, lightView);
        // GLKView 绑定的绘制目标并非 0，旋转或缩放还可能重建它。
        GLint viewFbo = 0;
        glGetIntegerv(GL_FRAMEBUFFER_BINDING, &viewFbo);
        glBindFramebuffer(GL_FRAMEBUFFER, shadowFbo_);
        glViewport(0, 0, 1024, 1024);
        glClear(GL_DEPTH_BUFFER_BIT);
        glEnable(GL_DEPTH_TEST);
        glUseProgram(depthProg_.id);
        glUniformMatrix4fv(depthProg_.uVP, 1, GL_FALSE, lightVp);
        bindMesh(staticVao_, staticVbo_, es3_, true, false);
        glDrawArrays(GL_TRIANGLES, 0, static_cast<GLsizei>(staticCount_));
        bindMesh(dynamicVao_, dynamicVbo_, es3_, true, false);
        glDrawArrays(GL_TRIANGLES, 0,
                     static_cast<GLsizei>(dynamicBuilder_.vertexCount()));
        unbindMesh(es3_);
        glBindFramebuffer(GL_FRAMEBUFFER, static_cast<GLuint>(viewFbo));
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
    bindMesh(skyVao_, skyVbo_, es3_, true, true);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    unbindMesh(es3_);
    glDepthMask(GL_TRUE);
    glEnable(GL_DEPTH_TEST);
    glEnable(GL_BLEND);
    glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);

    auto drawMesh = [&](GLuint vao, GLuint vbo, size_t count, float emissive,
                        bool useShadow) {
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
        glBindTexture(GL_TEXTURE_2D, useShadow ? shadowTex_ : dummyTex_);
        glUniform1i(mainProg_.uShadow, 0);
        bindMesh(vao, vbo, es3_, false, false);
        glDrawArrays(GL_TRIANGLES, 0, static_cast<GLsizei>(count));
    };
    drawMesh(staticVao_, staticVbo_, staticCount_, 0.0f, shadowOn);
    drawMesh(dynamicVao_, dynamicVbo_, dynamicBuilder_.vertexCount(), 0.0f,
             shadowOn);
    drawMesh(emissiveVao_, emissiveVbo_, emissiveBuilder_.vertexCount(), 1.0f,
             false);
    unbindMesh(es3_);
    // 渲染自检：前几帧查 GL 错误与几何非空，异常记 lastError_
    // 供宿主显示，不等用户截图报白屏。
    if (framesDrawn_ <= 3) {
        GLenum glErr = glGetError();
        if (glErr != GL_NO_ERROR && lastError_.empty()) {
            char buf[96];
            std::snprintf(buf, sizeof(buf), "glGetError 0x%x on frame %d",
                          static_cast<unsigned>(glErr), framesDrawn_);
            lastError_ = buf;
            std::fprintf(stderr, "[PeachFarm] %s\n", lastError_.c_str());
        }
        if (staticCount_ == 0 && lastError_.empty()) {
            lastError_ = "static scene geometry is empty";
            std::fprintf(stderr, "[PeachFarm] %s\n", lastError_.c_str());
        }
    }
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
// 渲染诊断（fix53）：返回长度语义同 pf_save_json；空串=无异常。
// 内容含降级说明（ES2 回退在用）或着色器/GL 错误原文。
int pf_gl_last_error(PfGame* game, char* buf, int cap) {
    if (!game || !buf || cap <= 0) return 0;
    const std::string& text = game->renderer.lastError();
    int needed = static_cast<int>(text.size());
    if (needed >= cap) return needed;
    std::memcpy(buf, text.c_str(), text.size() + 1);
    return needed;
}
int pf_gl_frames_drawn(PfGame* game) {
    return game ? game->renderer.framesDrawn() : 0;
}

}  // extern "C"
