#pragma once
#include "farm_core.h"
#include <memory>
namespace peachfarm {
// Both hosts pass right-positive yaw and up-positive pitch, in radians.
struct CameraInput {
    float forwardX,forwardZ,rightX,rightZ;
    explicit CameraInput(float yaw);
    std::pair<float,float> motion(float right,float down) const;
};
class FarmRenderer {
public:
    FarmRenderer();
    ~FarmRenderer();
    FarmRenderer(const FarmRenderer&)=delete;
    FarmRenderer& operator=(const FarmRenderer&)=delete;
    void surfaceCreated(uint32_t color);
    void surfaceChanged(int w,int h);
    bool drawFrame(FarmGame&,float dt,float joyX,float joyY,float yaw,float pitch,bool fp,PfHud&);
    int framesDrawn() const {return frames_;}
    const std::string& lastError() const {return error_;}
private:
    struct State;
    std::unique_ptr<State> state_;
    int width_=1,height_=1,frames_=0;
    std::string error_;
};
}
struct PfGame {
    explicit PfGame(uint64_t seed):game(seed){}
    peachfarm::FarmGame game;
    peachfarm::FarmRenderer renderer;
    PfHud hud{};
};
