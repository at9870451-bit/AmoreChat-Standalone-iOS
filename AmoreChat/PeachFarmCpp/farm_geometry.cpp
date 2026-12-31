// 程序化建模：由 fix36 PeachFarmRenderer.kt 的场景构建等价移植到 C++。
#include "farm_geometry.h"

#include <algorithm>
#include <cmath>

namespace peachfarm {
namespace {
constexpr float kPi = 3.14159265f;
float clampf(float v, float lo, float hi) { return std::max(lo, std::min(hi, v)); }
}  // namespace

Mat4 Mat4::identity() {
    Mat4 r{};
    for (int i = 0; i < 16; i++) r.m[i] = (i % 5 == 0) ? 1.0f : 0.0f;
    return r;
}
static Mat4 multiply(const Mat4& a, const Mat4& b) {  // a * b（列主序）
    Mat4 r{};
    for (int col = 0; col < 4; col++)
        for (int row = 0; row < 4; row++) {
            float sum = 0;
            for (int k = 0; k < 4; k++) sum += a.m[k * 4 + row] * b.m[col * 4 + k];
            r.m[col * 4 + row] = sum;
        }
    return r;
}
void Mat4::translate(float x, float y, float z) {
    Mat4 t = identity();
    t.m[12] = x; t.m[13] = y; t.m[14] = z;
    *this = multiply(*this, t);
}
void Mat4::rotateDeg(float deg, float ax, float ay, float az) {
    float len = std::sqrt(ax * ax + ay * ay + az * az);
    if (len < 1e-6f) return;
    ax /= len; ay /= len; az /= len;
    float rad = deg * kPi / 180.0f;
    float c = std::cos(rad), s = std::sin(rad), ic = 1.0f - c;
    Mat4 r = identity();
    r.m[0] = ic * ax * ax + c;
    r.m[1] = ic * ax * ay + s * az;
    r.m[2] = ic * ax * az - s * ay;
    r.m[4] = ic * ax * ay - s * az;
    r.m[5] = ic * ay * ay + c;
    r.m[6] = ic * ay * az + s * ax;
    r.m[8] = ic * ax * az + s * ay;
    r.m[9] = ic * ay * az - s * ax;
    r.m[10] = ic * az * az + c;
    *this = multiply(*this, r);
}

void MeshBuilder::vertex(float x, float y, float z, float nx, float ny, float nz,
                         Color c, float alpha) {
    float px = x, py = y, pz = z, qx = nx, qy = ny, qz = nz;
    if (transform) {
        const float* m = transform->m;
        px = m[0] * x + m[4] * y + m[8] * z + m[12];
        py = m[1] * x + m[5] * y + m[9] * z + m[13];
        pz = m[2] * x + m[6] * y + m[10] * z + m[14];
        qx = m[0] * nx + m[4] * ny + m[8] * nz;
        qy = m[1] * nx + m[5] * ny + m[9] * nz;
        qz = m[2] * nx + m[6] * ny + m[10] * nz;
        float len = std::max(std::sqrt(qx * qx + qy * qy + qz * qz), 0.0001f);
        qx /= len; qy /= len; qz /= len;
    }
    data.insert(data.end(), {px, py, pz, qx, qy, qz, c.r, c.g, c.b, alpha});
}
void MeshBuilder::quad(float ax, float ay, float az, float bx, float by, float bz,
                       float cx, float cy, float cz, float dx, float dy, float dz,
                       float nx, float ny, float nz, Color c, float alpha) {
    vertex(ax, ay, az, nx, ny, nz, c, alpha);
    vertex(bx, by, bz, nx, ny, nz, c, alpha);
    vertex(cx, cy, cz, nx, ny, nz, c, alpha);
    vertex(ax, ay, az, nx, ny, nz, c, alpha);
    vertex(cx, cy, cz, nx, ny, nz, c, alpha);
    vertex(dx, dy, dz, nx, ny, nz, c, alpha);
}
void MeshBuilder::box(float cx, float cy, float cz, float sx, float sy, float sz,
                      Color c, float rotY, float alpha) {
    float hx = sx / 2, hy = sy / 2, hz = sz / 2;
    float cosR = std::cos(rotY), sinR = std::sin(rotY);
    auto px = [&](float lx, float lz) { return cx + lx * cosR + lz * sinR; };
    auto pz = [&](float lx, float lz) { return cz - lx * sinR + lz * cosR; };
    const float faces[6][15] = {
        {0, 1, 0, -hx, hy, -hz, hx, hy, -hz, hx, hy, hz, -hx, hy, hz},
        {0, -1, 0, -hx, -hy, hz, hx, -hy, hz, hx, -hy, -hz, -hx, -hy, -hz},
        {0, 0, 1, -hx, -hy, hz, hx, -hy, hz, hx, hy, hz, -hx, hy, hz},
        {0, 0, -1, hx, -hy, -hz, -hx, -hy, -hz, -hx, hy, -hz, hx, hy, -hz},
        {1, 0, 0, hx, -hy, hz, hx, -hy, -hz, hx, hy, -hz, hx, hy, hz},
        {-1, 0, 0, -hx, -hy, -hz, -hx, -hy, hz, -hx, hy, hz, -hx, hy, -hz},
    };
    for (auto& f : faces) {
        float nx = f[0] * cosR + f[2] * sinR;
        float nz = -f[0] * sinR + f[2] * cosR;
        quad(px(f[3], f[5]), cy + f[4], pz(f[3], f[5]),
             px(f[6], f[8]), cy + f[7], pz(f[6], f[8]),
             px(f[9], f[11]), cy + f[10], pz(f[9], f[11]),
             px(f[12], f[14]), cy + f[13], pz(f[12], f[14]),
             nx, f[1], nz, c, alpha);
    }
}
void MeshBuilder::ground(float cx, float y, float cz, float sx, float sz, Color c) {
    float hx = sx / 2, hz = sz / 2;
    quad(cx - hx, y, cz - hz, cx + hx, y, cz - hz, cx + hx, y, cz + hz,
         cx - hx, y, cz + hz, 0, 1, 0, c);
}
void MeshBuilder::cylinder(float cx, float cy, float cz, float radius, float height,
                           Color c, int segments, float radiusTop) {
    if (radiusTop < 0) radiusTop = radius;
    float y0 = cy - height / 2, y1 = cy + height / 2;
    for (int i = 0; i < segments; i++) {
        float a0 = i * 6.28318f / segments, a1 = (i + 1) * 6.28318f / segments;
        float x0 = cx + std::sin(a0) * radius, z0 = cz + std::cos(a0) * radius;
        float x1 = cx + std::sin(a1) * radius, z1 = cz + std::cos(a1) * radius;
        float tx0 = cx + std::sin(a0) * radiusTop, tz0 = cz + std::cos(a0) * radiusTop;
        float tx1 = cx + std::sin(a1) * radiusTop, tz1 = cz + std::cos(a1) * radiusTop;
        float nx = std::sin((a0 + a1) / 2), nz = std::cos((a0 + a1) / 2);
        quad(x0, y0, z0, x1, y0, z1, tx1, y1, tz1, tx0, y1, tz0, nx, 0, nz, c);
        vertex(cx, y1, cz, 0, 1, 0, c);
        vertex(tx0, y1, tz0, 0, 1, 0, c);
        vertex(tx1, y1, tz1, 0, 1, 0, c);
    }
}
void MeshBuilder::cone(float cx, float cy, float cz, float radius, float height,
                       Color c, int segments) {
    float y0 = cy - height / 2, y1 = cy + height / 2;
    for (int i = 0; i < segments; i++) {
        float a0 = i * 6.28318f / segments, a1 = (i + 1) * 6.28318f / segments;
        float x0 = cx + std::sin(a0) * radius, z0 = cz + std::cos(a0) * radius;
        float x1 = cx + std::sin(a1) * radius, z1 = cz + std::cos(a1) * radius;
        float nx = std::sin((a0 + a1) / 2), nz = std::cos((a0 + a1) / 2);
        vertex(x0, y0, z0, nx, 0.45f, nz, c);
        vertex(x1, y0, z1, nx, 0.45f, nz, c);
        vertex(cx, y1, cz, nx, 0.45f, nz, c);
    }
}
void MeshBuilder::sphere(float cx, float cy, float cz, float rx, float ry, float rz,
                         Color c, int segments, int rings) {
    for (int ring = 0; ring < rings; ring++) {
        float v0 = ring * kPi / rings, v1 = (ring + 1) * kPi / rings;
        for (int i = 0; i < segments; i++) {
            float a0 = i * 6.28318f / segments, a1 = (i + 1) * 6.28318f / segments;
            auto point = [&](float a, float v, float out[6]) {
                float sv = std::sin(v);
                out[0] = cx + std::sin(a) * sv * rx;
                out[1] = cy + std::cos(v) * ry;
                out[2] = cz + std::cos(a) * sv * rz;
                out[3] = std::sin(a) * sv;
                out[4] = std::cos(v);
                out[5] = std::cos(a) * sv;
            };
            float p00[6], p10[6], p11[6], p01[6];
            point(a0, v0, p00); point(a1, v0, p10);
            point(a1, v1, p11); point(a0, v1, p01);
            quad(p00[0], p00[1], p00[2], p10[0], p10[1], p10[2],
                 p11[0], p11[1], p11[2], p01[0], p01[1], p01[2],
                 p00[3], p00[4], p00[5], c);
        }
    }
}
void MeshBuilder::roofZ(float cx, float cy, float cz, float width, float depth,
                        float height, Color c) {
    float hx = width / 2, hz = depth / 2, top = cy + height;
    float slope = std::sqrt(hx * hx + height * height);
    float nx = height / slope, ny = hx / slope;
    quad(cx - hx, cy, cz - hz, cx, top, cz - hz, cx, top, cz + hz,
         cx - hx, cy, cz + hz, -nx, ny, 0, c);
    quad(cx + hx, cy, cz + hz, cx, top, cz + hz, cx, top, cz - hz,
         cx + hx, cy, cz - hz, nx, ny, 0, c);
    vertex(cx - hx, cy, cz - hz, 0, 0, -1, c);
    vertex(cx + hx, cy, cz - hz, 0, 0, -1, c);
    vertex(cx, top, cz - hz, 0, 0, -1, c);
    vertex(cx + hx, cy, cz + hz, 0, 0, 1, c);
    vertex(cx - hx, cy, cz + hz, 0, 0, 1, c);
    vertex(cx, top, cz + hz, 0, 0, 1, c);
}

namespace {
void tree(MeshBuilder& b, float x, float z, float scale, bool peach) {
    b.cylinder(x, 1.1f * scale, z, 0.22f * scale, 2.2f * scale, rgb(0x7A5230), 8);
    Color leaf = rgb(peach ? 0x5FA85C : 0x4E9455);
    b.sphere(x, 3.1f * scale, z, 1.5f * scale, 1.35f * scale, 1.5f * scale, leaf, 10, 7);
    b.sphere(x + 0.9f * scale, 2.5f * scale, z + 0.4f * scale,
             1.0f * scale, 0.9f * scale, 1.0f * scale, leaf, 9, 6);
    if (peach) {
        Color fruit = rgb(0xFFB3C8);
        const float offsets[5][3] = {{1.2f, 2.8f, 0.6f}, {-1.1f, 3.2f, -0.5f},
                                     {0.4f, 3.9f, 1.0f}, {-0.6f, 2.4f, 1.2f},
                                     {1.5f, 2.2f, -0.8f}};
        for (auto& o : offsets)
            b.sphere(x + o[0] * scale, o[1] * scale, z + o[2] * scale,
                     0.17f * scale, 0.17f * scale, 0.17f * scale, fruit, 7, 5);
    }
}

void stall(MeshBuilder& b, float x, float z, uint32_t awningHex) {
    Color wood = rgb(0xA87A4E);
    b.box(x, 0.8f, z, 2.2f, 1.1f, 1.4f, wood);
    for (float dx : {-1.0f, 1.0f})
        for (float dz : {-0.6f, 0.6f})
            b.cylinder(x + dx, 1.7f, z + dz, 0.07f, 2.2f, wood, 6);
    b.box(x, 2.85f, z, 2.7f, 0.14f, 1.9f, rgb(awningHex));
    b.box(x, 2.93f, z, 2.7f, 0.1f, 0.5f, rgb(0xFFFFFF));
    const uint32_t goods[3] = {0xFF8FB8, 0xFFD166, 0xE85A5A};
    for (int i = 0; i < 3; i++)
        b.sphere(x - 0.7f + i * 0.7f, 1.55f, z, 0.28f, 0.24f, 0.28f,
                 rgb(goods[i]), 8, 6);
}

// 家具：只有床/沙发/衣柜/电视四件
void buildFurnitureStatic(MeshBuilder& b) {
    using namespace layout;
    b.box(kBedX, 0.35f, kBedZ, 2.3f, 0.5f, 1.7f, rgb(0xA87A4E));
    b.box(kBedX, 0.68f, kBedZ, 2.2f, 0.28f, 1.6f, rgb(0xFFFFFF));
    b.box(kBedX + 0.35f, 0.86f, kBedZ, 1.5f, 0.16f, 1.62f, rgb(0xFFB3C8));
    b.box(kBedX - 0.85f, 0.88f, kBedZ, 0.55f, 0.2f, 1.0f, rgb(0xFFF6FA));
    b.box(kBedX - 1.18f, 0.95f, kBedZ, 0.16f, 1.5f, 1.7f, rgb(0x8A6242));
    Color sofa = rgb(0xF49AC1);
    b.box(kSofaX, 0.45f, kSofaZ, 2.9f, 0.65f, 1.15f, sofa);
    b.box(kSofaX, 1.05f, kSofaZ - 0.48f, 2.9f, 1.1f, 0.3f, sofa);
    b.box(kSofaX - 1.42f, 0.8f, kSofaZ, 0.34f, 0.95f, 1.15f, sofa);
    b.box(kSofaX + 1.42f, 0.8f, kSofaZ, 0.34f, 0.95f, 1.15f, sofa);
    b.box(kSofaX - 0.68f, 0.82f, kSofaZ + 0.05f, 1.25f, 0.18f, 0.95f, rgb(0xFFC4DA));
    b.box(kSofaX + 0.68f, 0.82f, kSofaZ + 0.05f, 1.25f, 0.18f, 0.95f, rgb(0xFFC4DA));
    b.box(kWardrobeX - 0.42f, 1.25f, kWardrobeZ, 0.5f, 2.5f, 2.3f, rgb(0xB08954));
    const uint32_t clothes[4] = {0xFF8FB8, 0x7EC8E8, 0xFFD166, 0xC39BD3};
    for (int i = 0; i < 4; i++)
        b.box(kWardrobeX - 0.1f, 1.55f, kWardrobeZ - 0.8f + i * 0.52f,
              0.34f, 1.3f, 0.36f, rgb(clothes[i]));
    b.box(kWardrobeX, 2.58f, kWardrobeZ, 1.3f, 0.16f, 2.4f, rgb(0x8A6242));
    b.box(kTvX, 0.35f, kTvZ, 2.5f, 0.7f, 0.75f, rgb(0xA87A4E));
    b.box(kTvX, 1.45f, kTvZ, 2.3f, 1.35f, 0.16f, rgb(0x2E2E38));
    b.cylinder(kTvX - 0.5f, 2.45f, kTvZ, 0.03f, 0.8f, rgb(0x888894), 5);
    b.cylinder(kTvX + 0.5f, 2.45f, kTvZ, 0.03f, 0.8f, rgb(0x888894), 5);
}

void buildHouse(MeshBuilder& b) {
    using namespace layout;
    float cx = (kHouseMinX + kHouseMaxX) / 2, cz = (kHouseMinZ + kHouseMaxZ) / 2;
    float wallH = 3.4f;
    Color wall = rgb(0xFFF1E0), trim = rgb(0xF2A7C3);
    b.box(cx, 0.09f, cz, kHouseMaxX - kHouseMinX, 0.18f, kHouseMaxZ - kHouseMinZ,
          rgb(0xC89A68));
    b.ground(cx, 0.2f, cz, 5.5f, 4.0f, rgb(0xF7C8D8));
    // 四墙（不透明真室内；东墙留门洞）
    b.box(kHouseMinX, wallH / 2, cz, 0.5f, wallH, kHouseMaxZ - kHouseMinZ, wall);
    b.box(cx, wallH / 2, kHouseMinZ, kHouseMaxX - kHouseMinX, wallH, 0.5f, wall);
    b.box(cx, wallH / 2, kHouseMaxZ, kHouseMaxX - kHouseMinX, wallH, 0.5f, wall);
    b.box(kHouseMaxX, wallH / 2, (kHouseMinZ - 15.4f) / 2, 0.5f, wallH,
          -15.4f - kHouseMinZ, wall);
    b.box(kHouseMaxX, wallH / 2, (-13.6f + kHouseMaxZ) / 2, 0.5f, wallH,
          kHouseMaxZ + 13.6f, wall);
    b.box(kHouseMaxX, 3.05f, kDoorZ, 0.5f, 0.7f, 1.8f, wall);  // 门楣
    Color inner = rgb(0xFFE4EC);
    b.box(kHouseMinX + 0.28f, wallH / 2, cz, 0.06f, wallH,
          kHouseMaxZ - kHouseMinZ - 0.5f, inner);
    b.box(cx, wallH / 2, kHouseMinZ + 0.28f, kHouseMaxX - kHouseMinX - 0.5f,
          wallH, 0.06f, inner);
    b.box(cx, wallH / 2, kHouseMaxZ - 0.28f, kHouseMaxX - kHouseMinX - 0.5f,
          wallH, 0.06f, inner);
    // 天花板（第一人称在屋内抬头是真天花板）
    b.box(cx, wallH + 0.06f, cz, kHouseMaxX - kHouseMinX, 0.12f,
          kHouseMaxZ - kHouseMinZ, rgb(0xFFF8F0));
    b.box(kHouseMaxX + 0.28f, 1.35f, kDoorZ - 1.0f, 0.12f, 2.7f, 0.24f, trim);
    b.box(kHouseMaxX + 0.28f, 1.35f, kDoorZ + 1.0f, 0.12f, 2.7f, 0.24f, trim);
    b.box(kHouseMaxX + 0.28f, 2.82f, kDoorZ, 0.12f, 0.24f, 2.24f, trim);
    for (float wz : {-17.5f, -11.8f})
        b.box(kHouseMaxX + 0.27f, 1.9f, wz, 0.1f, 1.5f, 1.5f, trim);
    b.box(cx - 2.0f, 1.9f, kHouseMaxZ + 0.27f, 1.5f, 1.5f, 0.1f, trim);
    buildFurnitureStatic(b);
}

void buildBarn(MeshBuilder& b) {
    float x = layout::kBarnX, z = layout::kBarnZ;
    b.box(x, 2.0f, z, 8.0f, 4.0f, 6.8f, rgb(0xC85A5A));
    b.roofZ(x, 4.0f, z, 8.8f, 7.6f, 2.4f, rgb(0x8A4A4A));
    b.box(x - 4.05f, 1.7f, z, 0.16f, 3.4f, 3.2f, rgb(0xA84A4A));
    b.box(x - 4.16f, 1.7f, z, 0.08f, 0.3f, 3.4f, rgb(0xFFF1E0));
    b.box(x - 4.16f, 3.2f, z, 0.08f, 0.3f, 3.4f, rgb(0xFFF1E0));
    b.box(x - 4.16f, 1.7f, z - 1.55f, 0.08f, 3.4f, 0.3f, rgb(0xFFF1E0));
    b.box(x - 4.16f, 1.7f, z + 1.55f, 0.08f, 3.4f, 0.3f, rgb(0xFFF1E0));
    b.box(x, 4.9f, z - 3.85f, 1.4f, 1.4f, 0.14f, rgb(0xFFF1E0));
    b.cylinder(x - 5.4f, 0.6f, z + 2.6f, 0.8f, 1.2f, rgb(0xE8C86A), 10);
    b.cylinder(x - 5.4f, 0.6f, z + 4.4f, 0.8f, 1.2f, rgb(0xE8C86A), 10);
}

void buildGreenhouse(MeshBuilder& b) {
    float x = layout::kGreenhouseX, z = layout::kGreenhouseZ;
    b.box(x, 0.25f, z, 6.8f, 0.5f, 5.6f, rgb(0xB8B0A4));
    for (int i = 0; i < 4; i++)
        for (int j = 0; j < 3; j++) {
            float px = x - 2.4f + i * 1.6f, pz = z - 1.6f + j * 1.6f;
            b.cylinder(px, 0.75f, pz, 0.32f, 0.5f, rgb(0xC87A5A), 8);
            b.sphere(px, 1.45f, pz, 0.55f, 0.6f, 0.55f, rgb(0x5FA85C), 8, 6);
            b.sphere(px + 0.3f, 1.8f, pz + 0.2f, 0.16f, 0.16f, 0.16f,
                     rgb(0xFF8FB8), 6, 5);
        }
    Color frame = rgb(0xE8F4F2);
    for (float dx : {-3.4f, 3.4f})
        for (float dz : {-2.8f, 2.8f})
            b.box(x + dx, 1.9f, z + dz, 0.18f, 3.3f, 0.18f, frame);
    b.box(x, 3.55f, z - 2.8f, 7.0f, 0.18f, 0.18f, frame);
    b.box(x, 3.55f, z + 2.8f, 7.0f, 0.18f, 0.18f, frame);
    Color glass = rgb(0xBFE8F2);
    b.box(x, 2.0f, z - 2.8f, 6.8f, 3.1f, 0.08f, glass, 0, 0.32f);
    b.box(x, 2.0f, z + 2.8f, 6.8f, 3.1f, 0.08f, glass, 0, 0.32f);
    b.box(x - 3.4f, 2.0f, z, 0.08f, 3.1f, 5.6f, glass, 0, 0.32f);
    b.box(x + 3.4f, 2.0f, z, 0.08f, 3.1f, 5.6f, glass, 0, 0.32f);
    b.roofZ(x, 3.6f, z, 7.2f, 6.0f, 1.6f, glass);
}

Color outfitColor(int outfit) {
    const uint32_t colors[5] = {0xFF8FB8, 0x7EC8E8, 0xFFD166, 0xA8E8A0, 0xC39BD3};
    return rgb(colors[((outfit % 5) + 5) % 5]);
}

// 低多边形角色动画：腿/臂摆动、坐/睡/干活姿态、说话头部轻点（C++ 内）。
void buildCharacter(MeshBuilder& b, float x, float z, float heading,
                    Color clothes, Color skin, Color hair, float walkPhase,
                    TaPose pose, bool speaking, float elapsed) {
    Mat4 m = Mat4::identity();
    if (pose == TaPose::Sleep) {
        m.translate(x, 0.95f, z);
        m.rotateDeg(heading * 57.2958f, 0, 1, 0);
        m.rotateDeg(-82.0f, 1, 0, 0);
    } else if (pose == TaPose::Sit) {
        m.translate(x, 0.32f, z);
        m.rotateDeg(heading * 57.2958f, 0, 1, 0);
    } else if (pose == TaPose::Farm) {
        m.translate(x, 0, z);
        m.rotateDeg(heading * 57.2958f, 0, 1, 0);
        m.translate(0, 0.95f, 0);
        m.rotateDeg(34.0f + std::sin(walkPhase) * 9.0f, 1, 0, 0);
        m.translate(0, -0.95f, 0);
    } else {
        float bob = walkPhase != 0 ? std::abs(std::sin(walkPhase)) * 0.07f : 0;
        m.translate(x, bob, z);
        m.rotateDeg(heading * 57.2958f, 0, 1, 0);
    }
    b.transform = &m;
    float swing = walkPhase != 0 ? std::sin(walkPhase) * 0.34f : 0;
    Color pants = rgb(0x5A6A8A);
    if (pose == TaPose::Sit) {
        b.box(-0.16f, 0.62f, 0.28f, 0.24f, 0.24f, 0.62f, pants);
        b.box(0.16f, 0.62f, 0.28f, 0.24f, 0.24f, 0.62f, pants);
        b.box(-0.16f, 0.28f, 0.56f, 0.22f, 0.55f, 0.22f, pants);
        b.box(0.16f, 0.28f, 0.56f, 0.22f, 0.55f, 0.22f, pants);
    } else {
        b.box(-0.16f, 0.42f, swing, 0.24f, 0.84f, 0.26f, pants);
        b.box(0.16f, 0.42f, -swing, 0.24f, 0.84f, 0.26f, pants);
        b.box(-0.16f, 0.05f, swing + 0.06f, 0.26f, 0.12f, 0.38f, rgb(0xFFFFFF));
        b.box(0.16f, 0.05f, -swing + 0.06f, 0.26f, 0.12f, 0.38f, rgb(0xFFFFFF));
    }
    b.cylinder(0, 1.02f, 0, 0.42f, 0.55f, clothes, 10, 0.3f);
    b.box(0, 1.42f, 0, 0.62f, 0.5f, 0.4f, clothes);
    float armSwing = pose == TaPose::Farm ? 0.55f : -swing * 0.8f;
    b.box(-0.42f, 1.28f, armSwing, 0.19f, 0.68f, 0.21f, clothes);
    b.box(0.42f, 1.28f, -armSwing, 0.19f, 0.68f, 0.21f, clothes);
    b.sphere(-0.42f, 0.92f, armSwing, 0.11f, 0.11f, 0.11f, skin, 7, 5);
    b.sphere(0.42f, 0.92f, -armSwing, 0.11f, 0.11f, 0.11f, skin, 7, 5);
    float headBob = speaking ? std::sin(elapsed * 9.0f) * 0.035f : 0;
    b.sphere(0, 1.98f + headBob, 0, 0.34f, 0.37f, 0.34f, skin, 11, 8);
    b.sphere(0, 2.1f + headBob, -0.06f, 0.37f, 0.34f, 0.37f, hair, 11, 8);
    b.box(0, 1.78f + headBob, -0.3f, 0.6f, 0.62f, 0.18f, hair);
    b.sphere(-0.13f, 2.0f + headBob, 0.31f, 0.045f, 0.06f, 0.03f, rgb(0x2A2A2A), 6, 5);
    b.sphere(0.13f, 2.0f + headBob, 0.31f, 0.045f, 0.06f, 0.03f, rgb(0x2A2A2A), 6, 5);
    b.sphere(-0.22f, 1.9f + headBob, 0.28f, 0.07f, 0.05f, 0.03f, rgb(0xFFB3C8), 6, 5);
    b.sphere(0.22f, 1.9f + headBob, 0.28f, 0.07f, 0.05f, 0.03f, rgb(0xFFB3C8), 6, 5);
    if (speaking)
        b.sphere(0, 1.86f + headBob, 0.33f, 0.06f,
                 0.04f + std::abs(std::sin(elapsed * 11.0f)) * 0.045f, 0.03f,
                 rgb(0xC85A6A), 6, 5);
    b.transform = nullptr;
}

void buildAnimal(MeshBuilder& b, const Animal& animal, float elapsed) {
    Mat4 m = Mat4::identity();
    m.translate(animal.x, 0, animal.z);
    m.rotateDeg(animal.heading * 57.2958f, 0, 1, 0);
    b.transform = &m;
    float legSwing = animal.moving ? std::sin(animal.walkPhase) * 0.16f : 0;
    switch (animal.kind) {
        case AnimalKind::Chicken: {
            Color white = rgb(0xFFFFFF);
            b.sphere(0, 0.42f, 0, 0.3f, 0.28f, 0.38f, white, 9, 7);
            b.sphere(0, 0.72f, 0.34f, 0.19f, 0.19f, 0.19f, white, 8, 6);
            b.cone(0, 0.68f, 0.56f, 0.09f, 0.2f, rgb(0xFFA53A), 6);
            b.box(0, 0.94f, 0.32f, 0.1f, 0.14f, 0.24f, rgb(0xE85A5A));
            b.cone(0, 0.58f, -0.42f, 0.2f, 0.4f, white, 7);
            b.box(-0.12f, 0.12f, legSwing, 0.07f, 0.26f, 0.07f, rgb(0xFFA53A));
            b.box(0.12f, 0.12f, -legSwing, 0.07f, 0.26f, 0.07f, rgb(0xFFA53A));
            break;
        }
        case AnimalKind::Sheep: {
            Color wool = rgb(0xF7F2E8), face = rgb(0x6A5A4E);
            b.sphere(0, 0.78f, 0, 0.58f, 0.52f, 0.72f, wool, 10, 7);
            b.sphere(-0.3f, 1.05f, 0.2f, 0.34f, 0.3f, 0.34f, wool, 8, 6);
            b.sphere(0.32f, 1.02f, -0.25f, 0.36f, 0.32f, 0.36f, wool, 8, 6);
            b.sphere(0, 0.85f, 0.82f, 0.26f, 0.28f, 0.32f, face, 8, 6);
            b.box(-0.34f, 0.95f, 0.78f, 0.22f, 0.1f, 0.14f, face);
            b.box(0.34f, 0.95f, 0.78f, 0.22f, 0.1f, 0.14f, face);
            for (float lx : {-0.3f, 0.3f}) {
                b.box(lx, 0.28f, 0.42f + legSwing, 0.16f, 0.56f, 0.16f, face);
                b.box(lx, 0.28f, -0.42f - legSwing, 0.16f, 0.56f, 0.16f, face);
            }
            break;
        }
        case AnimalKind::Cow: {
            Color white = rgb(0xFFFFFF), patch = rgb(0x4A4038);
            b.sphere(0, 0.95f, 0, 0.62f, 0.58f, 0.95f, white, 10, 7);
            b.sphere(0.45f, 1.15f, 0.25f, 0.34f, 0.3f, 0.4f, patch, 8, 6);
            b.sphere(-0.48f, 0.85f, -0.4f, 0.3f, 0.34f, 0.36f, patch, 8, 6);
            b.sphere(0, 1.15f, 1.12f, 0.36f, 0.38f, 0.42f, white, 9, 7);
            b.box(0, 0.95f, 1.48f, 0.5f, 0.34f, 0.24f, rgb(0xF2B8C6));
            b.box(-0.5f, 1.32f, 1.05f, 0.3f, 0.1f, 0.16f, white);
            b.box(0.5f, 1.32f, 1.05f, 0.3f, 0.1f, 0.16f, white);
            b.cone(-0.3f, 1.62f, 1.05f, 0.08f, 0.3f, rgb(0xE8DCC8), 6);
            b.cone(0.3f, 1.62f, 1.05f, 0.08f, 0.3f, rgb(0xE8DCC8), 6);
            b.sphere(0, 0.52f, -0.55f, 0.3f, 0.24f, 0.34f, rgb(0xF2B8C6), 8, 6);
            for (float lx : {-0.36f, 0.36f}) {
                b.box(lx, 0.36f, 0.58f + legSwing, 0.2f, 0.72f, 0.2f, white);
                b.box(lx, 0.36f, -0.58f - legSwing, 0.2f, 0.72f, 0.2f, white);
            }
            b.cylinder(0, 0.85f, -1.02f, 0.06f, 0.85f, white, 6);
            break;
        }
        case AnimalKind::Dog: {
            Color fur = rgb(0xD8A86A);
            b.sphere(0, 0.52f, 0, 0.34f, 0.32f, 0.52f, fur, 9, 7);
            b.sphere(0, 0.78f, 0.55f, 0.27f, 0.26f, 0.28f, fur, 9, 7);
            b.box(0, 0.66f, 0.84f, 0.26f, 0.2f, 0.26f, rgb(0xFFF1E0));
            b.box(-0.24f, 0.92f, 0.48f, 0.14f, 0.34f, 0.2f, rgb(0xB08954));
            b.box(0.24f, 0.92f, 0.48f, 0.14f, 0.34f, 0.2f, rgb(0xB08954));
            float wag = std::sin(elapsed * 7.0f) * 0.18f;
            b.cylinder(wag, 0.72f, -0.6f, 0.07f, 0.55f, fur, 6);
            for (float lx : {-0.2f, 0.2f}) {
                b.box(lx, 0.22f, 0.34f + legSwing, 0.15f, 0.44f, 0.15f, fur);
                b.box(lx, 0.22f, -0.34f - legSwing, 0.15f, 0.44f, 0.15f, fur);
            }
            b.box(0, 0.66f, 0.42f, 0.44f, 0.12f, 0.44f, rgb(0xE85A7A));
            break;
        }
        case AnimalKind::Cat: {
            Color fur = rgb(0xF2E8DC);
            b.sphere(0, 0.42f, 0, 0.28f, 0.26f, 0.44f, fur, 9, 7);
            b.sphere(0, 0.66f, 0.46f, 0.24f, 0.23f, 0.24f, fur, 9, 7);
            b.cone(-0.15f, 0.92f, 0.42f, 0.1f, 0.22f, fur, 5);
            b.cone(0.15f, 0.92f, 0.42f, 0.1f, 0.22f, fur, 5);
            b.sphere(0.2f, 0.58f, -0.1f, 0.18f, 0.16f, 0.24f, rgb(0xF2B8C6), 7, 5);
            float tailWave = std::sin(elapsed * 3.0f) * 0.14f;
            b.cylinder(tailWave, 0.68f, -0.52f, 0.055f, 0.65f, fur, 6);
            for (float lx : {-0.16f, 0.16f}) {
                b.box(lx, 0.18f, 0.28f + legSwing, 0.12f, 0.36f, 0.12f, fur);
                b.box(lx, 0.18f, -0.28f - legSwing, 0.12f, 0.36f, 0.12f, fur);
            }
            break;
        }
    }
    b.transform = nullptr;
}

void buildCrop(MeshBuilder& b, const Plot& plot, float elapsed) {
    if (plot.kind < 0 || plot.stage == 0) return;
    CropKind kind = static_cast<CropKind>(plot.kind);
    float growT = plot.stage == 1 ? 0.16f
                  : plot.stage == 3 ? 1.0f
                  : 0.25f + 0.7f * clampf(plot.progress / cropInfo(kind).growSeconds, 0, 1);
    bool dry = plot.stage == 1;
    Color leafColor = dry ? rgb(0x9AB87A) : rgb(0x4E9455);
    switch (kind) {
        case CropKind::Grape: {
            float vineH = 0.4f + growT * 1.9f;
            b.cylinder(plot.x, vineH / 2 + 0.3f, plot.z, 0.11f, vineH,
                       rgb(0x6A4A30), 7);
            if (growT > 0.45f) {
                float canopy = 1.35f * growT;
                b.sphere(plot.x, 2.42f, plot.z, canopy, 0.34f, canopy, leafColor, 10, 6);
                b.sphere(plot.x - 0.8f, 2.3f, plot.z + 0.5f, 0.7f, 0.28f, 0.7f,
                         leafColor, 8, 5);
                b.sphere(plot.x + 0.8f, 2.3f, plot.z - 0.5f, 0.7f, 0.28f, 0.7f,
                         leafColor, 8, 5);
            }
            if (plot.stage == 3) {
                Color grape = rgb(0x7A4AA8);
                const float spots[5][2] = {{-0.9f, -0.7f}, {0.7f, -0.9f},
                                           {-0.4f, 0.9f}, {1.0f, 0.6f}, {0, 0}};
                for (auto& s : spots) {
                    b.sphere(plot.x + s[0], 1.95f, plot.z + s[1], 0.2f, 0.3f, 0.2f,
                             grape, 7, 6);
                    b.sphere(plot.x + s[0], 1.68f, plot.z + s[1], 0.14f, 0.2f, 0.14f,
                             grape, 7, 5);
                }
            }
            break;
        }
        case CropKind::Corn:
            for (float dx : {-0.7f, 0.0f, 0.7f})
                for (float dz : {-0.7f, 0.7f}) {
                    float h = 0.5f + growT * 1.9f;
                    b.cylinder(plot.x + dx, 0.3f + h / 2, plot.z + dz, 0.07f, h,
                               leafColor, 6);
                    b.cone(plot.x + dx, 0.3f + h + 0.22f, plot.z + dz,
                           0.3f * growT + 0.1f, 0.55f, leafColor, 7);
                    if (plot.stage == 3)
                        b.sphere(plot.x + dx + 0.18f, 0.3f + h * 0.62f, plot.z + dz,
                                 0.13f, 0.3f, 0.13f, rgb(0xFFD166), 7, 6);
                }
            break;
        case CropKind::Sunflower:
            for (float dx : {-0.7f, 0.0f, 0.7f})
                for (float dz : {-0.7f, 0.7f}) {
                    float h = 0.5f + growT * 1.5f;
                    b.cylinder(plot.x + dx, 0.3f + h / 2, plot.z + dz, 0.06f, h,
                               leafColor, 6);
                    b.sphere(plot.x + dx, 0.3f + h * 0.55f, plot.z + dz + 0.22f,
                             0.26f, 0.1f, 0.18f, leafColor, 7, 5);
                    if (growT > 0.55f) {
                        float headR = 0.16f + growT * 0.24f;
                        b.cylinder(plot.x + dx, 0.38f + h, plot.z + dz, headR, 0.12f,
                                   rgb(0xFFC93A), 10);
                        b.cylinder(plot.x + dx, 0.46f + h, plot.z + dz, headR * 0.55f,
                                   0.08f, rgb(0x7A5230), 9);
                    }
                }
            break;
        case CropKind::Peach:
            tree(b, plot.x, plot.z, 0.35f + growT * 0.75f, plot.stage == 3);
            break;
        case CropKind::Strawberry:
            for (float dx : {-0.75f, 0.0f, 0.75f})
                for (float dz : {-0.75f, 0.0f, 0.75f}) {
                    float r = 0.2f + growT * 0.24f;
                    b.sphere(plot.x + dx, 0.42f, plot.z + dz, r, r * 0.72f, r,
                             leafColor, 8, 6);
                    if (plot.stage == 3) {
                        b.sphere(plot.x + dx + 0.2f, 0.5f, plot.z + dz + 0.15f,
                                 0.11f, 0.13f, 0.11f, rgb(0xE83E5A), 7, 5);
                        b.sphere(plot.x + dx - 0.18f, 0.46f, plot.z + dz - 0.12f,
                                 0.1f, 0.12f, 0.1f, rgb(0xE83E5A), 7, 5);
                    }
                }
            break;
    }
    if (dry) {  // 待浇水提示：小水滴浮在地块上
        float bob = std::sin(elapsed * 3.0f + plot.x) * 0.1f;
        b.cone(plot.x, 1.35f + bob, plot.z, 0.16f, 0.42f, rgb(0x7EC8E8), 8);
    }
}
}  // namespace

void buildStaticScene(MeshBuilder& b, const FarmGame& game) {
    using namespace layout;
    b.ground(0, 0, 0, 130, 130, rgb(0x79BE6B));
    b.ground(0, 0.01f, 0, 58, 66, rgb(0x86C975));
    Color hill = rgb(0x6FAE7E);
    b.cone(-38, 4, -42, 20, 9, hill, 12);
    b.cone(30, 5, -46, 24, 11, rgb(0x649E78), 12);
    b.cone(44, 3.5f, 18, 17, 8, hill, 12);
    b.cone(-44, 4.5f, 26, 19, 10, rgb(0x77B486), 12);

    // 中央长街：石板路 + 粉色路缘
    b.ground(0, 0.03f, 0, 4.6f, 64, rgb(0xE8DCC8));
    for (int i = -15; i <= 15; i++) {
        float z = i * 2.0f;
        b.ground(0, 0.045f, z, 4.2f, 0.14f, rgb(0xD8C8AC));
        b.box(-2.55f, 0.09f, z + 1, 0.5f, 0.18f, 1.9f, rgb(0xF2A7C3));
        b.box(2.55f, 0.09f, z + 1, 0.5f, 0.18f, 1.9f, rgb(0xF2A7C3));
    }
    b.ground(-6, 0.03f, kDoorZ, 7, 2.2f, rgb(0xE8DCC8));
    b.ground(6, 0.03f, kBarnZ, 12, 2.2f, rgb(0xE8DCC8));
    b.ground(-6.5f, 0.03f, 14.5f, 8, 2.2f, rgb(0xE8DCC8));
    b.ground(5, 0.03f, 13, 6, 2.2f, rgb(0xE8DCC8));

    // 花田：色块 + 花点（确定性伪随机）
    const uint32_t flowerColors[5] = {0xFF8FB8, 0xFFD166, 0xC39BD3, 0xFF9E7A, 0xFFFFFF};
    int32_t seed = 1234567;
    auto rnd = [&]() {
        seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
        return seed / 2147483648.0f;
    };
    const float fields[6][4] = {{-7, -24, 9, 9}, {8, -25, 11, 8}, {-7, 25, 9, 8},
                                {8, 26, 12, 7}, {-23, -14, 5, 12}, {23, 12, 5, 14}};
    for (auto& f : fields) {
        b.ground(f[0], 0.02f, f[1], f[2], f[3], rgb(0x95D184));
        for (int i = 0; i < 110; i++) {
            float fx = f[0] + (rnd() - 0.5f) * f[2];
            float fz = f[1] + (rnd() - 0.5f) * f[3];
            int ci = std::min(static_cast<int>(rnd() * 5), 4);
            b.box(fx, 0.22f, fz, 0.16f, 0.3f, 0.16f, rgb(0x4E9455));
            b.sphere(fx, 0.44f, fz, 0.15f, 0.12f, 0.15f, rgb(flowerColors[ci]), 6, 4);
        }
    }

    buildHouse(b);
    buildBarn(b);
    buildGreenhouse(b);

    // 菜畦土壤与葡萄架
    for (auto& plot : game.plots) {
        b.box(plot.x, 0.14f, plot.z, 2.7f, 0.28f, 2.7f, rgb(0x8A6242));
        b.box(plot.x, 0.3f, plot.z, 2.4f, 0.06f, 2.4f, rgb(0x6E4E33));
        if (plot.grapeOnly) {
            Color post = rgb(0x7A5230);
            for (float dx : {-1.2f, 1.2f})
                for (float dz : {-1.2f, 1.2f})
                    b.cylinder(plot.x + dx, 1.1f, plot.z + dz, 0.09f, 2.2f, post, 6);
            b.box(plot.x, 2.2f, plot.z - 1.2f, 2.7f, 0.12f, 0.12f, post);
            b.box(plot.x, 2.2f, plot.z + 1.2f, 2.7f, 0.12f, 0.12f, post);
            b.box(plot.x - 1.2f, 2.2f, plot.z, 0.12f, 0.12f, 2.7f, post);
            b.box(plot.x + 1.2f, 2.2f, plot.z, 0.12f, 0.12f, 2.7f, post);
            b.box(plot.x, 2.26f, plot.z, 2.7f, 0.08f, 0.1f, post);
        }
    }

    // 畜栏栅栏
    Color fence = rgb(0xB08954);
    auto fenceRun = [&](float x0, float z0, float x1, float z1) {
        float length = std::sqrt((x1 - x0) * (x1 - x0) + (z1 - z0) * (z1 - z0));
        int steps = std::max(static_cast<int>(length / 1.4f), 1);
        for (int i = 0; i <= steps; i++) {
            float t = static_cast<float>(i) / steps;
            b.box(x0 + (x1 - x0) * t, 0.55f, z0 + (z1 - z0) * t,
                  0.14f, 1.1f, 0.14f, fence);
        }
        float angle = std::atan2(x1 - x0, z1 - z0);
        b.box((x0 + x1) / 2, 0.85f, (z0 + z1) / 2, 0.09f, 0.14f, length, fence, angle);
        b.box((x0 + x1) / 2, 0.45f, (z0 + z1) / 2, 0.09f, 0.14f, length, fence, angle);
    };
    fenceRun(kPenMinX, kPenMinZ, kPenMaxX, kPenMinZ);
    fenceRun(kPenMinX, kPenMaxZ, kPenMaxX, kPenMaxZ);
    fenceRun(kPenMinX, kPenMinZ, kPenMinX, kPenMaxZ);
    fenceRun(kPenMaxX, kPenMinZ, kPenMaxX, 13.8f);
    fenceRun(kPenMaxX, 15.2f, kPenMaxX, kPenMaxZ);
    b.cylinder(-20, 0.5f, 10.2f, 0.65f, 1.0f, rgb(0xE8C86A), 10);
    b.box(-11.5f, 0.3f, 19, 1.8f, 0.6f, 0.8f, rgb(0x8A6242));
    b.box(-11.5f, 0.62f, 19, 1.6f, 0.08f, 0.6f, rgb(0x7EC8E8));

    tree(b, -4.6f, -8, 1.0f, true); tree(b, 4.6f, -8, 1.05f, true);
    tree(b, -4.6f, 6, 1.05f, true); tree(b, 4.6f, 6, 0.95f, true);
    tree(b, -4.6f, 20, 1.0f, true); tree(b, 4.6f, 20, 1.0f, false);
    tree(b, -22, -24, 1.3f, false); tree(b, 22, -25, 1.25f, true);
    tree(b, -23, 24, 1.2f, false); tree(b, 23, 25, 1.3f, false);
    tree(b, -6, -27, 1.15f, true); tree(b, 7, -28, 1.1f, false);

    for (float z : {-20.0f, -6.0f, 8.0f, 22.0f})
        for (float x : {-3.4f, 3.4f}) {
            b.cylinder(x, 1.6f, z, 0.09f, 3.2f, rgb(0x5A5A66), 7);
            b.box(x, 3.35f, z, 0.42f, 0.5f, 0.42f, rgb(0x3E3E48));
        }

    stall(b, 5.2f, -12, 0xFF8FB8);
    stall(b, -5.2f, 12, 0x7EC8E8);

    // 风车塔身（叶片动态转）与水井、池塘
    b.cylinder(14, 3, 24, 1.1f, 6, rgb(0xE8DCC8), 10, 0.75f);
    b.cone(14, 6.7f, 24, 1.15f, 1.5f, rgb(0xC85A6A), 10);
    b.cylinder(-6, 0.55f, 23, 0.85f, 1.1f, rgb(0xB8B0A4), 10);
    b.cylinder(-6, 1.12f, 23, 0.7f, 0.08f, rgb(0x4A7A9A), 10);
    b.box(-6.85f, 1.3f, 23, 0.14f, 1.6f, 0.14f, rgb(0x7A5230));
    b.box(-5.15f, 1.3f, 23, 0.14f, 1.6f, 0.14f, rgb(0x7A5230));
    b.roofZ(-6, 2.1f, 23, 2.2f, 1.9f, 0.7f, rgb(0xC85A6A));
    b.cylinder(19, 0.06f, 20, 3.4f, 0.12f, rgb(0x7EC8E8), 18);
    b.cylinder(19, 0.1f, 20, 2.9f, 0.1f, rgb(0x9AD8F2), 18);
}

void buildDynamicScene(MeshBuilder& b, MeshBuilder& glow, const FarmGame& game,
                       const SunState& sun, float elapsed, bool firstPerson,
                       Color taColor) {
    using namespace layout;
    b.clear();
    glow.clear();

    // 屋顶：玩家在屋内且斜45视角时隐藏屋顶看真室内；第一人称保留
    bool playerIn = insideHouse(game.playerX, game.playerZ);
    if (!playerIn || firstPerson) {
        float cx = (kHouseMinX + kHouseMaxX) / 2, cz = (kHouseMinZ + kHouseMaxZ) / 2;
        b.roofZ(cx, 3.5f, cz, 11.4f, 10.4f, 2.6f, rgb(0xE87A9A));
        b.box(cx, 6.18f, cz, 0.5f, 0.24f, 10.4f, rgb(0xC85A7A));
    }
    // 窗玻璃：白天反光蓝，夜里暖光
    Color windowColor = lerpColor(rgb(0xA8D8EA), rgb(0xFFD98A), sun.night);
    MeshBuilder& winTarget = sun.night > 0.4f ? glow : b;
    for (float wz : {-17.5f, -11.8f})
        winTarget.box(kHouseMaxX + 0.3f, 1.9f, wz, 0.08f, 1.3f, 1.3f, windowColor);
    winTarget.box(-16, 1.9f, kHouseMaxZ + 0.3f, 1.3f, 1.3f, 0.08f, windowColor);

    // 衣柜门开合
    Color doorColor = rgb(0xC89A68);
    if (game.wardrobeOpen) {
        b.box(kWardrobeX + 0.55f, 1.25f, kWardrobeZ - 1.55f, 1.15f, 2.4f, 0.1f,
              doorColor, 1.1f);
        b.box(kWardrobeX + 0.55f, 1.25f, kWardrobeZ + 1.55f, 1.15f, 2.4f, 0.1f,
              doorColor, -1.1f);
    } else {
        b.box(kWardrobeX + 0.32f, 1.25f, kWardrobeZ - 0.58f, 0.1f, 2.4f, 1.14f, doorColor);
        b.box(kWardrobeX + 0.32f, 1.25f, kWardrobeZ + 0.58f, 0.1f, 2.4f, 1.14f, doorColor);
        b.sphere(kWardrobeX + 0.42f, 1.25f, kWardrobeZ - 0.14f, 0.07f, 0.07f, 0.07f,
                 rgb(0x8A6242), 6, 5);
        b.sphere(kWardrobeX + 0.42f, 1.25f, kWardrobeZ + 0.14f, 0.07f, 0.07f, 0.07f,
                 rgb(0x8A6242), 6, 5);
    }

    // 电视屏幕
    if (game.tvOn) {
        float hue = std::fmod(elapsed * 0.7f, 1.0f);
        Color screen = rgb(hue < 0.33f ? 0x7EC8E8 : hue < 0.66f ? 0xFFB3C8 : 0xA8E8A0);
        glow.box(kTvX, 1.45f, kTvZ + 0.1f, 2.05f, 1.12f, 0.05f, screen);
        glow.box(kTvX - 0.5f, 1.2f, kTvZ + 0.14f, 0.7f, 0.5f, 0.04f, rgb(0xFFFFFF));
    } else {
        b.box(kTvX, 1.45f, kTvZ + 0.1f, 2.05f, 1.12f, 0.05f, rgb(0x3A4450));
    }

    if (sun.night > 0.25f) {
        Color lamp = lerpColor(rgb(0x8A8A96), rgb(0xFFD98A), sun.night);
        for (float z : {-20.0f, -6.0f, 8.0f, 22.0f})
            for (float x : {-3.4f, 3.4f})
                glow.box(x, 3.35f, z, 0.34f, 0.42f, 0.34f, lamp);
    }

    // 太阳/月亮与星星、云
    float sunX = sun.dir[0] * 95, sunY = sun.dir[1] * 95 + 6, sunZ = sun.dir[2] * 95;
    if (sun.night < 0.7f)
        glow.sphere(sunX, sunY, sunZ, 4.2f, 4.2f, 4.2f, rgb(0xFFE9A8), 12, 9);
    if (sun.night > 0.3f) {
        glow.sphere(-sunX * 0.8f, 52, -60, 3, 3, 3, rgb(0xF2F0E4), 12, 9);
        int32_t starSeed = 987654;
        auto nextRand = [&]() {
            starSeed = (starSeed * 1103515245 + 12345) & 0x7FFFFFFF;
            return starSeed / 2147483648.0f;
        };
        for (int i = 0; i < 90; i++) {
            float sx = (nextRand() - 0.5f) * 190;
            float sy = 34 + nextRand() * 55;
            float sz = (nextRand() - 0.5f) * 190;
            float tw = 0.55f + 0.45f * std::sin(elapsed * 2 + sx);
            glow.box(sx, sy, sz, 0.32f, 0.32f, 0.32f, Color{tw, tw, tw * 0.92f});
        }
    }
    Color cloudColor = lerpColor(rgb(0xFFFFFF), rgb(0x3A4468), sun.night);
    for (int i = 0; i < 5; i++) {
        float cloudX = std::fmod(elapsed * 0.55f + i * 37.0f, 150.0f) - 75;
        float cloudZ = -34 + i * 17.0f;
        float cloudY = 30 + (i % 3) * 4.0f;
        b.sphere(cloudX, cloudY, cloudZ, 5.5f, 1.5f, 3.2f, cloudColor, 9, 6);
        b.sphere(cloudX + 3.6f, cloudY + 0.7f, cloudZ + 0.8f, 3.8f, 1.3f, 2.6f,
                 cloudColor, 9, 6);
    }

    // 风车叶片旋转动画
    Mat4 blade = Mat4::identity();
    blade.translate(14, 5.6f, 22.75f);
    blade.rotateDeg(elapsed * 51.6f, 0, 0, 1);
    b.transform = &blade;
    for (int i = 0; i < 4; i++) {
        float a = i * 1.5708f;
        if (i % 2 == 0)
            b.box(std::sin(a) * 1.9f, std::cos(a) * 1.9f, 0, 0.65f, 3.1f, 0.1f,
                  rgb(0xFFF1E0));
        else
            b.box(std::sin(a) * 1.9f, std::cos(a) * 1.9f, 0, 3.1f, 0.65f, 0.1f,
                  rgb(0xFFF1E0));
    }
    b.transform = nullptr;
    b.sphere(14, 5.6f, 22.7f, 0.34f, 0.34f, 0.34f, rgb(0xC85A6A), 8, 6);

    for (auto& plot : game.plots) buildCrop(b, plot, elapsed);

    for (auto& animal : game.animals) {
        buildAnimal(b, animal, elapsed);
        if (animal.productReady) {
            float bob = std::sin(elapsed * 3.2f + animal.x) * 0.14f;
            glow.sphere(animal.x, 1.75f + bob, animal.z, 0.17f, 0.17f, 0.17f,
                        rgb(0xFFD166), 8, 6);
        }
    }

    // 粒子（自发光层，尺寸随剩余寿命收缩）
    for (auto& p : game.particles) {
        float t = p.maxLife > 0 ? clampf(p.life / p.maxLife, 0, 1) : 0;
        float s = p.size * (0.4f + 0.6f * t);
        glow.box(p.x, p.y, p.z, s, s, s, rgb(p.colorHex));
    }

    // 玩家（第一人称不画身体）与 TA
    if (!firstPerson) {
        buildCharacter(b, game.playerX, game.playerZ, game.playerHeading,
                       outfitColor(game.outfit), rgb(0xFFD9B8), rgb(0x5A4030),
                       game.playerMoving ? game.playerWalkPhase : 0,
                       game.playerSitting ? TaPose::Sit : TaPose::Stand,
                       false, elapsed);
    }
    buildCharacter(b, game.taX, game.taZ, game.taHeading, taColor, rgb(0xFFE0C4),
                   rgb(0x3A2A20),
                   (game.taPose == TaPose::Walk || game.taPose == TaPose::Farm)
                       ? game.taWalkPhase : 0,
                   game.taPose, game.taSpeaking, elapsed);
}

}  // namespace peachfarm
