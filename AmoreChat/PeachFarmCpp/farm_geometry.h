#pragma once
#include "farm_core.h"
#include <array>
#include <cmath>
#include <algorithm>

namespace peachfarm { namespace avenue {
constexpr float pi=3.14159265358979323846f, tau=2*pi;
inline float sat(float x){return std::clamp(x,0.f,1.f);}
inline float ease(float a,float b,float x){auto t=sat((x-a)/(b-a));return t*t*(3-2*t);}
struct V {
    float x=0,y=0,z=0;
    V operator +(V a) const{return {x+a.x,y+a.y,z+a.z};}
    V operator -(V a) const{return {x-a.x,y-a.y,z-a.z};}
    V operator *(float f) const{return {x*f,y*f,z*f};}
    float dot(V a) const{return x*a.x+y*a.y+z*a.z;}
    V cross(V b) const{return {y*b.z-z*b.y,z*b.x-x*b.z,x*b.y-y*b.x};}
    float length() const{return std::sqrt(dot(*this));}
    V unit() const{float s=length();return s>1e-8f?(*this)*(1/s):V{0,1,0};}
};
inline V mix(V a,V b,float t){return a+(b-a)*t;}
inline float mix(float a,float b,float t){return a+(b-a)*t;}
// Column-major affine matrices. Stored as 12 floats; never reinterpret as mat4.
struct M34 {
    V a{1,0,0},b{0,1,0},c{0,0,1},p{};
    V dir(V q) const{return a*q.x+b*q.y+c*q.z;}
    V pt(V q) const{return p+dir(q);}
    V normal(V n)const{return (b.cross(c)*n.x+c.cross(a)*n.y+a.cross(b)*n.z).unit();}
    M34 operator*(const M34& m)const{return {dir(m.a),dir(m.b),dir(m.c),pt(m.p)};}
};
inline M34 at(float x,float y,float z){M34 a; a.p={x,y,z};return a;}
inline M34 size3(float x,float y,float z){return {{x,0,0},{0,y,0},{0,0,z},{}};}
inline M34 scale(float x){return size3(x,x,x);}
inline M34 rx(float r){float s=std::sin(r),c=std::cos(r);return {{1,0,0},{0,c,s},{0,-s,c},{}};}
inline M34 ry(float r){float s=std::sin(r),c=std::cos(r);return {{c,0,-s},{0,1,0},{s,0,c},{}};}
inline M34 rz(float r){float s=std::sin(r),c=std::cos(r);return {{c,s,0},{-s,c,0},{0,0,1},{}};}
struct Mat {
    float m[16]={1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1};
    Mat operator*(const Mat& b)const;
    static Mat look(V eye,V center);
    static Mat lens(float aspect,float half,bool fp);
    float row(int i,V p)const{return m[i]*p.x+m[i+4]*p.y+m[i+8]*p.z+m[i+12];}
    bool visible(V center,float radius)const;
    bool project(V p,float& x,float& y)const;
};
struct Vertex {float xyz[3];int8_t normal[4]; uint8_t color[4],material[4];};
struct Mesh {
    std::vector<Vertex> vertices;std::vector<uint16_t> index;
    V center{}; float radius=0;int layer=0;bool shadow=false;
    void bound();
};
struct Pose {float row[3][4];};
struct Part {std::vector<int> chunks;};
struct Shot { Mat vp;V eye;bool fp=false;int room=-1;float pan=1,clock=0;float yaw=0,pitch=0;float half=15; };
class Village {
public:
    std::vector<Mesh> meshes;
    std::vector<std::vector<Pose>> batches;
    V head;
    void build();
    void frame(FarmGame&,const Shot&,float dt,int quality);
private:
    std::vector<Part> parts;
    std::array<float,4> doors{};
    float wardrobe=0,heading[2]={.35f,-.22f},stride[2]={};
    int ao=-1,pen=-1,blob=-1;
    void add(int part,const M34& world,const Shot& shot);
};
} }
