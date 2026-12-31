#include "farm_geometry.h"
#include <iterator>
#include <limits>
#include <cstring>
#include <cassert>
namespace peachfarm { namespace avenue {
// The scene file contains construction instructions, never model buffers. A
// single parameterised solid can be used in any articulated local frame.
enum Kind {Ball,Round,Cylinder,Ring,Leaf,Lathe,Tube,Extrude,Island,Bank,Path,Pond,Glass};
struct Pigment {unsigned hex;float rough,metal,alpha,day,night;};
struct Primitive {Kind kind; int offset,count;};
struct Op {int paint,prim; M34 transform;};
struct Node {int parent,end,joint,arg,first,count,pose,npose;M34 local;};
struct Spot {float x,z,w,d,opacity,angle,y;};
struct Road {float x,z,dx,dz,width;};
} }
#include "avenue_recipes.inc"
namespace peachfarm { namespace avenue {
Mat Mat::operator*(const Mat& b)const{
    Mat c;for(int i=0;i<16;i++){int r=i%4,j=i-r; c.m[i]=m[r]*b.m[j]+m[r+4]*b.m[j+1]+m[r+8]*b.m[j+2]+m[r+12]*b.m[j+3];}return c;
}
Mat Mat::look(V eye,V center){
    auto d=(eye-center).unit(),r=V{0,1,0}.cross(d).unit(),u=d.cross(r);
    return {{r.x,u.x,d.x,0,r.y,u.y,d.y,0,r.z,u.z,d.z,0,-eye.dot(r),-eye.dot(u),-eye.dot(d),1}};
}
Mat Mat::lens(float aspect,float half,bool fp){
    Mat a;float n=.08f,f=220;
    a.m[5]=fp?1/std::tan(pi*34/180):1/half; a.m[0]=a.m[5]/aspect;
    a.m[10]=fp?-(f+n)/(f-n):-2/(f-n);a.m[11]=fp?-1:0;
    a.m[14]=fp?-2*f*n/(f-n):-(f+n)/(f-n);a.m[15]=fp?0:1;return a;
}
bool Mat::visible(V p,float r)const{
    float w=row(3,p); if(w< -r)return false;
    return std::abs(row(0,p))<=w+r*(std::hypot(m[0],std::hypot(m[4],m[8]))+std::abs(m[11])) &&
           std::abs(row(1,p))<=w+r*(std::hypot(m[1],std::hypot(m[5],m[9]))+std::abs(m[11])) &&
           std::abs(row(2,p))<=w+r*(std::hypot(m[2],std::hypot(m[6],m[10]))+std::abs(m[11]));
}
bool Mat::project(V p,float& x,float& y)const{
    float w=row(3,p);if(w<=.01f)return false;
    x=.5f+.5f*row(0,p)/w;y=.5f-.5f*row(1,p)/w;
    return x>.015f&&x<.985f&&y>0&&y<1&&std::abs(row(2,p))<w;
}
void Mesh::bound(){
    if(vertices.empty())return;
    auto v=[](const Vertex& a){return V{a.xyz[0],a.xyz[1],a.xyz[2]};};
    V lo=v(vertices[0]),hi=lo;for(auto& a:vertices){V p=v(a);lo={std::min(lo.x,p.x),std::min(lo.y,p.y),std::min(lo.z,p.z)};hi={std::max(hi.x,p.x),std::max(hi.y,p.y),std::max(hi.z,p.z)};}
    center=(lo+hi)*.5f;radius=(hi-lo).length()*.5f;
}
namespace {
using namespace std;
uint8_t byte(float f){return uint8_t(sat(f)*255+.5f);}
int8_t norm(float f){return int8_t(roundf(std::clamp(f,-1.f,1.f)*127));}
float lin(float f){return f<=.04045f?f/12.92f:powf((f+.055f)/1.055f,2.4f);}
V pigment(unsigned hex){return {lin((hex>>16&255)/255.f),lin((hex>>8&255)/255.f),lin((hex&255)/255.f)};}
V color(int i){static const auto a=[](){std::array<V,std::size(paints)> c{};for(size_t i=0;i<c.size();++i)c[i]=pigment(paints[i].hex);return c;}();return a[i];}
struct Sample {V p,n{},c{-1,0,0}; float alpha=1;};
struct Shape {
    std::vector<Sample> v;
    std::vector<uint16_t> idx;
    void tri(int a,int b,int c){idx.push_back(uint16_t(a));idx.push_back(uint16_t(b));idx.push_back(uint16_t(c));}
    template<class F> void grid(int nx,int ny,F sample,bool periodic=false,bool rev=false,bool smooth=true){
        int start=int(v.size()),w=nx+1;
        for(int j=0;j<=ny;++j)for(int i=0;i<=nx;++i){
            int a=int(v.size());v.push_back(sample(float(i)/nx,float(j)/ny,i,j));
            if(i==nx||j==ny)continue;
            int b=a+1,c=a+w,e=c+1;
            if(rev){tri(a,c,b);tri(b,c,e);}else{tri(a,b,c);tri(b,e,c);}
        }
        if(!smooth)return;
        for(int k=int(idx.size())-nx*ny*6;k<int(idx.size());k+=3){
            Sample &a=v[idx[k]],&b=v[idx[k+1]],&c=v[idx[k+2]];
            V q=(b.p-a.p).cross(c.p-a.p);a.n=a.n+q;b.n=b.n+q;c.n=c.n+q;
        }
        if(periodic)for(int j=0;j<=ny;++j){auto& a=v[start+j*w];auto& b=v[start+j*w+nx];a.n=b.n=a.n+b.n;}
        for(size_t j=start;j<v.size();++j)v[j].n=v[j].n.unit();
    }
};
V shore(float a,float r){
    float s=sinf(a),c=cosf(a);float k=(1+.023f*sinf(5*a+.5f)+.016f*cosf(7*a)+.009f*sinf(11*a))*r/powf(powf(abs(s),2.38f)+powf(abs(c),2.38f),1/2.38f);
    return {33.20391543f*s*k,0,29.09295447f*c*k};
}
float bank(float a){return 1+.072f*sinf(3*a+1.7f)+.051f*sinf(5*a-.3f)+.026f*cosf(7*a);}
void solid(Shape& s,Kind kind,const float* p,int count){
    switch(kind){
    case Island:
        s.grid(192,84,[](float u,float v,int,int){
            auto q=shore(tau*u,v);float x=q.x,z=q.z,dx=(x+24.12f)/2.79f,dz=(z-4.12f)/2.04f;
            float d=hypotf(dx,dz)/bank(atan2f(dx,dz));
            float t=.51f+.23f*sinf(1.54f*x+z)*sinf(1.5f*z)+.13f*cosf(z*2.1f-x)+.14f*sinf(4*x+3*z)*sinf(z*3.7f);
            V c=mix(color(C_sod),color(C_lawn),sat(t));c=mix(c,color(C_moss),.47f*ease(.87f,1.01f,v));
            c=mix(c,color(C_sand),1-ease(1.03f,1.13f,d));c=mix(c,mix(color(C_deep),color(C_aqua),ease(.51f,.91f,d)),1-ease(.87f,.99f,d));
            return Sample{{x,terrainHeight(x,z),z},{},c};
        },true,true);break;
    case Bank:
        s.grid(192,15,[](float u,float,int,int j){
            static constexpr float b[][2]={{1,0},{1.013f,.06f},{1.022f,.17f},{1.019f,.29f},{1.011f,.38f},{.999f,.43f},{.991f,.46f},{.989f,.57f},{.981f,1.17f},{.978f,1.25f},{.964f,1.7f},{.935f,2.01f},{.86f,2.22f},{.74f,2.36f},{.45f,2.43f},{0,2.43f}};
            float a=tau*u,r=b[j][0],drop=b[j][1];V q=shore(a,1),t=q*r;
            t.y=terrainHeight(q.x,q.z)*ease(1.9f,.25f,drop)-drop+(.086f*sinf(5*a+drop)+.071f*cosf(8*a+.65f))*ease(.3f,1.2f,drop)*r;
            return Sample{t,{},color(j<3?C_sod:j<6?C_moss:j<9?C_clay:C_cliff)*(1-.22f*ease(.61f,2.13f,drop)+.05f*cosf(18*a))};
        },true,true);break;
    case Pond:
        s.grid(72,12,[](float u,float v,int,int){float a=u*tau,r=v*bank(a)*1.035f;
            return Sample{{2.79f*r*sinf(a),0,2.04f*r*cosf(a)},{},mix(color(C_deep),color(C_water),.56f+.4f*v)};
        },true,true);break;
    case Path:
        s.grid(7,105,[&](float u,float v,int,int j){auto& r=curves[int(p[0])*106+j];
            float h=(u-.5f)*r.width*(1+.05f*sinf(24*v)+.04f*sinf(52*v)), x=r.x+h*r.dz,z=r.z-h*r.dx;
            return Sample{{x,terrainHeight(x,z)+.029f+p[0]*.003f+.002f*sinf(28*v),z},{},mix(color(C_trail),color(C_sand),sat(.69f*ease(0,.21f,min(u,1-u))+.09f*sinf(36*v)))};
        },false,true);break;
    case Glass:
        s.grid(32,5,[](float u,float v,int,int){return Sample{{3.35f*cosf(pi*u),2.65f+1.68f*sinf(pi*u),5.55f*(v-.5f)}};});break;
    case Ball:{int n=int(*p);s.grid(n,max(5,int(roundf(n*.65f))),[](float u,float v,int,int){
        float a=tau*u,r=sinf(pi*v);V q={-r*cosf(a),cosf(pi*v),r*sinf(a)};return Sample{q,q};
    },true,true,false);break;}
    case Round:{
        float h[]={p[0]/2,p[1]/2,p[2]/2};float r=min({p[3],h[0],h[1],h[2]})*.999f;int n=int(p[4]),m=n*2+1;
        auto axis=[&](int i,int k){return (i<=n?-1.f:1.f)*(h[k]-r*min(i,m-i)/n);};
        for(int k=0;k<3;k++)for(float sign:{-1.f,1.f})s.grid(m,m,[&](float,float,int i,int j){
            int x=(k+1)%3,y=(k+2)%3;float a[3],c[3];a[k]=sign*h[k];a[x]=sign*axis(i,x);a[y]=axis(j,y);
            for(int l=0;l<3;l++) c[l]=std::clamp(a[l],r-h[l],h[l]-r);
            V d={c[0],c[1],c[2]},normal=(V{a[0],a[1],a[2]}-d).unit();
            return Sample{d+normal*r,normal};
        },false,false,false);
        break;}
    case Cylinder:{int n=int(p[1]);float r=p[0];
        s.grid(n,1,[&](float u,float v,int,int){float x=sinf(u*tau),z=cosf(u*tau),b=mix(1,r,v);return Sample{{x*b,v-.5f,z*b},V{x,1-r,z}.unit()};},true,false,false);
        for(int j=0;j<2;j++)if(!j||r>0){float y=j?.5f:-.5f,b=j?r:1;int ix=int(s.v.size());V normal{0,y*2,0};s.v.push_back({{0,y,0},normal});
            for(int i=0;i<=n;i++){float a=tau*i/n;s.v.push_back({{b*sinf(a),y,b*cosf(a)},normal});if(i)j?s.tri(ix,ix+i,ix+i+1):s.tri(ix,ix+i+1,ix+i);}}
        break;}
    case Ring:
        s.grid(int(p[2]),7,[&](float u,float v,int,int){float a=p[3]*u,b=v*tau;V n={cosf(b)*cosf(a),cosf(b)*sinf(a),sinf(b)};
            return Sample{V{p[0]*cosf(a),p[0]*sinf(a),0}+n*p[1],n};},false,false,false);break;
    case Leaf:
        s.grid(int(p[1]),int(p[2]),[&](float u,float v,int,int){
            float f=.012f+powf(max(0.f,sinf(pi*v)),.78f)*(1.25f-.54f*v);return Sample{{sinf(tau*u)*f,v,.18f*cosf(tau*u)*f+p[0]*v*v}};
        },true);break;
    case Lathe:
        s.grid(int(p[0]),(count-3)/2-1,[&](float u,float,int,int j){float r=p[3+2*j],a=p[2]+u*p[1];return Sample{{sinf(a)*r,p[4+2*j],cosf(a)*r}};},true);break;
    case Tube:{ // Transport a circular cross section along the supplied Catmull-Rom control polygon.
        int last=(count-3)/3-1;auto knot=[&](int ix){const float* t=p+3+std::clamp(ix,0,last)*3;return V{*t,t[1],t[2]};};
        auto curve=[&](float u){u=sat(u)*last;int i=min(last-1,int(u));u-=i;V a=knot(i),b=knot(i+1),c=(b-knot(i-1))*.5f,d=(knot(i+2)-a)*.5f;
            return a+(c+((b-a)*3-c*2-d+((a-b)*2+c+d)*u)*u)*u;};
        V tangent{},n{0,0,1},side{};
        s.grid(int(p[2]),int(p[1]),[&](float u,float v,int i,int){if(!i){tangent=(curve(v+.0001f)-curve(v-.0001f)).unit();if(abs(n.dot(tangent))>.997f)n={1,0,0};side=tangent.cross(n).unit();n=side.cross(tangent).unit();}
            V r=n*cosf(tau*u)+side*sinf(tau*u);return Sample{curve(v)+r*p[0],r};},true,false,false);break;}
    case Extrude:{
        int n=(count-2)/2;float depth=p[0],bevel=p[1];
        auto point=[&](int i){i=(i+n)%n;return V{p[2+i*2],p[3+i*2],0};};
        V center{};float area=0;for(int i=0;i<n;i++){center=center+point(i);area+=point(i).cross(point(i+1)).z;}center=center*(1.f/n);
        for(float sign:{1.f,-1.f}){int start=int(s.v.size());V normal{0,0,sign},up=normal*(bevel+depth*.5f);
            s.v.push_back({center+up,normal});for(int j=0;j<n;++j)s.v.push_back({point(j)+up,normal});
            for(int i=0;i<n;i++){int a=start+1+i,b=start+1+(i+1)%n;if(area*sign>0)s.tri(start,a,b);else s.tri(start,b,a);}}
        for(int i=0;i<n;i++){
            V t=(point(i+1)-point(i)).unit(),out=V{t.y,-t.x,0}*(area>0?1.f:-1.f);
            s.grid(1,7,[&](float u,float,int,int j){float a=(j<4?j-3:j-4)*(pi/6.f); V normal=out*cosf(a)+V{0,0,sinf(a)};
                return Sample{mix(point(i),point(i+1),u)+V{0,0,(j<4?-.5f:.5f)*depth}+normal*bevel,normal};},false,area<0,false);
        }
        // The source extruder spans 0..depth; the recipe already offsets it by -depth/2.
        for(auto& v:s.v)v.p.z+=depth*.5f;
        break;}
    }
}
// Bake only within a single articulated node. Split before 16-bit overflow;
// repeating parts (orchards, eight plants on a bed, grass) share their buffers.
void append(Mesh& m,const Shape& s,const M34& x,int id){
    const auto& pigment=paints[id];V base=color(id);auto offset=int(m.vertices.size());
    for(auto& v:s.v){V p=x.pt(v.p),n=x.normal(v.n);V c=(v.c.x<0?base:v.c)*(1-.21f*sat(-n.y));
        m.vertices.push_back({{p.x,p.y,p.z},{norm(n.x),norm(n.y),norm(n.z),0},
            {byte(c.x),byte(c.y),byte(c.z),byte(v.alpha*pigment.alpha)},
            {byte(pigment.day/4),byte(pigment.night/4),uint8_t(id==C_water?255:0),byte(pigment.rough)}});
    }
    for(auto i:s.idx)m.index.push_back(uint16_t(offset+i));
}
int layerOf(int m){return m==C_water?2:paints[m].alpha<1?3:0;}
void contact(Shape& s,Spot a){
    s.grid(12,3,[&](float u,float,int,int j){constexpr float ring[]={.005f,.42f,.72f,1};float r=ring[j],dx=a.w*r*cosf(tau*u),dz=a.d*r*sinf(tau*u);
        float x=a.x+dx*cosf(a.angle)+dz*sinf(a.angle),z=a.z-dx*sinf(a.angle)+dz*cosf(a.angle);
        return Sample{{x,(a.y< -8?terrainHeight(x,z):a.y)+.018f,z},{0,1,0},{.105f,.049f,.109f},a.opacity*(1-ease(.08f,1,r))};},true,false,false);
}
} // anonymous
void Village::build(){
    meshes.clear();parts.clear();parts.resize(std::size(graph));
    std::vector<Shape> cache(std::size(primitives));
    auto begin=[&](int node,int layer,bool casts){int id=int(meshes.size());parts[node].chunks.push_back(id);meshes.emplace_back();auto& m=meshes.back();m.layer=layer;m.shadow=casts;return id;};
    for(int i=0;i<int(std::size(graph));++i){
        auto& row=graph[i];int chunk[]={-1,-1,-1,-1};
        bool casts=true;for(int j=i;j>=0;j=graph[j].parent){int k=graph[j].joint;
            if(k==J_Terrain||k==J_Plants||k==J_Ceiling||k==J_Puff||k==J_Highlight||k==J_Arch||k==J_Cloud||k==J_Drop||k==J_HandMesh||k==J_FpCan)casts=false;}
        if(row.joint==J_Posts||row.joint==J_Rails)casts=true;
        for(int j=row.first;j<row.first+row.count;++j){auto& o=ops[j];auto& s=cache[o.prim];auto& k=primitives[o.prim];
            if(s.v.empty())solid(s,k.kind,values+k.offset,k.count);
            int l=layerOf(o.paint),&id=chunk[l];
            if(id<0||meshes[id].vertices.size()+s.v.size()>64000)id=begin(i,l,casts&&l==0);
            auto& mesh=meshes[id];const size_t first=mesh.vertices.size();
            append(mesh,s,o.transform,o.paint);
            // Only recolour the player's cloth, not the farm's rose-coloured roofs.
            if(i>R_Peach&&i<R_Sprout&&(o.paint==C_rose||o.paint==C_petal||o.paint==C_pink)){
                for(size_t v=first;v<mesh.vertices.size();++v)
                    mesh.vertices[v].normal[3]=o.paint==C_rose?127:64;
            }
        }
    }
    auto newPart=[&](int l,bool casts){parts.emplace_back();int i=int(parts.size()-1);begin(i,l,casts);return i;};
    ao=newPart(1,false);Shape shade;for(auto& a:contacts)contact(shade,a);append(meshes.back(),shade,{},C_milk);
    blob=newPart(1,false);Shape disk;contact(disk,{0,0,1,1,.30f,0,.0f});append(meshes.back(),disk,{},C_milk);
    pen=newPart(0,true);
    // Pasture behind the apple avenue. The open side faces the through lane.
    auto plank=[&](float x,float y,float z,float sx,float sy,float sz,int paint){float p[]={sx,sy,sz,.028f,1};Shape q;solid(q,Round,p,5);append(meshes.back(),q,at(x,y,z),paint);};
    for(int sign:{-1,1}){
        for(int j=0;j<=6;j++){float x=sign*(4.2f+1.25f*j),z=21.f;
            plank(x,terrainHeight(x,z)+.42f,z,.14f,.91f,.14f,C_oat);
            if(j)for(float y:{.34f,.66f})plank(x-sign*.625f,terrainHeight(x-sign*.625f,z)+y,z,1.26f,.095f,.085f,C_milk);
        }
        float x=sign*11.7f;
        for(int j=1;j<=3;j++){float z=21-1.18f*j;plank(x,terrainHeight(x,z)+.42f,z,.14f,.91f,.14f,C_oat);
            for(float y:{.34f,.66f})plank(x,terrainHeight(x,z+.59f)+y,z+.59f,.085f,.095f,1.19f,C_milk);}
    }
    for(auto& m:meshes)m.bound();
    batches.clear();batches.resize(meshes.size());
}
void Village::add(int part,const M34& x,const Shot& shot){
    const float r=std::max({x.a.dot(x.a),x.b.dot(x.b),x.c.dot(x.c)});
    for(auto id:parts[part].chunks){auto& m=meshes[id];
        if(!shot.vp.visible(x.pt(m.center),m.radius*sqrtf(r)+(m.shadow?.92f:.12f)))continue;
        batches[id].push_back({{{x.a.x,x.b.x,x.c.x,x.p.x},{x.a.y,x.b.y,x.c.y,x.p.y},{x.a.z,x.b.z,x.c.z,x.p.z}}});
    }
}
void Village::frame(FarmGame& game,const Shot& shot,float dt,int quality){
    for(auto& b:batches)b.clear();
    float t=shot.clock;
    auto put=[&](int id,const M34& m){add(id,m,shot);};
    put(ao,{});put(pen,{});
    // One hierarchy for buildings, sliding doors, chimney, wind wheel, lamps
    // and the orchard. Both actors can open a door; only the player cuts a room.
    constexpr int building[]={J_cottage,J_barn,J_glasshouse,J_mill};
    constexpr float centers[]={-4.25f,-12.75f,4.25f,12.75f};
    std::array<M34,std::size(graph)> world{};
    int house=-1,houseEnd=0,tree=0;
    for(int h=0;h<4;h++){
        auto near=[&](float x,float z){return fabsf(x-centers[h])<1.46f&&fabsf(z+4.35f)<1.9f;};
        bool slide=near(game.playerX,game.playerZ)||near(game.taX,game.taZ);
        doors[h]=sat(doors[h]+(slide?1:-1)*dt*4.65f);
    }
    wardrobe=mix(wardrobe,game.wardrobeOpen?1.f:0.f,1-expf(-dt*8));
    for(int i=0;i<graph[World].end;++i){
        const auto& o=graph[i];int k=o.joint;if(i>=houseEnd)house=-1;
        for(int j=0;j<4;j++)if(k==building[j]) {house=j;houseEnd=o.end;}
        bool inside=house>=0&&shot.room==house;
        if(((k==J_Roof||k==J_Facade)&&inside&&!shot.fp)||
            (k==J_Interior&&!inside&&house!=2&&house>=0&&doors[house]<.01f)||
            (k==J_Ceiling&&(!inside||!shot.fp))||(k==J_TVPicture&&!game.tvOn)) {i=o.end-1;continue;}
        M34 a=o.local;
        if(k==J_Wheel)a=a*rz(.37f+t*.39f);
        if(k==J_Left||k==J_Right)a.p.x=(k==J_Left?-1:1)*(.505f+.981f*ease(0,1,doors[house]));
        if(k==J_WardrobeDoorL||k==J_WardrobeDoorR)a=a*ry((k==J_WardrobeDoorL?-1:1)*wardrobe*1.85f);
        if(k==J_TVCloud)a.p.x=-.55f+fmodf(t*.14f,1.1f);
        if(k==J_Canopy){tree=graph[o.parent].arg;a=a*rz(.024f*sinf(t*1.35f+tree))*rx(.016f*cosf(t*1.06f+tree));}
        if(k==J_Glint){float q=1.75f*t+5*o.arg;a.p={1.63f*sinf(4.31f*o.arg)+.137f*sinf(q),.02f,1.14f*cosf(7.18f*o.arg)};a=a*size3(.66f+.58f*cosf(q),1,1);}
        if(k==J_Puff){float u=fmodf(o.arg/7.f+t*.218f,1.f);a=at(.94f*u*u+.055f*sinf(12*u+t),2.24f*u,.14f*sinf(4*u))*scale((.39f+1.16f*u)*(1-powf(u,6)));}
        world[i]=o.parent>=0?world[o.parent]*a:a;
        if(o.npose)for(int q=0;q<o.npose;++q)put(i,world[i]*repeats[o.pose+q]);else if(o.count)put(i,world[i]);
    }
    // Eight actual plants per bed; exactly the V7 per-bed phase, scale and spacing.
    float minimum=1.9f;const Plot* closest=nullptr;int ix=-1;
    for(const Plot& p:game.plots){++ix;M34 bed=at(p.x,0,p.z);
        float d=hypotf(p.x-game.playerX,p.z-game.playerZ);if(d<minimum){closest=&p;minimum=d;}
        if(p.kind<0||p.stage<=0||p.kind>=8||!shot.vp.visible({p.x,.7f,p.z},2.3f))continue;
        if(p.wet&&p.stage<4)put(R_Wet,bed);
        if(p.kind==1)put(R_Trellis,bed);
        for(int j=0;j<8;j++){
            float x=(j%2?1:-1)*1.46f*.201f,z=(j/2-1.5f)*.577f;
            M34 planting=bed*at(x,.207f,z)*ry(.19f+.31f*sinf(float(2*j+ix)))*scale(.95f+.055f*cosf(6.8f*j));
            put(R_wheat0+p.kind*4+std::clamp(p.stage-1,0,3),planting);
            if(p.legacyPeach&&p.stage==4)put(R_PeachFruit,planting*at(0,.83f,.1f)*scale(.15f));
        }
        if(p.stage==4&&shot.pan<.55f){float y=p.kind==1?1.95f:cropInfo(CropKind(p.kind)).growSeconds>12?1.87f:1.12f;
            put(R_Gem,bed*at(.53f,y+.06f*sinf(t*3+ix),0)*size3(.081f,.113f,.081f));}
    }
    if(closest&&shot.pan<.55f)put(R_Highlight,at(closest->x,.24f,closest->z));
    for(int bot=0;bot<=1;++bot){
        float x=bot?game.taX:game.playerX,z=bot?game.taZ:game.playerZ;
        bool asleep=bot?game.taPose==TaPose::Sleep:game.playerSleeping;
        float rest=bot?game.taPoseBlend:game.playerPoseBlend;
        float sit=asleep?0:rest,sleep=asleep?rest:0;
        float y=mix(footHeight(x,z),asleep?1.12f:.59f,rest);
        float yaw=bot?game.taHeading:game.playerHeading;
        float angle=yaw-heading[bot];heading[bot]+=atan2f(sinf(angle),cosf(angle))*(1-expf(-dt*11));
        const bool walking=bot?game.taPose==TaPose::Walk:game.playerMoving;
        stride[bot]=mix(stride[bot],walking?1.f:0.f,1-expf(-dt*14));
        float phase=t+1.65f*bot,moving=stride[bot],w=sinf(bot?game.taWalkPhase:game.playerWalkPhase)*moving;
        WorkKind job=bot?game.taWork:game.playerWork;float u=bot?game.taWorkT:game.playerWorkT;
        bool pouring=job==WorkKind::Water;float bend=job==WorkKind::None?0:sinf(pi*sat(u));
        if(!bot&&shot.fp){if(rest>.05f)continue;
            V back=V{-sinf(shot.yaw)*cosf(shot.pitch),-sinf(shot.pitch),cosf(shot.yaw)*cosf(shot.pitch)};
            V right=V{cosf(shot.yaw),0,sinf(shot.yaw)};
            M34 h=M34{right,back.cross(right),back,shot.eye}*at(.34f,-.34f+.017f*w-bend*.06f,-.62f-bend*.2f)*rx(.25f+bend*(pouring?.85f:.5f))*ry(-.15f)*rz(.1f+.04f*w);
            for(int i=R_Hand+1;i<graph[R_Hand].end;i++)if(graph[i].joint!=J_FpCan||pouring||job==WorkKind::None)put(i,h*graph[i].local);
            continue;
        }
        int root=bot?R_Sprout:R_Peach;
        world[root]=at(x,y,z)*ry(heading[bot])*scale(bot?.91f:.954f);
        if(rest<.08f)put(blob,at(x,y,z)*scale(.47f));
        for(int i=root+1;i<graph[root].end;++i){auto& o=graph[i];M34 a=o.local;float side=float(o.arg);
            switch(o.joint){
            case J_Body:{float lean=bend*(job==WorkKind::Plant?.61f:job==WorkKind::Harvest?.42f:.33f);
                a=at(0,.043f*abs(w)+.011f*sinf(phase*3)-bend*.114f+.06f*sleep,-.55f*sleep-.08f*sit)*rx(lean+moving*.07f+.07f*sit-(pi/2-.1f)*sleep)*rz(-w*.045f);break;}
            case J_Head:a=a*rx(-.22f+.034f*sinf(phase*2.65f)+bend*.37f+.47f*sleep+.10f*sit+(bot&&game.taSpeaking?.06f*sinf(t*11):0))*ry(.083f*sinf(phase*1.61f)*(1-moving)+.28f*sleep);if(bot)head=(world[o.parent]*a).pt({0,.83f,.01f});break;
            case J_Hip:a=a*rx(-side*w*.69f-1.42f*sit+.06f*sleep);break;
            case J_Eyes:a=a*size3(1,asleep?.08f:max(.08f,sat(abs(fmodf(phase+.34f,3.4f)-1.7f)*11)),1);break;
            case J_Shoulder:a=a*rx(side*w*.58f-bend*(job==WorkKind::Harvest?1.62f:1.34f)-.071f-.65f*sit-.18f*sleep)*rz(side*(.19f+.048f*cosf(phase*3)+rest*.13f));break;
            case J_WaterCan:if(!pouring||u<.11f||u>.92f)continue;a.p.y=.473f+.23f*bend;a=a*rx(bend*.86f);break;
            default:break;}
            world[i]=world[o.parent]*a;if(o.count)put(i,world[i]);
        }
        if(pouring&&u>.23f&&u<.85f)for(int j=0;j<9;j++){
            float q=fmodf(4*t+j*.111f,1.f);put(R_Drop,world[root]*at(.24f-.19f*q,.8f-.73f*q*q,.85f+q*.27f)*size3(.022f,.052f,.022f));}
    }
    constexpr int species[]={R_Animal_chicken,R_Animal_sheep,R_Animal_cow,R_Animal_dog,R_Animal_cat};
    int aIndex=0;
    for(auto& a:game.animals){int k=int(a.kind),root=species[k];float y=footHeight(a.x,a.z);
        float phase=a.walkPhase+1.25f*(aIndex++),m=a.moving?1.f:0.f;
        float graze=(k<3||a.eating>0)&&!a.moving?powf(max(0.f,sinf(t*(a.eating>0?5.f:1.7f)+phase*2.1f)),3.f):0;
        world[root]=at(a.x,y,a.z)*ry(a.heading);put(blob,at(a.x,y,a.z)*scale(k==2?.72f:.4f));
        if(a.eating>0)for(int j=0;j<4;j++)put(R_Gem,world[root]*at(.09f*cosf(j*1.6f),.06f,(k==2?.9f:.43f)+.08f*sinf(j*1.6f))*scale(.038f));
        if(a.productReady)put(R_Gem,world[root]*at(0,(k==2?1.85f:k==1?1.25f:.95f)+.057f*sinf(3*t+phase),0)*scale(.09f));
        for(int i=root+1;i<graph[root].end;++i){auto& o=graph[i];M34 x=o.local;
            switch(o.joint){
            case J_Body:x=x*at(0,.028f*abs(sinf(phase))*m+.008f*sinf(t*2.2f+phase),0)*rz(.035f*sinf(phase)*m);break;
            case J_Leg:x=x*rx(sinf(phase+(o.arg%2?pi:0)+(o.arg>1?.35f:0))*.62f*m);break;
            case J_Tail:x=x*ry(sinf(t*(k==3?7.f:k==4?2.6f:3.4f)+phase)*(k==3?.65f:.32f))*rx(.1f*sinf(t*3+phase));break;
            case J_Head:x=x*ry(.14f*sinf(.8f*t+phase)*(1-m))*rx(graze*(k==0?.95f:.62f)+.06f*sinf(1.9f*t+phase)*(1-m));break;
            default:break;}
            world[i]=world[o.parent]*x;if(o.count)put(i,world[i]);
        }
    }
    for(const auto& p:game.particles){float s=p.size*sat(3*p.life/p.maxLife);
        int id=p.colorHex==0x89dff9?R_Drop:(game.hour<5.5f||game.hour>18.5f||p.gravity< -3)?R_Gem:R_PeachFruit;
        put(id,at(p.x,p.y,p.z)*rz(t+p.x)*size3(s,s*.69f,s*.57f));}
    // The sky lives outside the island, so the V7 opening composition stays clear.
    for(int i=0;i<11;i++){
        float a=i*tau/11+t*.005f;
        M34 c=at(40*sinf(a),7+1.64f*sinf(2.4f*i),36*cosf(a));
        for(int j=-2;j<=2;++j)put(R_Cloud,c*at(j*1.33f,.8f*cosf(2*j+i),.2f*sinf(3*j))*size3(2.59f,1.65f,2.02f));}
    if(game.hour>5.5f&&game.hour<18.5f)put(R_Arch,at(1,3,-32)*scale(2.03f));
    if((game.hour<6||game.hour>18)&&shot.room<0){
        for(int j=0;j<(quality>1?30:68);j++){
            float s=.026f+.021f*sinf(t*2+j);
            put(R_Gem,at(22*sinf(j*8.27f)+sinf(j+t*.38f),1.17f+.65f*sinf(t*1.6f+j*5),4+15*cosf(j*4.11f)+cosf(j+t*.41f))*scale(s));}
    }
}
} } // peachfarm::avenue
