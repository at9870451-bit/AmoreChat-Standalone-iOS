#include "farm_core.h"
#include "farm_render_gl.h"
#include "avenue_layout.h"
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstring>
#include <limits>
#include <locale>
#include <queue>
#include <sstream>
#include <string_view>

namespace peachfarm {
namespace {
constexpr float pi = 3.14159265f, rx = 33.20391543f, rz = 29.09295447f;
constexpr float pondX = -24.12f, pondZ = 4.12f;
struct Room { float x,z,w,d; const char* label; }; // 半宽、半深
constexpr Room rooms[] = {
    {-4.25f,-8.05f,4.2f,3.7f,"小屋"}, {-12.75f,-6.95f,3.175f,2.6f,"谷仓"},
    {4.25f,-7.125f,3.35f,2.775f,"花房"}, {12.75f,-6.93f,2.58f,2.58f,"磨坊"}
};
using Point = std::pair<float,float>;
using Path = std::deque<Point>;
constexpr Point fields[] = {{0,2.82f},{-17,2.82f},{-8.5f,2.82f},{8.5f,2.82f},{17,2.82f},
                            {-17,10.22f},{-8.5f,10.22f},{0,10.22f},{8.5f,10.22f},{17,10.22f}};
// 只有家里四个交互点；分别为床、沙发、衣柜、电视的站立位置。
constexpr Point front[] = {{-6.83f,-8},{-3.13f,-8.96f},{-7.12f,-7.75f},{-4.10f,-10.33f}};
constexpr Point seats[] = {{-6.83f,-9.92f},{-1.58f,-8.96f}};
constexpr Point spawn[] = {{-11.2f,-1.6f},{-13.9f,-1.2f},{-12.4f,.4f},{6.5f,18.6f},
                           {9.2f,19.4f},{-6.8f,18.9f},{-2.2f,-2.6f},{-6.4f,-2.4f}};
float sq(float x) { return x*x; }
float len(float x, float z) { return std::sqrt(x*x+z*z); }
float mix(float a,float b,float t) { return a+(b-a)*t; }
float ease(float a,float b,float x) {
    float t = std::clamp((x-a)/(b-a),0.f,1.f);
    return t*t*(3-2*t);
}
float lake(float x,float z) {
    float a=(x-pondX)/2.79f, b=(z-pondZ)/2.04f, u=std::atan2(a,b);
    return len(a,b)/(1+.072f*std::sin(3*u+1.7f)+.051f*std::sin(5*u-.3f)+.026f*std::cos(7*u));
}
constexpr CropInfo crops[] = {{"小麦","WHEAT",10,7},{"葡萄","GRAPE",19,20},{"玉米","CORN",14,12},
    {"向日葵","SUNFLOWER",16,10},{"草莓","STRAWBERRY",12,8},{"胡萝卜","CARROT",9,6},
    {"番茄","TOMATO",13,9},{"南瓜","PUMPKIN",18,16}};
constexpr CropInfo peach = {"桃子","PEACH",90,16}; // v2 已种的桃子仍按原价收获
const CropInfo& crop(const Plot& p) { return p.legacyPeach ? peach : crops[p.kind]; }
}
const CropInfo& cropInfo(CropKind kind) { return crops[static_cast<int>(kind)]; }
const AnimalInfo& animalInfo(AnimalKind kind) {
    static constexpr AnimalInfo goods[] = {{"鸡","鸡蛋",6,42},{"羊","羊毛",10,58},
        {"牛","牛奶",12,68},{"狗","",0,0},{"猫","",0,0}};
    return goods[static_cast<int>(kind)];
}
const char* taPoseName(TaPose pose) {
    static constexpr const char* names[] = {"stand","walk","farm","feed","sit","sleep"};
    return names[static_cast<int>(pose)];
}
int roomIndex(float x,float z) {
    for(int i=0;i<4;i++) {
        auto& r=rooms[i]; float a=x-r.x,b=z-r.z;
        if(i==3 ? sq(a)+sq(b)<=sq(r.d) : std::abs(a)<r.w && std::abs(b)<=r.d) return i;
    }
    return -1;
}
float terrainHeight(float x,float z) {
    float d=lake(x,z), r=len(x/rx,z/rz);
    float y=(.55f+.21f*std::sin(.41f*x+.23f*z)*std::cos(.39f*z)+.22f*std::sin(.29f*x-.44f*z)
             +.09f*std::cos(.61f*z))*ease(.35f,.87f,r);
    y+=.57f*ease(17.5f,23.6f,-z)+.44f*ease(21.02f,29,std::abs(x));
    for(auto [cx,cz]:fields) y*=ease(.7f,2.5f,std::max(std::abs(cx-x)-3.38f,std::abs(cz-z)-2.98f));
    for(auto& b:rooms) y*=ease(.9f,2.5f,std::max(std::abs(b.x-x)-1.04f*b.w,std::abs(b.z-z)-1.08f*b.d));
    y*=ease(.9f,2.5f,std::max(std::abs(.47f-x)-1.612f,std::abs(-3.96f-z)-1.674f));
    return mix(-.495f+.39f*ease(.54f,.99f,d),y*ease(1.24f,1.94f,d)+.032f*ease(1.3f,1.08f,d),ease(.98f,1.12f,d));
}
float footHeight(float x,float z) {
    if(x>pondX+1.36f&&x<pondX+2.86f&&std::abs(z-pondZ-.08f)<.562f) return .258f;
    for(auto& b:rooms) {
        float t=z-b.z-b.d;
        if(std::abs(x-b.x)<1.22f&&t>-.32f&&t<.91f) return .04f+.183f*ease(.93f,.22f,t);
    }
    if(roomIndex(x,z)>=0) return .223f;
    float y=terrainHeight(x,z)+.04f;
    for(auto [cx,cz]:fields) {
        float a=std::abs(x-cx),b=std::abs(z-cz);
        if(a<3.34f&&b<2.87f) return mix(y,.215f,ease(.9f,.68f,std::abs(a-(a<1.62f?.81f:2.43f)))
                                                 *ease(1.47f,1.21f,std::abs(b-1.39f)));
    }
    return y;
}

namespace {
// 先按 2m 分桶，避免每个寻路扩展都扫过整片树林。trees 半径已含角色余量。
struct Capsule { float x,z,dx,dz,inv,r; };
struct Obstacles {
    std::vector<Capsule> bins[34][38];
    static int ix(float x) { return std::clamp(int((x+38)*.5f),0,37); }
    static int iz(float z) { return std::clamp(int((z+34)*.5f),0,33); }
    void add(float x,float z,float a,float b,float r) {
        float l=sq(a-x)+sq(b-z);
        for(int j=iz(std::min(z,b)-r-1);j<=iz(std::max(z,b)+r+1);j++)
            for(int i=ix(std::min(x,a)-r-1);i<=ix(std::max(x,a)+r+1);i++)
                bins[j][i].push_back({x,z,a-x,b-z,l>0?1/l:0,r});
    }
    Obstacles() {
        for(auto& t:avlayout::trees) add(t[0],t[1],t[0],t[1],t[2]);
        for(auto& f:avlayout::fences) add(f[0],f[1],f[2],f[3],.289f);
        for(float sign:{-1.f,1.f}) {
            add(sign*4.2f,21.f,sign*11.7f,21.f,.289f);
            add(sign*11.7f,21.f,sign*11.7f,17.46f,.289f);
        }
    }
};
bool walk(float x,float z,float radius=.28f) {
    if(!(std::abs(x)<35 && std::abs(z)<31)) return false;
    float pad=radius-.28f;
    float a=x/rx,b=z/rz;
    if(sq(a)+sq(b)>.71f) {
        float u=std::atan2(a,b);
        float k=1+.023f*std::sin(5*u+.5f)+.016f*std::cos(7*u)+.009f*std::sin(11*u);
        if(std::pow(std::abs(a),2.38f)+std::pow(std::abs(b),2.38f)>std::pow(.962f*k-pad/rz,2.38f)) return false;
    }
    if(x<pondX+4.8f&&std::abs(z-pondZ)<3.6f && lake(x,z)<1.067f+pad/2.04f &&
       !(x>=pondX+1.71f+pad&&std::abs(z-pondZ-.08f)<.415f-pad)) return false;
    for(int i=0;i<4;i++) {
        auto& r=rooms[i]; float dx=x-r.x,dz=z-r.z,u=std::abs(dx),v=std::abs(dz);
        if(u>r.w+.39f+pad||v>r.d+.39f+pad) continue;
        if(i==3 && sq(dx)+sq(dz)>sq(r.d+.39f+pad)) continue;
        bool wall=i==3 ? sq(dx)+sq(dz)>sq(r.d-.48f-pad) : u>r.w-.46f-pad||v>r.d-.46f-pad;
        if(wall && !(u<.69f-pad && dz>r.d-.95f)) return false;
        for(auto& c:avlayout::roomBoxes) {
            if(int(c[0])!=i) continue;
            float fx=std::max(0.f,std::abs(dx-c[1])-.5f*c[3]);
            float fz=std::max(0.f,std::abs(dz-c[2])-.5f*c[4]);
            if(sq(fx)+sq(fz)<sq(radius)) return false;
        }
    }
    static const Obstacles data;
    for(auto& t:data.bins[Obstacles::iz(z)][Obstacles::ix(x)]) {
        float dx=x-t.x,dz=z-t.z;
        float k=std::clamp((dx*t.dx+dz*t.dz)*t.inv,0.f,1.f);
        if(sq(dx-k*t.dx)+sq(dz-k*t.dz)<sq(t.r+pad)) return false;
    }
    return true;
}
// 玩家、动物与自动路线共用连续采样；不允许从角点斜穿。
bool clear(float x,float z,float a,float b) {
    int n=1+int(len(a-x,b-z)*25);
    for(int j=1;j<n;j++) if(!walk(mix(x,a,float(j)/n),mix(z,b,float(j)/n))) return false;
    return walk(a,b);
}
}
bool canWalk(float x,float z) { return walk(x,z); }
// 只用于旧坐标或模型发来的不可达目标；正常行走不能靠推出/纠偏瞬移。
Point FarmGame::collide(float x,float z,float radius) {
    if(!std::isfinite(x)||!std::isfinite(z)) return {-4.25f,3};
    x=std::clamp(x,-34.f,34.f); z=std::clamp(z,-30.f,30.f);
    radius=std::clamp(radius,.1f,.95f);
    if(walk(x,z,radius)) return {x,z};
    for(int i=1;i<=240;i++) {
        float r=i*.0625f; int n=std::min(128,8*i);
        for(int j=0;j<n;j++) {
            float a=x+r*std::sin(2*pi*j/n),b=z+r*std::cos(2*pi*j/n);
            if(walk(a,b,radius)) return {a,b};
        }
    }
    return {-4.25f,3};
}

namespace {
// 四分之一米八邻域 A*，只为本次探索到的格子做空间查询；跨门走同一张图。
Path route(float x,float z,float tx,float tz) {
    if(!walk(tx,tz)||!walk(x,z)) return {};
    if(clear(x,z,tx,tz)) return {{tx,tz}};
    constexpr int w=285, h=253;
    auto id=[](float a,float b){ return int(std::round(b*4)+h/2)*w+int(std::round(a*4)+w/2); };
    auto center=[](int i)->Point { return {(i%w-w/2)*.25f,(i/w-h/2)*.25f}; };
    struct Cell { float cost; int parent; int8_t valid; bool done; };
    std::vector<Cell> cells(w*h);
    auto open=[&](int i) {
        auto& c=cells[i];
        if(!c.valid) { auto [a,b]=center(i); c.valid=walk(a,b)?1:-1; }
        return c.valid>0;
    };
    using Entry=std::pair<float,int>;
    std::priority_queue<Entry,std::vector<Entry>,std::greater<Entry>> todo;
    auto push=[&](int i,int parent,float cost) {
        cells[i].parent=parent; cells[i].cost=cost;
        auto [a,b]=center(i);
        todo.emplace(cost+1.24f*len(tx-a,tz-b),i);
    };
    int start=id(x,z);
    for(int j=-1;j<=1;j++) for(int k=-1;k<=1;k++) {
        int i=start+j*w+k; auto [a,b]=center(i);
        if(open(i)&&clear(x,z,a,b)) push(i,-1,len(a-x,b-z));
    }
    int end=-1;
    while(!todo.empty()) {
        int i=todo.top().second; todo.pop();
        if(cells[i].done) continue;
        cells[i].done=true;
        auto [a,b]=center(i);
        if(sq(a-tx)+sq(b-tz)<.25f&&clear(a,b,tx,tz)) { end=i; break; }
        for(int j=-1;j<=1;j++) for(int k=-1;k<=1;k++) {
            int n=i+j*w+k;
            if(cells[n].done) continue;
            float cost=cells[i].cost+(j*k!=0?.3535534f:.25f);
            if(cells[n].parent && cost>=cells[n].cost) continue;
            if(!open(n)||(j*k!=0&&(!open(i+j*w)||!open(i+k)))) continue;
            auto [cx,cz]=center(n);
            if(clear(a,b,cx,cz)) push(n,i,cost);
        }
    }
    if(end<0) return {};
    Path raw, result;
    for(int i=end;i!=-1;i=cells[i].parent) raw.push_front(center(i));
    raw.emplace_back(tx,tz);
    // 只在确实可直达时跳过折点，避免在网格折线处左右抖动。
    for(size_t i=0;i<raw.size();i++) {
        size_t j=std::min(raw.size()-1,i+36);
        while(j>i&&!clear(x,z,raw[j].first,raw[j].second)) --j;
        i=j; result.push_back(raw[i]); x=raw[i].first; z=raw[i].second;
    }
    return result;
}
float follow(Path& path,float& x,float& z,float& heading,float budget) {
    float advanced=0;
    while(!path.empty()&&budget>0) {
        auto [a,b]=path.front();
        float d=len(a-x,b-z), step=std::min(d,budget);
        if(d>.00001f) {
            float px=mix(x,a,step/d),pz=mix(z,b,step/d);
            if(!clear(x,z,px,pz)) { path.clear(); break; }
            heading=std::atan2(a-x,b-z); x=px; z=pz;
            budget-=step; advanced+=step;
        }
        if(d<=step||d<=.00001f) path.pop_front();
    }
    return advanced;
}
void sunMix(float* dest,unsigned a,unsigned b,float k,float gain=1) {
    for(int i=2;i>=0;i--,a>>=8,b>>=8) dest[i]=mix(float(a&255),float(b&255),k)*(gain/255);
}
}
SunState sunStateForHour(float hour) {
    SunState s;
    float day=ease(5,7,hour)*(1-ease(17.5f,19.5f,hour));
    s.night=1-day;
    s.elevation=std::max(.08f,std::sin((hour-6)*pi/12));
    // 与 Avenue 日光 [-8,15,8] 一致，傍晚降低高度、渐变色温。
    float height=mix(8,15,.65f*day+.35f*s.elevation), l=std::sqrt(128+sq(height));
    s.dir[0]=-8/l; s.dir[1]=height/l; s.dir[2]=8/l;
    sunMix(s.color,0xcdd4ff,0xffecd8,day,mix(.38f,.83f,day));
    sunMix(s.ambient,0x9c86c7,0xfffaf4,day,mix(.36f,.53f,day));
    sunMix(s.skyTop,0x35386d,0x91d8ff,day);
    sunMix(s.horizon,0x696296,0xffe4da,day);
    return s;
}

namespace {
using W = WorkKind;
W nextWork(const Plot& p) {
    if(p.kind<0) return W::Plant;
    if(!p.wet) return W::Water;
    return p.stage==4 ? W::Harvest : W::None;
}
int stage(const Plot& p) {
    if(p.kind<0) return 0;
    float t=p.wet?p.progress/crop(p).growSeconds:0;
    return t>=1 ? 4 : t>=.59f ? 3 : t>=.18f ? 2 : 1;
}
void add(int& n,int amount=1) { n=std::min(999999999,n+amount); }
}
FarmGame::FarmGame(uint64_t seed) : rng_(seed?uint32_t(seed^(seed>>32)):14723u) {
    // 各组和床位顺序与 v7 bedAt(i)/restoreGame 一致。首屏有葡萄架和两块空田。
    constexpr int first[]={0,1,-1,3,-1,5,6,7};
    constexpr int back[]={3,0,5,2,7,5,0,2,3}, near[]={5,7,4,5,0,6,5,7,4};
    plots.reserve(80);
    for(int i=0;i<10;i++) for(int k=0;k<8;k++) {
        auto [x,z]=fields[i]; Plot p{x+(k%4-1.5f)*1.62f,z+(k/4-.5f)*2.78f};
        if(i==0) p.kind=first[k];
        else if(k==i%4) p.kind=back[i-1];
        else if(k==4+(i+2)%4) p.kind=near[i-1];
        if(p.kind>=0) {
            p.wet=true;
            // v7: all pre-planted rows begin fully grown; new planting starts at stage one.
            p.progress=crop(p).growSeconds; p.stage=stage(p);
        }
        plots.push_back(p);
    }
    for(int i=0;i<8;i++) {
        Animal a{AnimalKind(i<3?0:i<5?1:i-3),spawn[i].first,spawn[i].second};
        a.heading=rand01()*2*pi; a.wanderIn=rand01()*3; a.walkPhase=rand01()*6;
        if(i<6) a.productIn=8+12*rand01();
        animals.push_back(a);
    }
    particles.reserve(240);
}
float FarmGame::rand01() { return std::generate_canonical<float,24>(rng_); }
void FarmGame::notice(const std::string& text) { toast=text; add(toastSeq); }
const char* FarmGame::seedLabel() const { return crops[seedIndex].label; }
void FarmGame::cycleSeed() {
    seedIndex=(seedIndex+1)%kCropCount; saveDirty=true;
    notice(std::string("种子：")+seedLabel()+(seedIndex==1?" · 自动搭架":""));
}
void FarmGame::grow(float dt) {
    for(auto& p:plots) if(p.kind>=0&&p.wet&&p.stage<4) {
        p.progress=std::min(crop(p).growSeconds,p.progress+dt);
        int s=stage(p);
        if(s!=p.stage) {
            p.stage=s; saveDirty=true;
            if(s==4&&p.byPlayer) notice(std::string(crop(p).label)+"成熟啦");
        }
    }
}
void FarmGame::produce(float dt) {
    for(auto& a:animals) {
        if(!a.productReady&&animalInfo(a.kind).everySeconds>0) {
            a.productIn=std::max(0.f,a.productIn-dt-.75f*std::min(dt,a.fed));
            if(a.productIn==0) { a.productReady=saveDirty=true; }
        }
        a.fed=std::max(0.f,a.fed-dt); a.eating=std::max(0.f,a.eating-dt);
    }
}
void FarmGame::earn(const char* label,int price,bool harvest,bool bot) {
    add(inventory[label]); add(coins,price);
    int& count=harvest?questHarvests:questCollects;
    if(++count>=3) {
        count=0; add(questTier); add(coins,harvest?30:20);
        notice(harvest?"任务完成 · 收获 3 次 +30 金币":"任务完成 · 收集 3 次 +20 金币");
    } else notice(std::string(bot?"TA ":"")+(harvest?"收获":"收集")+label+" +"+std::to_string(price)+" 金币");
}
bool FarmGame::locked(int index,bool livestock) const {
    auto busy=[&](W w,int i){ return w!=W::None&&(w>=W::Feed)==livestock&&jobs_[i].index==index; };
    return busy(playerWork,0)||busy(taWork,1);
}
void FarmGame::work(bool bot,W w,int index) {
    if(w==W::None||locked(index,w>=W::Feed)) return;
    auto& job=jobs_[bot]; job={index,bot?(index+seedTurn_*3)%8:seedIndex};
    if(bot&&w==W::Plant) seedTurn_=(seedTurn_+1)%8;
    float x=w>=W::Feed?animals[index].x:plots[index].x;
    float z=w>=W::Feed?animals[index].z:plots[index].z;
    if(bot) {
        taWork=w; taWorkT=0; taPose=w>=W::Feed?TaPose::Feed:TaPose::Farm;
        taHeading=std::atan2(x-taX,z-taZ);
    } else {
        playerWork=w; playerWorkT=0; playerMoving=false; vx_=vz_=0;
        playerHeading=std::atan2(x-playerX,z-playerZ);
    }
}
// 动画 48% 到达土面/动物，恰好提交一次；动作结束再解锁，避免双方重复领取。
void FarmGame::advanceWork(bool bot,float dt) {
    W& w=bot?taWork:playerWork; float& t=bot?taWorkT:playerWorkT;
    int i=jobs_[bot].index;
    float old=t;
    t+=dt/(w==W::Water?1.03f:w==W::Feed?1.18f:.76f);
    if(old<.48f&&t>=.48f) {
        saveDirty=true;
        if(w>=W::Feed) {
            auto& a=animals[i]; auto& info=animalInfo(a.kind);
            if(w==W::Feed) {
                a.fed=72; a.eating=1.8f;
                if(!bot) notice(std::string("喂好")+info.label+"啦");
                else fedMask_|=1<<i;
                burst(a.x,footHeight(a.x,a.z)+.42f,a.z,0xffc071,8);
            } else if(a.productReady) {
                a.productReady=false; a.productIn=info.everySeconds;
                earn(info.product,info.coins,false,bot);
                burst(a.x,footHeight(a.x,a.z)+1,a.z,0xff8fb8,15);
            }
        } else {
            auto& p=plots[i];
            if(w==W::Plant) {
                p.kind=jobs_[bot].seed; p.stage=1; p.wet=p.legacyPeach=false; p.progress=0;
                p.byPlayer=!bot;
                burst(p.x,.29f,p.z,0xe7ae78,8);
                if(!bot) notice(p.kind==1?"葡萄架搭好了 · 记得浇水":std::string("种下")+crop(p).label+" · 记得浇水");
            } else if(w==W::Water) {
                p.wet=true; p.progress=0;
                burst(p.x,.7f,p.z,0x89dff9,16);
                if(!bot) notice(std::string("浇好水啦 · ")+std::to_string(int(crop(p).growSeconds))+" 秒后成熟");
            } else if(w==W::Harvest) {
                auto& c=crop(p); earn(c.label,c.coins,true,bot);
                burst(p.x,.67f,p.z,0xffd166,18); p=Plot{p.x,p.z};
            }
        }
        if(bot) {
            tired_++; if(w<W::Feed) fieldsDone_++;
        }
    }
    if(t>=1) {
        if(bot) {
            taPose=TaPose::Stand; aim_=-1;
            wait_=w==W::Plant?.6f:.95f;
        }
        w=W::None; t=0; jobs_[bot]={};
    }
}
namespace {
enum Action { Bed=0, Sofa, Closet, TV, Enter, Exit=Enter+4, Stand, Stop };
}
FarmGame::Target FarmGame::target() const {
    if(playerWork!=W::None) return {"忙碌中"};
    if(!playerPath_.empty()) return {"停下",Stop};
    if(playerSleeping) return {"睡觉中"};
    if(playerSitting) return tvOn?Target{"站起",Stand}:Target{"开电视",TV};
    int room=roomIndex(playerX,playerZ);
    auto dist=[&](float x,float z){ return len(playerX-x,playerZ-z); };
    if(room>=0) {
        if(room==0) {
            int spot=-1;
            float d=std::min(1.58f,dist(rooms[0].x,rooms[0].z+.28f)+.15f);
            for(int i=0;i<4;i++) {
                float n=dist(front[i].first,front[i].second);
                if(n<d) { spot=i; d=n; }
            }
            if(spot==Bed) return {"睡觉",Bed};
            if(spot==Sofa) return {"坐沙发",Sofa};
            if(spot==Closet) return {wardrobeOpen?"关衣柜":"换装",Closet};
            if(spot==TV) return {tvOn?"关电视":"开电视",TV};
        }
        return {"出门",Exit};
    }
    for(int i=0;i<4;i++) if(dist(rooms[i].x,rooms[i].z+rooms[i].d)<2.3f)
        return {std::string("进")+rooms[i].label,Enter+i};
    int animal=-1,feed=-1; float best=2.3f,hungry=1.75f;
    for(int i=0;i<8;i++) {
        auto& a=animals[i]; float n=dist(a.x,a.z);
        if(n>=best||locked(i,true)||!clear(playerX,playerZ,a.x,a.z)) continue;
        if(a.productReady) { best=n; animal=i; }
        else if(a.fed<=0&&n<hungry) { hungry=n; feed=i; }
    }
    if(animal>=0) return {std::string("收集")+animalInfo(animals[animal].kind).product,animal,W::Collect};
    int plot=-1; best=2.08f;
    for(int i=0;i<80;i++) {
        auto& p=plots[i]; float n=dist(p.x,p.z);
        if(n<best&&std::abs(p.x-playerX)<1.721f&&std::abs(p.z-playerZ)<1.97f) { plot=i; best=n; }
    }
    if(plot>=0) {
        if(locked(plot,false)) return {"TA 照料中"};
        auto& p=plots[plot]; W w=nextWork(p);
        if(w==W::Plant) return {seedIndex==1?"种葡萄·搭架":std::string("种")+seedLabel(),plot,w};
        if(w==W::Water) return {"浇水",plot,w};
        if(w==W::Harvest) return {std::string("收获")+crop(p).label,plot,w};
        return {std::to_string(int(std::ceil(crop(p).growSeconds-p.progress)))+" 秒成熟"};
    }
    if(feed>=0) return {std::string("喂")+animalInfo(animals[feed].kind).label,feed,W::Feed};
    return {""};
}
std::string FarmGame::contextAction() const { return target().label; }

void FarmGame::interact() {
    Target a=target();
    if(a.id<0) { if(!a.label.empty()) notice(a.label); return; }
    vista=false;
    if(a.job!=W::None) { work(false,a.job,a.id); return; }
    if(a.id==Stop) { playerPath_.clear(); rest_[0]={}; return; }
    if(a.id==Stand) { rest_[0].leaving=true; return; }
    if(a.id==Closet) {
        wardrobeOpen=!wardrobeOpen; saveDirty=true;
        if(wardrobeOpen) outfit=(outfit+1)%kOutfitCount;
        notice(wardrobeOpen?"换了一身新衣服":"关上衣柜"); return;
    }
    if(a.id==TV) { tvOn=!tvOn; saveDirty=true; notice(tvOn?"正在播农场频道":"电视关啦"); return; }
    if(a.id==Bed||a.id==Sofa) {
        auto [x,z]=front[a.id];
        playerPath_=route(playerX,playerZ,x,z);
        if(!playerPath_.empty()) rest_[0]={a.id==Bed,false,a.id==Bed?2.6f:1e6f};
    } else {
        auto& r=rooms[a.id==Exit?roomIndex(playerX,playerZ):a.id-Enter];
        playerPath_=route(playerX,playerZ,r.x,r.z+(a.id==Exit?r.d+1.15f:.28f));
    }
    if(playerPath_.empty()) notice("换个位置再试试");
    vx_=vz_=0;
}
void FarmGame::startRest(bool bot,bool bed) {
    // 必须先沿可行路到达家具前方，再以过渡曲线移到坐垫/床垫。
    auto& r=rest_[bot];
    r={bed,false,bot?(bed?24.f:11.f):(bed?2.6f:1e6f)};
    if(bot) {
        taHeading=0; taPose=bed?TaPose::Sleep:TaPose::Sit; taPath_.clear();
    } else {
        playerSleeping=bed; playerSitting=!bed; playerHeading=0; playerMoving=false;
        if(!bed) notice("坐下休息一会儿");
    }
}
bool FarmGame::resting(bool bot,float dt) {
    auto& r=rest_[bot]; if(r.stay<=0) return false;
    int seat=r.bed?Bed:Sofa;
    float& t=bot?taPoseBlend:playerPoseBlend;
    t=std::clamp(t+(r.leaving?-dt:dt)*1.32f,0.f,1.f);
    auto [x,z]=front[seat]; auto [a,b]=seats[seat];
    x=mix(x,a,ease(0,1,t)); z=mix(z,b,ease(0,1,t));
    if(bot) { taX=x; taZ=z; } else { playerX=x; playerZ=z; }
    if(t>=1&&!r.leaving) {
        if(!bot||!r.bed||(hour>=6&&hour<19)) r.stay=std::max(.001f,r.stay-dt);
        if(r.stay<=.001f) {
            r.leaving=true;
            if(!bot&&r.bed) {
                add(day); hour=7; grow(30); produce(90); saveDirty=true;
                if(taPose==TaPose::Sleep) rest_[1].leaving=true;
                notice("睡醒啦 · 第 "+std::to_string(day)+" 天");
            }
        }
    }
    if(t==0&&r.leaving) {
        r={};
        if(bot) { taPose=TaPose::Stand; tired_=0; if(goal_==Goal::Sit||goal_==Goal::Sleep) setGoal(Goal::Auto); }
        else playerSleeping=playerSitting=false;
    }
    return true;
}
namespace {
// 位移每步不超过 4cm。碰壁尝试切向分量，不能让被挡的法向速度不断累积。
void slide(float& x,float& z,float& vx,float& vz,float dt) {
    int n=1+int(len(vx,vz)*dt/.04f); float h=dt/n;
    for(int i=0;i<n;i++) {
        float a=x+h*vx,b=z+h*vz;
        if(walk(a,b)) { x=a; z=b; continue; }
        bool hx=a!=x&&walk(a,z), hz=b!=z&&walk(x,b);
        if(hx&&(!hz||std::abs(vx)>std::abs(vz))) { x=a; vz=0; }
        else if(hz) { z=b; vx=0; }
        else { vx=vz=0; return; }
    }
}
}
void FarmGame::updatePlayer(float dt,float mx,float mz) {
    playerMoving=false;
    if(playerWork!=W::None) { advanceWork(false,dt); return; }
    float mag=len(mx,mz);
    if(mag>.03f) {
        if(!playerPath_.empty()) { playerPath_.clear(); rest_[0]={}; }
        if(playerSitting) rest_[0].leaving=true;
    }
    if((playerSitting||playerSleeping)&&resting(false,dt)) return;
    float d=0;
    if(!playerPath_.empty()) {
        d=follow(playerPath_,playerX,playerZ,playerHeading,4.6f*dt);
        if(playerPath_.empty()&&rest_[0].stay>0) {
            auto [x,z]=front[rest_[0].bed?Bed:Sofa];
            if(len(playerX-x,playerZ-z)<.02f) { startRest(false,rest_[0].bed); return; }
            rest_[0]={};
        }
    } else {
        float speed=mag>.03f?3.8f/std::max(1.f,mag):0;
        float k=1-std::exp(-dt*(speed==0?12.f:vx_*mx+vz_*mz<0?20.f:15.f));
        vx_=mix(vx_,mx*speed,k); vz_=mix(vz_,mz*speed,k);
        if(len(vx_,vz_)<.025f) { vx_=vz_=0; return; }
        float x=playerX,z=playerZ;
        slide(playerX,playerZ,vx_,vz_,dt);
        d=len(playerX-x,playerZ-z);
        if(d>.00005f) playerHeading=std::atan2(playerX-x,playerZ-z);
    }
    playerMoving=d>.00005f; playerWalkPhase+=4.2f*d;
}

void FarmGame::setGoal(Goal g) {
    if(rest_[1].stay>0) rest_[1].leaving=true;
    else taPose=TaPose::Stand;
    goal_=g; taPath_.clear(); aim_=-1; wait_=replan_=goalTime_=0;
    // 收到新指令可中断动作；接触帧前不结算，接触帧后不回滚。
    taWork=W::None; taWorkT=0; jobs_[1]={};
    if(g==Goal::Farm) fieldsDone_=0;
    if(g==Goal::Feed) fedMask_=0;
}
void FarmGame::taMoveTo(double x,double z) {
    if(!std::isfinite(x)||!std::isfinite(z)) return;
    auto [a,b]=collide(float(std::clamp(x,-34.,34.)),float(std::clamp(z,-30.,30.)),.28f);
    Point start=rest_[1].stay>0?front[rest_[1].bed?Bed:Sofa]:Point{taX,taZ};
    auto path=route(start.first,start.second,a,b);
    if(!path.empty()) { setGoal(Goal::Move); taPath_=std::move(path); }
}
void FarmGame::taAction(const std::string& a) {
    if(a=="vista") { vista=!vista; return; }
    if(a=="listen") { pause_=std::max(pause_,3.4f); return; }
    if(a=="home") { taMoveTo(rooms[0].x,rooms[0].z+.28f); return; }
    if(a=="farm") setGoal(Goal::Farm);
    else if(a=="feed") setGoal(Goal::Feed);
    else if(a=="follow") setGoal(Goal::Follow);
    else if(a=="sit"||a=="sleep") {
        auto g=a=="sit"?Goal::Sit:Goal::Sleep;
        if(goal_!=g) setGoal(g);
    } else if(a=="idle") { setGoal(Goal::Idle); wait_=8; }
}
void FarmGame::choosePlot() {
    // 前排留给玩家，后排共享；不抢玩家已种的作物或正在操作的垄。
    float score=1e6f;
    for(int i=0;i<80;i++) {
        auto& p=plots[i]; W w=nextWork(p);
        if(i%8>=4||p.byPlayer||w==W::None||locked(i,false)||len(p.x-playerX,p.z-playerZ)<1.6f) continue;
        float cost=len(p.x-taX,p.z+1.25f-taZ)+(w==W::Water?0:w==W::Plant?1.6f:3.f);
        if(cost<score) { score=cost; aim_=i; }
    }
    if(aim_<0) { setGoal(Goal::Feed); return; }
    auto& p=plots[aim_];
    taPath_=route(taX,taZ,p.x,p.z+1.25f);
    if(taPath_.empty()) { aim_=-1; wait_=1; }
}
void FarmGame::chooseAnimal() {
    float score=1e6f;
    for(int i=0;i<8;i++) {
        auto& a=animals[i];
        bool hungry=!(fedMask_&(1<<i))&&a.fed<=0;
        if((!hungry&&!a.productReady)||locked(i,true)) continue;
        float d=len(a.x-taX,a.z-taZ);
        if(d<score) { score=d; aim_=i; }
    }
    if(aim_<0) { setGoal(Goal::Farm); wait_=.7f; }
}
void FarmGame::updateTa(float dt) {
    if(resting(true,dt)) return;
    if(pause_>0||taSpeaking) {
        pause_=std::max(0.f,pause_-dt);
        if(taWork==W::None) { taPose=TaPose::Stand; taHeading=std::atan2(playerX-taX,playerZ-taZ); }
        return;
    }
    if(taWork!=W::None) { advanceWork(true,dt); return; }
    taPose=TaPose::Stand;
    if((wait_-=dt)>0) return;
    replan_-=dt; goalTime_+=dt;
    if(goal_==Goal::Idle) setGoal(Goal::Auto);
    bool night=hour>=19||hour<6;
    if(goal_==Goal::Auto||goal_==Goal::Farm||goal_==Goal::Feed) {
        if(night) setGoal(Goal::Sleep);
        else if(tired_>=22) setGoal(Goal::Sit);
        else if(goal_==Goal::Auto) setGoal(Goal::Farm);
        else if(goal_==Goal::Farm&&fieldsDone_>=6) setGoal(Goal::Feed);
    }
    if(goal_==Goal::Follow) {
        float d=len(playerX-taX,playerZ-taZ);
        if(d<1.65f&&roomIndex(taX,taZ)==roomIndex(playerX,playerZ)) {
            taPath_.clear(); taHeading=std::atan2(playerX-taX,playerZ-taZ); return;
        }
        if(replan_<=0) {
            Point t=(playerSleeping||playerSitting)?front[playerSleeping?Bed:Sofa]:Point{playerX,playerZ};
            taPath_=route(taX,taZ,t.first,t.second); replan_=.4f;
        }
    }
    if(goal_==Goal::Farm) {
        if(aim_<0) choosePlot();
        if(aim_<0) return;
        auto& p=plots[aim_];
        if(p.byPlayer||locked(aim_,false)||nextWork(p)==W::None||len(p.x-playerX,p.z-playerZ)<1.45f) {
            aim_=-1; taPath_.clear(); return;
        }
        if(taPath_.empty()) {
            if(len(taX-p.x,taZ-p.z)<1.42f) work(true,nextWork(p),aim_);
            else aim_=-1;
            return;
        }
    }
    if(goal_==Goal::Feed) {
        if(aim_<0) chooseAnimal();
        if(aim_<0) return;
        auto& a=animals[aim_]; float dx=taX-a.x,dz=taZ-a.z,d=len(dx,dz);
        bool hungry=a.fed<=0&&!(fedMask_&(1<<aim_));
        if(locked(aim_,true)||(!hungry&&!a.productReady)) { taPath_.clear(); aim_=-1; return; }
        if(d<1.35f&&clear(taX,taZ,a.x,a.z)) {
            taPath_.clear(); work(true,hungry?W::Feed:W::Collect,aim_); return;
        }
        if(taPath_.empty()||(replan_<=0&&len(taPath_.back().first-a.x,taPath_.back().second-a.z)>1.35f)) {
            float k=.92f/std::max(1.f,d),x=a.x+dx*k,z=a.z+dz*k;
            if(!clear(a.x,a.z,x,z)) { x=a.x; z=a.z; }
            taPath_=route(taX,taZ,x,z); replan_=.8f;
            if(taPath_.empty()) { aim_=-1; wait_=.6f; }
        }
    }
    if(goal_==Goal::Sit||goal_==Goal::Sleep) {
        auto [x,z]=front[goal_==Goal::Sleep?Bed:Sofa];
        if(len(taX-x,taZ-z)<.02f) { startRest(true,goal_==Goal::Sleep); return; }
        if(taPath_.empty()) {
            taPath_=route(taX,taZ,x,z);
            if(taPath_.empty()) wait_=1;
        }
    }
    float advanced=follow(taPath_,taX,taZ,taHeading,dt*(goal_==Goal::Follow?4.6f:goal_==Goal::Farm?1.9f:3.25f));
    if(advanced>.00001f) { taWalkPhase+=advanced*4.2f; taPose=TaPose::Walk; }
    if(goal_==Goal::Move&&taPath_.empty()) { setGoal(Goal::Idle); wait_=7; }
}
void FarmGame::updateAnimals(float dt) {
    for(int i=0;i<8;i++) {
        auto& a=animals[i]; a.moving=false;
        if(a.eating>0||locked(i,true)) continue;
        float step=0;
        if(i>=6) {
            // 两只跟宠从身后两侧跟随，绕栅栏和家具也走寻路图，不能直接拉回身边。
            auto& path=petPaths_[i-6];
            a.wanderIn-=dt;
            if(a.wanderIn<=0) {
                float side=i==6?.7f:-.6f,back=i==6?1.7f:1.25f;
                float s=std::sin(playerHeading),c=std::cos(playerHeading);
                Point base=playerSleeping||playerSitting?front[playerSleeping?Bed:Sofa]:Point{playerX,playerZ};
                auto [x,z]=base; float tx=x-back*s+side*c,tz=z-back*c-side*s;
                if(!clear(x,z,tx,tz)) { tx=x; tz=z; }
                a.wanderIn=.3f;
                if(len(tx-a.x,tz-a.z)<.35f) path.clear();
                else if(path.empty()||len(tx-path.back().first,tz-path.back().second)>.36f) path=route(a.x,a.z,tx,tz);
            }
            if(!path.empty()) {
                float d=len(path.back().first-a.x,path.back().second-a.z);
                step=follow(path,a.x,a.z,a.heading,dt*std::clamp(d*1.6f,.82f,4.7f));
            }
        } else {
            // 畜栏动物围绕各自出生点觅食；靠近准备投喂的 TA 时主动等待。
            if(goal_==Goal::Feed&&aim_==i&&len(a.x-taX,a.z-taZ)<2.2f) continue;
            if((a.wanderIn-=dt)<0) { a.wanderIn=2.9f+rand01()*4; a.heading=rand01()*2*pi; }
            if(a.wanderIn>2.2f) {
                step=dt*(i<3?.74f:i<5?.58f:.49f);
                float x=a.x+std::sin(a.heading)*step,z=a.z+std::cos(a.heading)*step;
                if(std::abs(x-spawn[i].first)<2.6f&&std::abs(z-spawn[i].second)<1.8f&&walk(x,z)) { a.x=x; a.z=z; }
                else { a.wanderIn=.8f; step=0; }
            }
        }
        a.moving=step>0; a.walkPhase+=step*5;
    }
}
void FarmGame::burst(float x,float y,float z,uint32_t color,int count) {
    bool water=color==0x89dff9;
    while(count-->0&&particles.size()<240) {
        float a=2*pi*rand01(),speed=.25f+rand01()*(water?.6f:1.1f);
        float life=water?.54f:.67f+rand01()*.47f;
        particles.push_back({x,y,z,std::sin(a)*speed,(water?.4f:2.f)+rand01()*1.4f,
            std::cos(a)*speed,life,life,.045f+rand01()*.06f,color,-7.5f});
    }
}
void FarmGame::updateParticles(float dt) {
    for(auto& p:particles) {
        p.life-=dt; p.vy+=p.gravity*dt; p.x+=p.vx*dt; p.y+=p.vy*dt; p.z+=p.vz*dt;
        if(p.y<.08f) p.life=0;
    }
    particles.erase(std::remove_if(particles.begin(),particles.end(),[](auto& p){ return p.life<=0; }),particles.end());
    if((particlesIn_-=dt)>0||particles.size()>=175) return;
    particlesIn_=.15f;
    bool night=hour<5.5f||hour>18.5f;
    float x=playerX+22*rand01()-11,z=playerZ+22*rand01()-11;
    if(roomIndex(x,z)>=0||roomIndex(playerX,playerZ)>=0) return;
    float y=footHeight(x,z)+(night?.65f+rand01()*1.6f:3.5f+rand01()*2);
    particles.push_back({x,y,z,(rand01()-.5f)*.7f,night?(rand01()-.5f)*.25f:-.48f,
        (rand01()-.5f)*.7f,6,6,night?.06f:.09f,night?0xffe98au:0xffb3c8u,0});
}

namespace {
// 不按字节裁字。丢弃非法序列（含孤立代理项），不把语音和气泡交给两套规则处理。
std::u32string decode(std::string_view in) {
    std::u32string out;
    for(size_t i=0;i<in.size()&&i<16384;) {
        unsigned c=(unsigned char)in[i++];
        if(c<128) { out+=char32_t(c); continue; }
        if(c<194||c>244) continue;
        unsigned n=c<224?1:c<240?2:3, cp=c&(127u>>(n+1));
        if(i+n>in.size()) break;
        bool valid=true;
        for(unsigned j=0;j<n;j++) {
            unsigned b=(unsigned char)in[i+j];
            if((b&192)!=128) { valid=false; break; }
            cp=(cp<<6)|(b&63);
        }
        if(!valid) continue;
        i+=n;
        if((n==2&&cp<2048)||(n==3&&cp<65536)||cp>0x10ffff||(cp>=0xd800&&cp<=0xdfff)) continue;
        out+=char32_t(cp);
    }
    return out;
}
void encode(std::string& s,char32_t cp) {
    if(cp<128) { s+=char(cp); return; }
    unsigned n=cp<2048?1:cp<65536?2:3;
    s+=char((n==1?192:n==2?224:240)|(cp>>(6*n)));
    while(n) { --n; s+=char(128|((cp>>(n*6))&63)); }
}
using Text=std::u32string;
bool in(char32_t c,std::u32string_view set) { return set.find(c)!=Text::npos; }
bool narrative(const Text& t) {
    if(t.empty()) return true;
    for(auto w:{U"旁白",U"动作",U"内心",U"神态",U"场景",U"叙述",U"心理",U"语气",U"心声"})
        if(t.find(w)==0) return true;
    for(auto w:{U"笑了笑",U"看着你",U"看向你",U"望着你",U"抬起",U"抬头",U"点点头",U"点了点头",U"挥手",
                U"伸手",U"说完",U"轻声",U"低声",U"温柔地",U"小声",U"说道",U"走近",U"走到你",U"走过来",
                U"走过去",U"拿起",U"弯腰",U"提起",U"勾起",U"眼神",U"眼眸",U"嘴角",U"脸上",U"转身",U"微笑",
                U"眨了眨",U"摸了摸",U"笑着",U"笑道",U"缓缓",U"轻轻",U"悄悄地",U"凑近",U"摇了摇",U"停下手",
                U"阳光洒",U"微风拂",U"身影",U"脚步",U"神情",U"宠溺",U"嗓音",U"声音里",U"笑意"})
        if(t.find(w)!=Text::npos) return true;
    return false;
}
std::string speech(std::string_view raw) {
    Text src=decode(raw), plain, stack;
    std::u32string_view opens=U"（(【[〔｛{<〈［", closes=U"）)】]〕｝}>〉］";
    for(size_t i=0;i<src.size();i++) {
        char32_t c=src[i];
        if(c==U'*'||c==U'＊'||c==U'`'||c==U'_') {
            while(i+1<src.size()&&src[i+1]==c) ++i;
            if(!stack.empty()&&stack.back()==c) stack.pop_back();
            else if(stack.empty()) stack+=c;
            continue;
        }
        auto pos=opens.find(c);
        if(pos!=Text::npos) { stack+=closes[pos]; continue; }
        if(!stack.empty()) { if(stack.back()==c) stack.pop_back(); continue; }
        if(in(c,closes)||in(c,U"#~|\\\u200b\ufeff")||(c<32&&c!='\n'&&c!='\r')) continue;
        plain+=c;
    }
    std::u32string_view quotes=U"“「『\"", ends=U"”」』\"";
    auto a=plain.find_first_of(quotes);
    if(a!=Text::npos) {
        auto b=plain.find(ends[quotes.find(plain[a])],a+1);
        if(b!=Text::npos&&b>a+1) plain=plain.substr(a+1,b-a-1);
    }
    Text line,chunk;
    plain+=U'\n';
    for(char32_t c:plain) {
        if(in(c,U"“”「」『』\"")) continue;
        if(in(c,U"：:")) { chunk.clear(); line.clear(); continue; }
        if(in(c,U" ，、。？！!?；;…,.\r\n　")) {
            if(c==' '||c==U'　') { if(!chunk.empty()&&chunk.back()!=' ') chunk+=' '; continue; }
            bool more=in(c,U"，、,");
            if(!narrative(chunk)) {
                line+=chunk;
                if(c!='\n'&&c!='\r') line+=c;
            }
            chunk.clear();
            if(!more&&!line.empty()) break;
        } else chunk+=c;
    }
    if(line.size()>30) {
        auto cut=line.find_last_of(U"，、, ",29);
        if(cut!=Text::npos&&cut>=8) line.resize(cut);
        else { line.resize(29); line+=U'…'; }
    }
    while(!line.empty()&&in(line.back(),U"，、, ")) line.pop_back();
    std::string out;
    for(char32_t c:line) encode(out,c);
    return out;
}
}
int64_t nowMsSteady() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
bool FarmGame::bubbleActive(int64_t now) const { return !taBubble.empty()&&now<taBubbleUntilMs; }
void FarmGame::taSay(const std::string& text) {
    auto line=speech(text); if(line.empty()) return;
    if(bubbleActive(nowMsSteady())) {
        if(bubbleQueue_.size()>=3) bubbleQueue_.pop_front();
        bubbleQueue_.push_back(line); return;
    }
    taBubble=line; taBubbleUntilMs=nowMsSteady()+2450+int(decode(line).size())*108;
    pause_=std::max(pause_,2.65f);
}

bool FarmGame::update(float dt,float mx,float mz) {
    if(!std::isfinite(dt)||dt<=0) return false;
    if(!std::isfinite(mx)||!std::isfinite(mz)) mx=mz=0;
    mx=std::clamp(mx,-1.f,1.f); mz=std::clamp(mz,-1.f,1.f);
    bool entered=false;
    // 恢复前台不补算长时间卡顿；30Hz 以上直接一步，低帧拆步。
    dt=std::min(1.f,dt); int count=int(std::ceil(dt*30)); float h=dt/count;
    for(int i=0;i<count;i++) {
        hour+=h*(24.f/480);
        if(hour>=24) { hour-=24; add(day); saveDirty=true; }
        grow(h); produce(h); updatePlayer(h,mx,mz);
        cooldown_-=h;
        bool close=len(playerX-taX,playerZ-taZ)<(nearTa?3.55f:3.2f)&&roomIndex(playerX,playerZ)==roomIndex(taX,taZ);
        if(close&&!nearTa&&cooldown_<=0) {
            entered=true; cooldown_=25; pause_=std::max(pause_,2.25f);
        }
        nearTa=close;
        updateTa(h); updateAnimals(h); updateParticles(h);
    }
    if((saveTimer_+=dt)>=15) { saveDirty=true; saveTimer_=0; }
    if(!taBubble.empty()&&!bubbleActive(nowMsSteady())) {
        taBubble.clear();
        if(!bubbleQueue_.empty()) { auto line=bubbleQueue_.front(); bubbleQueue_.pop_front(); taSay(line); }
    }
    return entered;
}

namespace {
// 小型有界 JSON 读取器，按对象作用域取字段，损坏的数组不得串读到后续动物或库存。
using View=std::string_view;
std::string quote(View text) {
    std::string s="\"";
    for(unsigned char c:text) {
        if(c<32) continue;
        if(c=='"'||c=='\\') s+='\\';
        s+=char(c);
    }
    return s+'"';
}
struct Json {
    std::map<std::string,Json> obj;
    std::vector<Json> items;
    std::string str;
    double val=0;
    char type=0;
    const Json& operator[](const char* k) const {
        static const Json none;
        auto i=obj.find(k); return i==obj.end()?none:i->second;
    }
    float number(float d,float lo,float hi) const { return type=='n'?float(std::clamp(val,double(lo),double(hi))):d; }
    int count(int d=0) const { return type=='n'?int(std::clamp(val,0.,999999999.)):d; }
    bool yes(bool d=false) const { return type=='b'||type=='n'?val!=0:d; }
};
struct Reader {
    View src;
    bool take(char c) {
        while(!src.empty()&&static_cast<unsigned char>(src.front())<=32) src.remove_prefix(1);
        if(src.empty()||src.front()!=c) return false;
        src.remove_prefix(1); return true;
    }
    bool string(std::string& s) {
        if(!take('"')) return false;
        while(!src.empty()) {
            char c=src.front(); src.remove_prefix(1);
            if(c=='"') return true;
            if(c=='\\') {
                if(src.empty()) return false;
                c=src.front(); src.remove_prefix(1);
                if(c=='u') {
                    char32_t code=0;
                    for(int i=0;i<4;i++) {
                        if(src.empty()) return false;
                        int a=src.front(); src.remove_prefix(1);
                        if(a>='A'&&a<='F') a+=32;
                        if(a>='0'&&a<='9') a-='0';
                        else if(a>='a'&&a<='f') a-='a'-10;
                        else return false;
                        code=code*16+unsigned(a);
                    }
                    if(code>=32&&(code<0xd800||code>0xdfff)) encode(s,code);
                    continue;
                }
            }
            if((unsigned char)c<32) return false;
            s+=c;
        }
        return false;
    }
    bool read(Json& v,int depth=0) {
        if(depth>12) return false;
        if(take('{')) {
            v.type='{'; if(take('}')) return true;
            do {
                std::string k;
                if(!string(k)||!take(':')||!read(v.obj[k],depth+1)) return false;
            } while(take(','));
            return take('}');
        }
        if(take('[')) {
            v.type='['; if(take(']')) return true;
            do { if(!read(v.items.emplace_back(),depth+1)) return false; } while(take(','));
            return take(']');
        }
        if(!src.empty()&&src.front()=='"') { v.type='s'; return string(v.str); }
        size_t n=src.find_first_of(",]} \t\r\n");
        std::string word(src.substr(0,n)); src.remove_prefix(word.size());
        if(word=="null") { v.type='0'; return true; }
        if(word=="true"||word=="false") { v.type='b'; v.val=word=="true"; return true; }
        std::istringstream is(word); is.imbue(std::locale::classic()); v.type='n';
        return bool(is>>v.val)&&is.eof()&&std::isfinite(v.val);
    }
};
}
std::string FarmGame::taStateJson() const {
    std::ostringstream out; out.imbue(std::locale::classic());
    out<<"{\"x\":"<<taX<<",\"z\":"<<taZ<<",\"action\":\""<<taPoseName(taPose)<<"\",\"coins\":"<<coins
       <<",\"day\":"<<day<<",\"hour\":"<<hour<<",\"room\":"<<roomIndex(taX,taZ)<<",\"work\":"<<int(taWork)<<'}';
    return out.str();
}
std::string FarmGame::toSaveJson() const {
    std::ostringstream out; out.imbue(std::locale::classic());
    out.precision(std::numeric_limits<float>::max_digits10); out<<std::boolalpha;
    // 家具过渡和半完成任务不持久化；恢复时站在交互点，实际变更已按接触帧写入。
    Point p=playerSitting||playerSleeping?front[playerSleeping?Bed:Sofa]:Point{playerX,playerZ};
    Point t=rest_[1].stay>0?front[rest_[1].bed?Bed:Sofa]:Point{taX,taZ};
    out<<"{\"v\":3,\"coins\":"<<coins<<",\"day\":"<<day<<",\"hour\":"<<hour<<",\"outfit\":"<<outfit
       <<",\"tvOn\":"<<tvOn<<",\"wardrobeOpen\":"<<wardrobeOpen<<",\"seed\":"<<seedIndex
       <<",\"playerX\":"<<p.first<<",\"playerZ\":"<<p.second<<",\"taX\":"<<t.first<<",\"taZ\":"<<t.second
       <<",\"playerHeading\":"<<playerHeading<<",\"taHeading\":"<<taHeading
       <<",\"questHarvests\":"<<questHarvests<<",\"questCollects\":"<<questCollects<<",\"questTier\":"<<questTier
       <<",\"plots\":[";
    bool comma=false;
    for(auto& q:plots) {
        if(comma) out<<',';
        comma=true;
        out<<"{\"kind\":"<<(q.kind<0?"null":quote(crop(q).name))<<",\"stage\":"<<q.stage
           <<",\"progress\":"<<q.progress<<",\"wet\":"<<q.wet<<",\"mine\":"<<q.byPlayer<<'}';
    }
    out<<"],\"animals\":["; comma=false;
    for(auto& a:animals) {
        if(comma) out<<',';
        comma=true;
        out<<"{\"ready\":"<<a.productReady<<",\"in\":"<<a.productIn<<",\"fed\":"<<a.fed
           <<",\"x\":"<<a.x<<",\"z\":"<<a.z<<'}';
    }
    out<<"],\"inventory\":{"; comma=false;
    for(auto& kv:inventory) {
        if(comma) out<<',';
        comma=true; out<<quote(kv.first)<<':'<<kv.second;
    }
    out<<"}}"; return out.str();
}
void FarmGame::loadSaveJson(const std::string& raw) {
    if(raw.empty()||raw.size()>262144) return;
    Json root; Reader reader{raw};
    if(!reader.read(root)||root.type!='{'||reader.src.find_first_not_of(" \r\t\n")!=View::npos) return;
    FarmGame f(rng_());
    auto number=[&](const char* key,float def) { return root[key].number(def,-40,40); };
    int v=root["v"].count();
    f.coins=root["coins"].count(f.coins); f.day=std::max(1,root["day"].count(1));
    auto& saved=root["plots"].items;
    bool web=v<2&&(saved.size()==8||saved.size()==80)&&root["pack"].items.size()==8;
    if(v>=2) {
        f.hour=root["hour"].number(f.hour,0,23.99999f);
        f.outfit=std::min(kOutfitCount-1,root["outfit"].count());
        f.wardrobeOpen=root["wardrobeOpen"].yes(); f.tvOn=root["tvOn"].yes();
        auto p=collide(number("playerX",f.playerX),number("playerZ",f.playerZ),.28f);
        auto t=collide(number("taX",f.taX),number("taZ",f.taZ),.28f);
        f.playerX=p.first; f.playerZ=p.second; f.taX=t.first; f.taZ=t.second;
        f.playerHeading=number("playerHeading",f.playerHeading); f.taHeading=number("taHeading",f.taHeading);
        f.questHarvests=root["questHarvests"].count()%3; f.questCollects=root["questCollects"].count()%3;
        f.questTier=root["questTier"].count();
        for(auto& kv:root["inventory"].obj) if(kv.first.size()<=96) f.inventory[kv.first]=kv.second.count();
        auto& list=root["animals"].items;
        for(size_t i=0;i<std::min(f.animals.size(),list.size());i++) {
            auto& a=f.animals[i]; auto& data=list[i];
            if(i<6) {
                a.productReady=data["ready"].yes(); a.productIn=data["in"].number(a.productIn,0,180);
            }
            a.fed=data["fed"].number(0,0,72);
            float x=data["x"].number(a.x,-35,35),z=data["z"].number(a.z,-31,31);
            if(walk(x,z)&&(i>=6||(std::abs(a.x-x)<2.61f&&std::abs(a.z-z)<1.81f))) { a.x=x; a.z=z; }
        }
    } else if(web) {
        if(root["night"].yes()) f.hour=21;
        for(int i=0;i<8;i++) f.inventory[crops[i].label]=root["pack"].items[i].count();
    }
    if(v>=2||web) {
        f.seedIndex=std::min(7,root["seed"].count(4));
        // 老版 12 垄 + 4 葡萄依次并入前 16 垄。旧作物不交给自动助手采走。
        for(size_t i=0;i<std::min(saved.size(),f.plots.size());i++) {
            auto& p=f.plots[i]; auto& row=saved[i]; auto& kind=row["kind"];
            if(row.type!='{') continue;
            p=Plot{p.x,p.z};
            if(web&&kind.type=='n'&&kind.val>=0&&kind.val<8) p.kind=int(kind.val);
            for(int k=0;k<kCropCount;k++) if(kind.str==crops[k].name) p.kind=k;
            // v7 的八种模型没有桃子，沿用红果模型，但采收名、库存和售价仍是桃子。
            if(kind.str=="PEACH") { p.kind=int(CropKind::Tomato); p.legacyPeach=true; }
            if(p.kind<0) continue;
            int s=row["stage"].count(); float end=crop(p).growSeconds;
            p.wet=row["wet"].yes(s>=2); p.progress=row["progress"].number(0,0,end);
            p.byPlayer=row["mine"].yes(v<3);
            if(web) {
                p.byPlayer=row["owner"].str!="bot"; p.wet=row["watered"].yes();
                double ms=std::chrono::duration<double,std::milli>(std::chrono::system_clock::now().time_since_epoch()).count();
                if(p.wet) p.progress=float(std::clamp((ms-row["watered"].val)*.001,0.,double(end)));
            } else if(v==2&&s==2) {
                float old=kind.str=="GRAPE"?100:kind.str=="CORN"?70:kind.str=="SUNFLOWER"?60:p.legacyPeach?90:45;
                float secs=row["progress"].number(0,0,old);
                p.progress=end*(secs<=1?secs:secs/old);
            } else if(s>=(v==2?3:4)) { p.wet=true; p.progress=end; }
            p.stage=stage(p);
        }
    }
    f.saveDirty=v<3;
    *this=std::move(f);
}
} // namespace peachfarm

