#include "farm_render_gl.h"
#include "farm_geometry.h"
#include <cassert>
#include <cstdio>
using namespace peachfarm;
using namespace peachfarm::avenue;
int main(){
    for(int i=0;i<16;i++) {
        float yaw=i*pi/8;
        CameraInput f(yaw);
        V forward{f.forwardX,0,f.forwardZ},right{f.rightX,0,f.rightZ};
        auto up=f.motion(0,-1),side=f.motion(1,0),back=f.motion(0,1),left=f.motion(-1,0);
        assert(forward.dot({up.first,0,up.second})>.9999f);
        assert(forward.dot({back.first,0,back.second})<-.9999f);
        assert(right.dot({side.first,0,side.second})>.9999f);
        assert(right.dot({left.first,0,left.second})<-.9999f);
        for(bool fp:{false,true}) {
            auto project=[&](float dx,float dy){
                auto aim=CameraInput(yaw+dx);float pitch=(fp?-.06f:-.62f)+dy;
                V direction{aim.forwardX*cosf(pitch),sinf(pitch),aim.forwardZ*cosf(pitch)};
                V center=fp?direction:V{},eye=fp?V{}:direction*(-38);
                Mat vp=Mat::lens(2.1f,4.2f,fp)*Mat::look(eye,center);
                V target=forward*3.f;float x=0,y=0;assert(vp.project(target,x,y));
                return std::pair<float,float>(x,y);
            };
            auto ref=project(0,0);
            assert(project(.15f,0).first<ref.first && project(-.15f,0).first>ref.first);
            // With the camera looking higher a fixed world marker moves down on screen.
            assert(project(0,.12f).second>ref.second && project(0,-.12f).second<ref.second);
        }
    }
    Village farm;farm.build();size_t verts=0,tri=0;
    for(auto& mesh:farm.meshes){
        verts+=mesh.vertices.size();tri+=mesh.index.size()/3;assert(mesh.index.size()%3==0);
        assert(mesh.vertices.size()<=65535);
        for(auto index:mesh.index)assert(index<mesh.vertices.size());
        for(auto& v:mesh.vertices)for(auto x:v.xyz)assert(std::isfinite(x));
    }
    printf("camera axes 16 headings x 2 modes OK. %zu batches, %zu unique vertices, %zu triangles before instancing\n",farm.meshes.size(),verts,tri);
}
