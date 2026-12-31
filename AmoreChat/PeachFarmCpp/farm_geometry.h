// 蜜桃农场程序化建模几何（平台无关，零外部模型文件）：
// 盒/柱/锥/球/棱柱拼低多边形场景，输出交错顶点缓冲
// pos3 + normal3 + color4（含 alpha），步长 10 float，与渲染层约定一致。
#pragma once

#include <cstdint>
#include <vector>

#include "farm_core.h"

namespace peachfarm {

struct Color { float r, g, b; };
inline Color rgb(uint32_t hex) {
    return {((hex >> 16) & 0xFF) / 255.0f, ((hex >> 8) & 0xFF) / 255.0f,
            (hex & 0xFF) / 255.0f};
}
inline Color lerpColor(Color a, Color b, float t) {
    return {a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t};
}

// 列主序 4x4 矩阵（与 OpenGL/Android Matrix 一致）。
struct Mat4 {
    float m[16];
    static Mat4 identity();
    void translate(float x, float y, float z);
    void rotateDeg(float deg, float ax, float ay, float az);
};

class MeshBuilder {
  public:
    std::vector<float> data;  // 交错顶点，size()/10 = 顶点数
    const Mat4* transform = nullptr;  // 可选姿态变换（角色/风车叶片）

    void clear() { data.clear(); }
    size_t vertexCount() const { return data.size() / 10; }
    void vertex(float x, float y, float z, float nx, float ny, float nz,
                Color c, float alpha = 1.0f);
    void quad(float ax, float ay, float az, float bx, float by, float bz,
              float cx, float cy, float cz, float dx, float dy, float dz,
              float nx, float ny, float nz, Color c, float alpha = 1.0f);
    // 轴对齐/绕 Y 旋转的盒子，中心 + 全尺寸。
    void box(float cx, float cy, float cz, float sx, float sy, float sz,
             Color c, float rotY = 0.0f, float alpha = 1.0f);
    void ground(float cx, float y, float cz, float sx, float sz, Color c);
    void cylinder(float cx, float cy, float cz, float radius, float height,
                  Color c, int segments = 10, float radiusTop = -1.0f);
    void cone(float cx, float cy, float cz, float radius, float height,
              Color c, int segments = 10);
    void sphere(float cx, float cy, float cz, float rx, float ry, float rz,
                Color c, int segments = 10, int rings = 7);
    // 三角棱柱屋顶：脊沿 Z 轴，底面 y=cy，脊高 height。
    void roofZ(float cx, float cy, float cz, float width, float depth,
               float height, Color c);
};

// 静态场景：花田长街/小屋（不透明）/谷仓/花房/菜畦/葡萄架/畜栏/家具四件。
void buildStaticScene(MeshBuilder& b, const FarmGame& game);
// 动态场景：屋顶开合、门窗、电视、路灯、太阳月亮星云、风车、作物、
// 动物（鸡羊狗牛猫）、玩家与 TA。glow 为自发光层（夜灯/屏幕/星月）。
void buildDynamicScene(MeshBuilder& b, MeshBuilder& glow, const FarmGame& game,
                       const SunState& sun, float elapsed, bool firstPerson,
                       Color taColor);

}  // namespace peachfarm
