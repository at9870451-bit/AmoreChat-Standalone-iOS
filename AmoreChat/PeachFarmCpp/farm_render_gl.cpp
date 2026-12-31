#include "farm_render_gl.h"
#include "farm_geometry.h"
#include <GLES3/gl3.h>
#if defined(__ANDROID__)
#include <EGL/egl.h>
#include <android/log.h>
#endif
#include <cstddef>
#include <cstdio>
#include <cstring>
#include <limits>
#include <iterator>

namespace peachfarm {
using namespace avenue;
CameraInput::CameraInput(float yaw):forwardX(sinf(yaw)),forwardZ(-cosf(yaw)),rightX(cosf(yaw)),rightZ(sinf(yaw)){}
std::pair<float,float> CameraInput::motion(float right,float down)const{
    float scale=1/std::max(1.f,hypotf(right,down));
    return {(rightX*right-forwardX*down)*scale,(rightZ*right-forwardZ*down)*scale};
}
namespace {
// ES 2.0 base set. Only two optional instancing entries are loaded on ES 3;
// Android resolves them at runtime so ES 2 phones can still load the library.
using DrawInst=void(*)(GLenum,GLsizei,GLenum,const void*,GLsizei);
using Divisor=void(*)(GLuint,GLuint);
void logLine(const char* s){
#if defined(__ANDROID__)
    __android_log_print(ANDROID_LOG_INFO,"PeachFarmGL","%s",s);
#else
    std::fprintf(stderr,"[Avenue] %s\n",s);
#endif
}
constexpr auto skyV=R"GL(
attribute vec3 pos;
varying vec2 uv;
void main(){uv=pos.xy*.5+.5;gl_Position=vec4(pos.xy,0.,1.);}
)GL";
constexpr auto skyF=R"GL(
varying vec2 uv;
uniform float night;
void main(){
 float r=clamp(length((uv-vec2(.48,.63))/vec2(.816,.807)),0.,1.);
 vec3 day=mix(vec3(1.,.97647,.93725),vec3(.965,.733,.776),r);
 vec3 dark=mix(vec3(.624,.745,1.),vec3(.420,.396,.651),r);
 gl_FragColor=vec4(mix(day,dark,night),1.);
}
)GL";
constexpr auto viewV=R"GL(
attribute vec3 pos;
attribute vec4 normal,color,material,ax,ay,az;
uniform mat4 vp,lightVP;
uniform vec3 clothing;
varying vec4 vColor,vSurface;
varying vec3 vWorld,vNormal,vShadow;
void main(){
 vec4 p=vec4(pos,1.);
 vWorld=vec3(dot(ax,p),dot(ay,p),dot(az,p));
 vec3 scale2=max(vec3(.000001),ax.xyz*ax.xyz+ay.xyz*ay.xyz+az.xyz*az.xyz);
 vec3 n=normal.xyz/scale2;
 vNormal=normalize(vec3(dot(ax.xyz,n),dot(ay.xyz,n),dot(az.xyz,n)));
 vColor=color;vSurface=material;
 if(normal.w>.1 && clothing.r>=0.)vColor.rgb=normal.w>.8 ? clothing : mix(clothing,vec3(1.,.96,.91),.56);
 vShadow=(lightVP*vec4(vWorld+vNormal*.031,1.)).xyz*.5+.5;
 gl_Position=vp*vec4(vWorld,1.);
}
)GL";
constexpr auto shadowV=R"GL(
attribute vec3 pos;
attribute vec4 ax,ay,az;
uniform mat4 vp;
void main(){vec4 q=vec4(pos,1.);gl_Position=vp*vec4(dot(ax,q),dot(ay,q),dot(az,q),1.);}
)GL";
constexpr auto shadowF=R"GL(
void main(){
 float d=min(gl_FragCoord.z,.99999);
 vec2 e=fract(d*vec2(1.,255.));e.x-=e.y/255.;gl_FragColor=vec4(e,0.,1.);
}
)GL";
constexpr auto viewF=R"GL(
varying vec4 vColor,vSurface;
varying vec3 vWorld,vNormal,vShadow;
uniform vec3 sunDir,eye;
uniform float clockT,night,fogStart,texel,indoor;
uniform sampler2D lightMap;
float visible(vec2 shift){
 vec2 d=texture2D(lightMap,vShadow.xy+shift*texel).rg;
 return step(vShadow.z-.00072,dot(d,vec2(1.,.00392156863)));
}
float shade(){
 if(texel<.000001||vShadow.x<.002||vShadow.y<.002||vShadow.x>.998||vShadow.y>.998)return 1.;
 return .2*(visible(vec2(-.64,-.64))+visible(vec2(.64,-.64))+visible(vec2(-.64,.64))+visible(vec2(.64,.64))+visible(vec2(0.)));
}
// Same ACES RRT/ODT fit and working spaces as the source renderer.
vec3 film(vec3 v){
 const mat3 A=mat3(.59719,.07600,.02840, .35458,.90834,.13383, .04823,.01566,.83777);
 const mat3 B=mat3(1.60475,-.10208,-.00327, -.53108,1.10813,-.07276, -.07367,-.00605,1.07602);
 vec3 x=A*(v/.6);
 return clamp(B*((x*(x+.0245786)-.000090537)/(x*(.983729*x+.432951)+.238081)),0.,1.);
}
vec3 encode(vec3 x){return mix(x*12.92,1.055*pow(max(x,vec3(.000001)),vec3(1./2.4))-.055,step(vec3(.0031308),x));}
float lamp(vec2 p){float d=length(p);float q=max(0.,1.-pow(d/3.6,4.));return q*q/max(1.,d*d);}
void main(){
 vec3 n=normalize(vNormal); vec3 albedo=vColor.rgb;
 if(vSurface.b>.5){vec2 p=vWorld.xz-vec2(-24.12,4.12);
   float a=sin(p.x*3.2+1.6*clockT+sin(p.y*9.)),b=cos(12.*p.y+2.*a+clockT);
   n=normalize(n+vec3(.068*a,0.,.068*b)); albedo+=vec3(.32,.37,.31)*pow(max(0.,.5*(a+b)),10.);}
 vec3 zen=mix(vec3(1.,.956,.905),vec3(.356,.485,1.),night);
 vec3 soil=mix(vec3(.768,.509,.456),vec3(.332,.238,.571),night);
 vec3 hemi=mix(soil,zen,n.y*.5+.5)*mix(1.85,1.22,night);
 vec3 sun=mix(vec3(1.,.839,.687),vec3(.61,.658,1.),night)*mix(2.27,1.18,night);
 vec3 rim=mix(vec3(.776,.888,1.),vec3(.666,.503,1.),night)*mix(.86,1.19,night);
 vec3 light=hemi+sun*max(0.,dot(n,sunDir))*shade()+rim*max(0.,dot(n,normalize(vec3(6.,8.,-6.))));
 if(night>.02&&abs(vWorld.z+3.25)<3.6){vec2 p=vec2(vWorld.x,vWorld.z+3.25);
    float g=lamp(p-vec2(-16.33,0.))+lamp(p-vec2(-8.58,0.))+lamp(p-vec2(1.94,0.))+lamp(p-vec2(8.41,0.))+lamp(p-vec2(16.36,0.));
    light+=vec3(2.8,1.13,.26)*g*night;}
 float em=4.*mix(vSurface.x,vSurface.y,night);
 vec3 tint=mix(albedo,vec3(1.,.485,.152),night*step(.2375,vSurface.y));
 vec3 rgb=encode(film(light*albedo*.318309886+em*tint));
 float fog=smoothstep(fogStart,fogStart+36.,length(eye-vWorld))*(1.-indoor);
 rgb=mix(rgb,mix(vec3(.995,.824,.804),vec3(.474,.469,.702),night),fog*.64);
 gl_FragColor=vec4(rgb,vColor.a);
}
)GL";
// The compatibility shader deliberately uses the same hue/normal attributes.
constexpr auto basicF=R"GL(
varying vec4 vColor;
varying vec3 vNormal;
uniform float night;
void main(){float q=clamp(dot(normalize(vNormal),vec3(-.42,.8,.42)),0.,1.);
 vec3 rgb=sqrt(vColor.rgb)*(.72+.32*q);gl_FragColor=vec4(rgb*mix(vec3(1.),vec3(.55,.56,.84),night),vColor.a);}
)GL";
GLuint compile(GLenum stage,const char* src,bool high,std::string& error){
    GLuint shader=glCreateShader(stage);const char* text[]={high?"precision highp float;\n":"precision mediump float;\n",src};
    glShaderSource(shader,2,text,nullptr);glCompileShader(shader);GLint ok=0;glGetShaderiv(shader,GL_COMPILE_STATUS,&ok);
    if(ok)return shader;
    char info[768]={};glGetShaderInfoLog(shader,sizeof(info)-1,nullptr,info);error=std::string("着色器编译失败：")+info;logLine(error.c_str());glDeleteShader(shader);return 0;
}
GLuint program(const char* v,const char* f,bool high,std::string& error){
    GLuint vs=compile(GL_VERTEX_SHADER,v,high,error),fs=compile(GL_FRAGMENT_SHADER,f,high,error);
    if(!vs||!fs){if(vs)glDeleteShader(vs);if(fs)glDeleteShader(fs);return 0;}
    GLuint p=glCreateProgram();glAttachShader(p,vs);glAttachShader(p,fs);
    const char* loc[]={"pos","normal","color","material","ax","ay","az"};
    for(unsigned i=0;i<7;i++)glBindAttribLocation(p,i,loc[i]);
    glLinkProgram(p);glDeleteShader(vs);glDeleteShader(fs);GLint ok=0;glGetProgramiv(p,GL_LINK_STATUS,&ok);if(ok)return p;
    char info[768]={};glGetProgramInfoLog(p,sizeof(info)-1,nullptr,info);error=std::string("着色器链接失败：")+info;logLine(error.c_str());glDeleteProgram(p);return 0;
}
void set(GLuint id,const char* name,const Mat& m){glUniformMatrix4fv(glGetUniformLocation(id,name),1,GL_FALSE,m.m);}
void set(GLuint id,const char* name,float f){glUniform1f(glGetUniformLocation(id,name),f);}
void set(GLuint id,const char* name,V p){glUniform3f(glGetUniformLocation(id,name),p.x,p.y,p.z);}
void attach(int i,int size,GLenum type,bool norm,int stride,size_t off){
    glEnableVertexAttribArray(i);glVertexAttribPointer(i,size,type,norm?GL_TRUE:GL_FALSE,stride,reinterpret_cast<const void*>(off));
}
struct Resource {GLuint vbo=0,ibo=0;GLsizei n=0;size_t base=0;};
void store(GLuint& name, GLenum type, const void* p,size_t n){glGenBuffers(1,&name);glBindBuffer(type,name);glBufferData(type,GLsizeiptr(n),p,GL_STATIC_DRAW);}
struct Surface { // GLKView normally uses a non-zero (and replaceable) multisample target.
    GLint fbo=0,rb=0;
    Surface(){glGetIntegerv(GL_FRAMEBUFFER_BINDING,&fbo);glGetIntegerv(GL_RENDERBUFFER_BINDING,&rb);}
    ~Surface(){glBindFramebuffer(GL_FRAMEBUFFER,GLuint(fbo));glBindRenderbuffer(GL_RENDERBUFFER,GLuint(rb));}
};
}
struct FarmRenderer::State {
    Village town;Shot shot;
    std::vector<Resource> vao;
    std::vector<Pose> poses;
    GLuint view=0,depth=0,sky=0,quad=0,matrices=0,shadow=0,depthRb=0,shadowTex=0,white=0;
    DrawInst drawInst=nullptr;Divisor divisor=nullptr;
    int quality=0,resolution=1280,shadowRoom=-2;
    float ema=.012f,hold=1,projected=0,focusX=0,focusY=1.47f,focusZ=0;
    float cooldown=0,previousYaw=0,previousPitch=0,eyeY=-1;
    bool haveShadow=false,es3=false;
    Mat light;
    void allocate(GLuint& tex,int n,const void* pixel){
        glGenTextures(1,&tex);glBindTexture(GL_TEXTURE_2D,tex);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_T,GL_CLAMP_TO_EDGE);
        glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA,n,n,0,GL_RGBA,GL_UNSIGNED_BYTE,pixel);
    }
    void init(std::string& error){
        Surface restore;
        const char* version=reinterpret_cast<const char*>(glGetString(GL_VERSION));
        if(!version){error="图形上下文未就绪";return;}
        logLine(version);es3=std::strstr(version,"OpenGL ES 3");
        if(es3){
#if defined(__ANDROID__)
            drawInst=reinterpret_cast<DrawInst>(eglGetProcAddress("glDrawElementsInstanced"));
            divisor=reinterpret_cast<Divisor>(eglGetProcAddress("glVertexAttribDivisor"));
#else
            drawInst=&glDrawElementsInstanced;divisor=&glVertexAttribDivisor;
#endif
            if(!divisor||!drawInst){drawInst=nullptr;divisor=nullptr;}
        }
        GLint range[2]={},bits=0;glGetShaderPrecisionFormat(GL_FRAGMENT_SHADER,GL_HIGH_FLOAT,range,&bits);
        bool high=es3||bits>=16;
        view=program(viewV,viewF,high,error);
        if(!view){view=program(viewV,basicF,high,error);if(!view)return;error="图形兼容模式：简化光照";}
        depth=program(shadowV,shadowF,high,error);sky=program(skyV,skyF,high,error);
        static constexpr float plane[]={-1,-1,0,3,-1,0,-1,3,0};
        store(quad,GL_ARRAY_BUFFER,plane,sizeof(plane));glGenBuffers(1,&matrices);
        glActiveTexture(GL_TEXTURE0);unsigned full=0xffffffffu;allocate(white,1,&full);
        GLint maxtex=0,maxrb=0;glGetIntegerv(GL_MAX_TEXTURE_SIZE,&maxtex);glGetIntegerv(GL_MAX_RENDERBUFFER_SIZE,&maxrb);
        resolution=std::min({es3?1280:768,maxtex,maxrb});
        if(resolution>0&&depth){
            allocate(shadowTex,resolution,nullptr);glGenFramebuffers(1,&shadow);glBindFramebuffer(GL_FRAMEBUFFER,shadow);
            glFramebufferTexture2D(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_TEXTURE_2D,shadowTex,0);
            glGenRenderbuffers(1,&depthRb);glBindRenderbuffer(GL_RENDERBUFFER,depthRb);
            glRenderbufferStorage(GL_RENDERBUFFER,GL_DEPTH_COMPONENT16,resolution,resolution);
            glFramebufferRenderbuffer(GL_FRAMEBUFFER,GL_DEPTH_ATTACHMENT,GL_RENDERBUFFER,depthRb);
            haveShadow=glCheckFramebufferStatus(GL_FRAMEBUFFER)==GL_FRAMEBUFFER_COMPLETE;
        }
        if(!haveShadow)logLine("阴影目标不可用，保留场景与接触阴影");
        town.build();vao.resize(town.meshes.size());
        for(size_t i=0;i<vao.size();i++){
            auto& mesh=town.meshes[i];auto& gpu=vao[i];gpu.n=GLsizei(mesh.index.size());
            store(gpu.vbo,GL_ARRAY_BUFFER,mesh.vertices.data(),mesh.vertices.size()*sizeof(Vertex));
            store(gpu.ibo,GL_ELEMENT_ARRAY_BUFFER,mesh.index.data(),mesh.index.size()*sizeof(uint16_t));
            std::vector<Vertex>().swap(mesh.vertices);std::vector<uint16_t>().swap(mesh.index);
        }
        glBindBuffer(GL_ARRAY_BUFFER,0);glBindBuffer(GL_ELEMENT_ARRAY_BUFFER,0);glBindTexture(GL_TEXTURE_2D,white);
    }
    void uploadInstances(){
        if(!drawInst)return;
        poses.clear();for(size_t i=0;i<vao.size();++i){auto& batch=town.batches[i];
            if(batch.size()<2)continue;
            vao[i].base=poses.size()*sizeof(Pose);poses.insert(poses.end(),batch.begin(),batch.end());}
        if(!poses.empty()){
            glBindBuffer(GL_ARRAY_BUFFER,matrices);glBufferData(GL_ARRAY_BUFFER,GLsizeiptr(poses.size()*sizeof(Pose)),poses.data(),GL_STREAM_DRAW);
        }
    }
    void pass(int layer){
        bool depthOnly=layer<0;
        for(size_t i=0;i<vao.size();++i){auto& batch=town.batches[i];if(batch.empty())continue;
            auto& m=town.meshes[i];if(depthOnly?!m.shadow:m.layer!=layer)continue;
            const auto& g=vao[i];glBindBuffer(GL_ARRAY_BUFFER,g.vbo);glBindBuffer(GL_ELEMENT_ARRAY_BUFFER,g.ibo);
            attach(0,3,GL_FLOAT,false,sizeof(Vertex),offsetof(Vertex,xyz));
            if(!depthOnly){attach(1,4,GL_BYTE,true,sizeof(Vertex),offsetof(Vertex,normal));attach(2,4,GL_UNSIGNED_BYTE,true,sizeof(Vertex),offsetof(Vertex,color));attach(3,4,GL_UNSIGNED_BYTE,true,sizeof(Vertex),offsetof(Vertex,material));}
            if(batch.size()>1&&drawInst){
                glBindBuffer(GL_ARRAY_BUFFER,matrices);
                for(int j=0;j<3;j++){attach(j+4,4,GL_FLOAT,false,sizeof(Pose),g.base+sizeof(float)*4*j);divisor(j+4,1);}
                drawInst(GL_TRIANGLES,g.n,GL_UNSIGNED_SHORT,nullptr,GLsizei(batch.size()));
                for(int j=4;j<7;j++){divisor(j,0);glDisableVertexAttribArray(j);}
            }else for(auto& a:batch){
                for(int j=0;j<3;j++)glVertexAttrib4fv(4+j,a.row[j]);
                glDrawElements(GL_TRIANGLES,g.n,GL_UNSIGNED_SHORT,nullptr);
            }
        }
    }
    void render(FarmGame& game,int width,int height,float dt,std::string& error){
        auto sun=sunStateForHour(game.hour);float night=sun.night;V dir{sun.dir[0],sun.dir[1],sun.dir[2]};
        town.frame(game,shot,dt,quality);uploadInstances();
        glDisable(GL_CULL_FACE);glDisable(GL_SCISSOR_TEST);glDisable(GL_BLEND);
        glDepthMask(GL_TRUE);glDepthFunc(GL_LEQUAL);glColorMask(GL_TRUE,GL_TRUE,GL_TRUE,GL_TRUE);
        for(int i=0;i<7;i++)glDisableVertexAttribArray(i);
        glEnable(GL_DEPTH_TEST);glActiveTexture(GL_TEXTURE0);glBindTexture(GL_TEXTURE_2D,white);
        cooldown-=dt;
        bool use=haveShadow&&quality<3;
        if(use&&(cooldown<=0||shot.room!=shadowRoom)){
            Surface preserve;shadowRoom=shot.room;
            cooldown=quality==0?.22f:quality==1?.35f:.55f;
            V center=shot.pan>.4f?V{}:V{floorf(game.playerX),0,floorf(game.playerZ)};
            light=Mat::lens(1,shot.pan>.4f?25.f:shot.fp?22.f:15.f,false)*Mat::look(center+dir*42,center);
            glBindFramebuffer(GL_FRAMEBUFFER,shadow);glViewport(0,0,resolution,resolution);
            glClearColor(1,1,1,1);glClear(GL_COLOR_BUFFER_BIT|GL_DEPTH_BUFFER_BIT);
            glUseProgram(depth);set(depth,"vp",light);pass(-1);
        }
        glViewport(0,0,width,height);glClearColor(1,.84f,.85f,1);glClear(GL_COLOR_BUFFER_BIT|GL_DEPTH_BUFFER_BIT);
        if(sky){glDisable(GL_DEPTH_TEST);glDepthMask(GL_FALSE);glUseProgram(sky);set(sky,"night",night);
            glBindBuffer(GL_ARRAY_BUFFER,quad);attach(0,3,GL_FLOAT,false,12,0);glDrawArrays(GL_TRIANGLES,0,3);}
        glEnable(GL_DEPTH_TEST);glDepthMask(GL_TRUE);glUseProgram(view);
        constexpr V styles[]={{-1,0,0},{.035f,.47f,.41f},{.38f,.2f,.65f},{.91f,.36f,.046f},{.056f,.18f,.46f}};
        set(view,"clothing",styles[std::clamp(game.outfit,0,4)]);
        set(view,"vp",shot.vp);set(view,"lightVP",light);set(view,"night",night);set(view,"sunDir",dir);
        set(view,"clockT",shot.clock);set(view,"eye",shot.eye);set(view,"fogStart",shot.fp?9.f:45.f+shot.pan*28.f);
        set(view,"indoor",shot.room<0?0.f:1.f);set(view,"texel",use?1.f/resolution:0.f);
        glBindTexture(GL_TEXTURE_2D,use?shadowTex:white);glUniform1i(glGetUniformLocation(view,"lightMap"),0);
        pass(0);glEnable(GL_BLEND);glBlendFunc(GL_SRC_ALPHA,GL_ONE_MINUS_SRC_ALPHA);glDepthMask(GL_FALSE);
        pass(1);pass(2);pass(3);
        for(int i=0;i<7;i++)glDisableVertexAttribArray(i);
        glDisable(GL_BLEND);glDepthMask(GL_TRUE);glBindBuffer(GL_ARRAY_BUFFER,0);glBindBuffer(GL_ELEMENT_ARRAY_BUFFER,0);
        glUseProgram(0);glBindTexture(GL_TEXTURE_2D,0);
        if(projected<3){GLenum e=glGetError();if(e!=GL_NO_ERROR&&error.empty()){
            char b[112];std::snprintf(b,sizeof(b),"绘制状态异常 0x%x",unsigned(e));error=b;logLine(b);}}
        ++projected;
    }
    void camera(FarmGame& game,float dt,float aspect,int width,int height,float yaw,float pitch,bool fp){
        float x=game.playerX,z=game.playerZ,y=footHeight(x,z);int room=roomIndex(x,z);
        if(room<0&&z>=-4.35f&&z< -4.f)for(int i=0;i<4;i++){
            constexpr float door[]={-4.25f,-12.75f,4.25f,12.75f};if(fabsf(x-door[i])<.86f)room=i;}
        if(fp||room>=0||game.playerMoving||game.playerWork!=WorkKind::None||
           fabsf(yaw-previousYaw)>.00001f||fabsf(pitch-previousPitch)>.00001f)game.vista=false;
        previousPitch=pitch;previousYaw=yaw;
        auto& s=shot;const bool fromEye=s.fp&&!fp;
        if(s.fp!=fp||s.room!=room)cooldown=0;
        s.yaw=yaw;s.clock+=dt;s.fp=fp;
        if(!fp&&s.room>=0&&room<0)eyeY=-1;
        s.room=room;
        CameraInput a(yaw);
        if(fp){
            s.pan=0;s.pitch=std::clamp(pitch-.06f,-1.23f,1.23f);
            float goal=mix(y+1.62f,game.playerSleeping?1.18f:1.32f,game.playerPoseBlend);
            eyeY=eyeY<0?goal:mix(eyeY,goal,1-expf(-dt*16));
            s.eye={x,eyeY+(game.playerMoving?.027f*fabsf(sinf(game.playerWalkPhase)):0),z};
            V forward={a.forwardX*cosf(s.pitch),sinf(s.pitch),a.forwardZ*cosf(s.pitch)};
            s.vp=Mat::lens(aspect,1,true)*Mat::look(s.eye,s.eye+forward);return;
        }
        eyeY=-1;
        float gaze=game.vista?1.f:0.f;
        s.pan=room>=0?0.f:mix(s.pan,gaze,1-expf(-dt*6.1f));if(fabsf(s.pan-gaze)<.002f)s.pan=gaze;
        float close=room>=0?.855f:.62f;
        float tilt=std::clamp(mix(close,.69f,s.pan)-pitch,.16f,1.45f);
        s.pitch=-tilt;
        V direction={-a.forwardX*cosf(tilt),sinf(tilt),-a.forwardZ*cosf(tilt)};
        float padding=width>height?std::clamp(width*.18f,86.f,153.f):14.f;
        // The HTML formula clamps padding in CSS points. Preserve the same framing at Retina resolutions.
        if(width>height)padding=std::clamp(width*.18f/height*414.f,86.f,153.f)*height/414.f;
        float full=std::max(14.85f,20.72f*height/std::max(1.f,width-2*padding));
        s.half=room>=0?std::max(4.78f,3.93f/aspect):mix(std::max(4.2f,3.8f/aspect),full,s.pan);
        V target{x+.71f*a.rightX,y+.62f,z+.71f*a.rightZ-.324f};
        if(room>=0){constexpr float cx[]={-4.25f,-12.75f,4.25f,12.75f}, cz[]={-8.05f,-6.95f,-7.125f,-6.93f};
            target={mix(cx[room],x,.18f),.94f,mix(cz[room],z,.22f)};}
        float k=projected>0&&!fromEye?1-expf(-dt*(room<0?7.5f:12.f)):1.f;
        focusX=mix(focusX,target.x,k);focusY=mix(focusY,target.y,k);focusZ=mix(focusZ,target.z,k);
        target=mix({focusX,focusY,focusZ},{0,1.47f,0},s.pan);s.eye=target+direction*(38+s.pan*24);
        s.vp=Mat::lens(aspect,s.half,false)*Mat::look(s.eye,target);
    }
};
FarmRenderer::FarmRenderer()=default;
FarmRenderer::~FarmRenderer()=default; // destruction may be off GL-thread; surface contexts are private to this farm
void FarmRenderer::surfaceCreated(uint32_t){
    state_=std::make_unique<State>();error_.clear();frames_=0;
    for(int i=0;i<8&&glGetError()!=GL_NO_ERROR;i++){}
    state_->init(error_);
}
void FarmRenderer::surfaceChanged(int w,int h){if(w>0&&h>0){width_=w;height_=h;}}
bool FarmRenderer::drawFrame(FarmGame& g,float delta,float jx,float jy,float yaw,float pitch,bool fp,PfHud& hud){
    float dt=std::clamp(delta,.001f,.08f);
    auto move=CameraInput(yaw).motion(jx,jy);bool near=g.update(dt,move.first,move.second);
    hud.qualityScale=1;hud.qualityChanged=0;hud.bubbleVisible=0;hud.nearTa=g.nearTa;
    if(!state_||!state_->view){glClearColor(.98f,.8f,.81f,1.f);glClear(GL_COLOR_BUFFER_BIT|GL_DEPTH_BUFFER_BIT);return near;}
    auto& s=*state_;s.ema=mix(s.ema,dt,.055f);
    if((s.hold-=dt)<=0){int before=s.quality;
        if(s.ema>.021f)s.quality=std::min(3,s.quality+1);
        if(s.ema<.0178f)s.quality=std::max(0,s.quality-1);
        if(s.quality!=before){s.hold=2;s.cooldown=0;}}
    s.camera(g,dt,float(width_)/height_,width_,height_,yaw,pitch,fp);
    s.render(g,width_,height_,dt,error_);++frames_;
    if(g.bubbleActive(nowMsSteady())&&roomIndex(g.taX,g.taZ)==roomIndex(g.playerX,g.playerZ))
        hud.bubbleVisible=s.shot.vp.project(s.town.head,hud.bubbleX,hud.bubbleY);
    return near;
}
} // peachfarm
extern "C" {
void pf_gl_surface_created(PfGame* g,uint32_t c){if(g)g->renderer.surfaceCreated(c);}
void pf_gl_surface_changed(PfGame* g,int w,int h){if(g)g->renderer.surfaceChanged(w,h);}
int pf_gl_draw_frame(PfGame* g,float dt,float x,float y,float yaw,float pitch,int fp){
    return g&&g->renderer.drawFrame(g->game,dt,x,y,yaw,pitch,fp!=0,g->hud);}
int pf_gl_last_error(PfGame* g,char* out,int cap){
    if(!g)return 0;
    auto& s=g->renderer.lastError();if(out&&cap>int(s.size()))std::memcpy(out,s.c_str(),s.size()+1);return int(s.size());}
int pf_gl_frames_drawn(PfGame* g){return g?g->renderer.framesDrawn():0;}
}