namespace {
int copyOut(const std::string& s,char* dst,int cap) {
    int n=int(s.size());
    if(dst&&cap>n) std::memcpy(dst,s.c_str(),s.size()+1);
    return n;
}
}
extern "C" {
PfGame* pf_create(uint64_t seed) { return new PfGame(seed); }
void pf_destroy(PfGame* g) { delete g; }
void pf_load_save(PfGame* g,const char* json) { if(g&&json) { g->game.loadSaveJson(json); g->hud.bubbleVisible=0; } }
int pf_save_json(PfGame* g,char* b,int cap) { return g?copyOut(g->game.toSaveJson(),b,cap):0; }
int pf_ta_state_json(PfGame* g,char* b,int cap) { return g?copyOut(g->game.taStateJson(),b,cap):0; }
int pf_save_dirty(PfGame* g) { return g&&g->game.saveDirty; }
void pf_clear_save_dirty(PfGame* g) { if(g) g->game.saveDirty=false; }
void pf_interact(PfGame* g) { if(g) g->game.interact(); }
void pf_cycle_seed(PfGame* g) { if(g) g->game.cycleSeed(); }
void pf_ta_say(PfGame* g,const char* text) { if(g&&text) g->game.taSay(text); }
void pf_ta_move_to(PfGame* g,double x,double z) { if(g) g->game.taMoveTo(x,z); }
void pf_ta_action(PfGame* g,const char* action) { if(g&&action) g->game.taAction(action); }
void pf_set_ta_speaking(PfGame* g,int on) { if(g) g->game.taSpeaking=on!=0; }
int pf_short_speech(const char* input,char* out,int cap) {
    return copyOut(peachfarm::speech(input?input:""),out,cap);
}
int pf_update(PfGame* g,float dt,float x,float z) { return g&&g->game.update(dt,x,z); }
int pf_hud_text(PfGame* g,int which,char* b,int cap) {
    if(!g) return 0;
    auto& s=g->game;
    switch(which) {
        case 0: return copyOut(s.contextAction(),b,cap);
        case 1: return copyOut(s.seedLabel(),b,cap);
        case 2: return copyOut(s.toast,b,cap);
        case 3: return copyOut(s.bubbleActive(peachfarm::nowMsSteady())?s.taBubble:"",b,cap);
        default: return 0;
    }
}
void pf_hud(PfGame* g,PfHud* out) {
    if(!g||!out) return;
    *out=g->hud; auto& s=g->game;
    out->day=s.day; out->hour=s.hour; out->coins=s.coins; out->toastSeq=s.toastSeq; out->nearTa=s.nearTa;
    if(!s.bubbleActive(peachfarm::nowMsSteady())) out->bubbleVisible=0;
    if(out->qualityScale<=0) out->qualityScale=1;
}
}
