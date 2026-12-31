// 从主机端测试目录运行 run.sh；链接真实共享实现，无模拟模型或网络。
#include "farm_core.h"
#include <cassert>
#include <cmath>
#include <iostream>
#include <set>
using namespace peachfarm;
static void step(FarmGame& g,float seconds,float x=0,float z=0) {
    for(int n=int(seconds*60+.5f);n;n--) g.update(1.f/60,x,z);
}
static void world() {
    FarmGame g;
    std::set<int> kinds,stages;
    assert(g.plots.size()==80&&g.animals.size()==8);
    for(auto& p:g.plots) {
        kinds.insert(p.kind); stages.insert(p.stage);
        assert(canWalk(p.x,p.z)&&std::abs(footHeight(p.x,p.z)-.215f)<.001f);
    }
    for(auto& a:g.animals) assert(canWalk(a.x,a.z));
    assert(kinds.size()==9 && stages==std::set<int>({0,4}));
    int ripe=0;for(auto &p:g.plots)if(p.stage==4)ripe++;
    assert(ripe==24&&g.plots[1].kind==1&&g.plots[4].kind<0);
    assert(!canWalk(-24.12f,4.12f)&&canWalk(-22.22f,4.2f));
    assert(!canWalk(0,-.94f)&&!canWalk(.47f,-3.96f)&&!canWalk(50,0));
    g.taAction("idle"); g.playerX=-5.6f; g.playerZ=-2.2f;
    step(g,1,0,-1); float wall=g.playerZ; assert(wall>=-3.97f);
    step(g,.24f,-1,-1); assert(g.playerX<-5.9f&&g.playerZ>=-3.97f);
    for(int i=0;i<4;i++) {
        float x[]={-4.25f,-12.75f,4.25f,12.75f};
        FarmGame f; f.playerX=x[i]; f.playerZ=-3;
        assert(f.contextAction().find("进")==0); f.interact(); step(f,2);
        assert(roomIndex(f.playerX,f.playerZ)==i&&f.contextAction()=="出门");
        f.interact(); step(f,2); assert(roomIndex(f.playerX,f.playerZ)==-1);
        g.taMoveTo(x[i],i==0?-7.77f:-6.66f);
        for(int n=0;n<900&&roomIndex(g.taX,g.taZ)!=i;n++) {
            g.update(.02f,0,0); assert(canWalk(g.taX,g.taZ));
        }
        assert(roomIndex(g.taX,g.taZ)==i);
    }
    std::cout<<"world OK\n";
}
static void player() {
    FarmGame g; g.taAction("follow");
    for(int k=0;k<8;k++) {
        auto& p=g.plots[4]; g.playerX=p.x; g.playerZ=p.z+1; g.seedIndex=k;
        g.interact(); assert(g.playerWork==WorkKind::Plant); step(g,1);
        assert(p.kind==k&&!p.wet&&p.stage==1);
        g.interact(); assert(g.playerWork==WorkKind::Water); step(g,1.1f);
        assert(p.wet&&p.stage==1);
        float duration=cropInfo(CropKind(k)).growSeconds;
        step(g,.25f*duration); assert(p.stage==2);
        step(g,.42f*duration); assert(p.stage==3);
        step(g,.35f*duration); assert(p.stage==4);
        int old=g.coins;
        g.interact(); assert(g.playerWork==WorkKind::Harvest); step(g,.85f);
        assert(p.kind==-1&&!p.wet&&g.coins-old==cropInfo(CropKind(k)).coins+((k+1)%3?0:30));
    }
    assert(g.questTier==2);
    g.playerX=-7.12f; g.playerZ=-7.75f; g.interact(); assert(g.outfit==1&&g.wardrobeOpen);
    g.playerX=-4.1f; g.playerZ=-10.33f; g.interact(); assert(g.tvOn);
    g.playerX=-3.13f; g.playerZ=-8.96f; g.interact(); step(g,1);
    assert(g.playerSitting&&g.playerPoseBlend==1);
    g.interact(); step(g,1); assert(!g.playerSitting&&canWalk(g.playerX,g.playerZ));
    g.playerX=-6.83f; g.playerZ=-8; int d=g.day; g.interact(); step(g,1);
    assert(g.playerSleeping&&g.playerPoseBlend==1); step(g,4);
    assert(!g.playerSleeping&&g.day==d+1&&g.hour>=7&&g.hour<8);
    std::cout<<"player OK\n";
}
static void assistant() {
    FarmGame g(12); int jobs=0, fed=0; bool sat=false;
    assert(g.update(.01f,0,0)); float saveX=g.taX;
    step(g,1); assert(g.taX==saveX);
    for(int j=0;j<3600;j++) {
        auto x=g.taX,z=g.taZ;
        g.update(.05f,0,0);
        assert(std::hypot(x-g.taX,z-g.taZ)<.22f);
        if(!g.taPoseBlend) assert(canWalk(g.taX,g.taZ));
        if(g.taPose==TaPose::Sit) sat=true;
        jobs|=1<<int(g.taWork);
        for(auto& a:g.animals) { if(a.fed>0) fed|=1<<int(a.kind); assert(canWalk(a.x,a.z)); }
        if(j%200==0) std::cout<<"t="<<j*.05<<" TA "<<g.taX<<','<<g.taZ<<' '<<int(g.taPose)<<" jobs="<<jobs<<" fed="<<fed<<" coins="<<g.coins<<'\n';
    }
    assert(jobs==63&&fed==31&&sat);
    assert(g.inventory["鸡蛋"]&&g.inventory["牛奶"]&&g.inventory["羊毛"]);
    g.hour=21; step(g,22); assert(g.taPose==TaPose::Sleep&&g.taPoseBlend==1);
    g.taAction("follow"); step(g,12); assert(std::hypot(g.taX-g.playerX,g.taZ-g.playerZ)<2);
    g.taAction("home"); step(g,8); assert(roomIndex(g.taX,g.taZ)==0);
    g.taAction("sit"); step(g,4); assert(g.taPose==TaPose::Sit&&g.taPoseBlend==1);
    std::cout<<"assistant OK\n";
}
static std::string say(const char* text) {
    int n=pf_short_speech(text,nullptr,0); std::string b(n+1,'!');
    assert(pf_short_speech(text,b.data(),n)==n&&b[0]=='!');
    assert(pf_short_speech(text,b.data(),n+1)==n&&b[n]==0); return b.c_str();
}
static void bridge() {
    assert(say("（TA 站了起来）他笑着说：“今天一起种葡萄吧！我们去那儿。”") == "今天一起种葡萄吧！");
    assert(say("*笑着* 好呀，来吧！ （低头）")=="好呀，来吧！");
    assert(say("动作：她笑了笑。\n【轻声】快来！")=="快来！");
    assert(say("（看向你）").empty());
    assert(say("你看🌷好看吗？")=="你看🌷好看吗？");
    std::string many; for(int i=0;i<40;i++) many+="哈";
    assert(say(many.c_str()).size()==90);
    auto g=pf_create(17); auto h=pf_create(19);
    pf_load_save(g,R"({"coins":111,"day":7})");
    PfHud a{},b{}; pf_hud(g,&a); pf_hud(h,&b);
    assert(a.coins==111&&a.day==7&&b.coins==60&&a.qualityScale==1);
    pf_ta_say(g,"*摸了摸猫* 好啦！"); char buf[160]{};
    assert(pf_hud_text(g,3,buf,sizeof(buf))>0&&std::string(buf)=="好啦！");
    assert(pf_hud_text(h,3,buf,sizeof(buf))==0);
    pf_clear_save_dirty(g); assert(!pf_save_dirty(g)); pf_cycle_seed(g); assert(pf_save_dirty(g));
    int n=pf_save_json(g,nullptr,0); std::string json(n+1,'\0'); pf_save_json(g,json.data(),n+1);
    FarmGame j; j.loadSaveJson(json.c_str()); assert(j.toSaveJson()==json.c_str());
    j.loadSaveJson(R"({"v":2,"inventory":{"桃子":42},"plots":[{"kind":"GRAPE","stage":3},{"kind":"PEACH","stage":2,"progress":45}],"animals":[{"ready":true,"in":0}]})");
    assert(j.plots[0].kind==1&&j.plots[0].stage==4&&j.plots[1].legacyPeach&&j.plots[1].stage==2);
    assert(j.inventory["桃子"]==42&&j.animals[0].productReady);
    auto baseline=j.toSaveJson(); j.loadSaveJson("{\"v\":3,"); assert(j.toSaveJson()==baseline);
    assert(j.vista); j.taAction("vista"); assert(!j.vista);
    pf_destroy(g); pf_destroy(h); std::cout<<"bridge OK\n";
}
int main() { std::cout<<std::unitbuf; world(); player(); assistant(); bridge(); }
