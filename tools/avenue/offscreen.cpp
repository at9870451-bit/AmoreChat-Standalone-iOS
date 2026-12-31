// Headless GLES validation against actual compiled C++ code, not the HTML.
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include "farm_render_gl.h"
#include "farm_geometry.h"
#include <cstdio>
#include <cassert>
#include <vector>
#include <string>
#include <cmath>
#include <cstdlib>
using namespace peachfarm;
int main(int argc,char** argv){
    setvbuf(stdout,NULL,_IONBF,0);
    for(float yaw:{0.f,1.57079633f,3.14159265f,-1.57079633f}){
        auto c=CameraInput(yaw);auto f=c.motion(0,-1),r=c.motion(1,0);
        assert(fabsf(f.first*r.first+f.second*r.second)<1e-5f);
        assert(fabsf(f.first-sinf(yaw))<1e-5f&&fabsf(f.second+cosf(yaw))<1e-5f);
        assert(fabsf(r.first-cosf(yaw))<1e-5f&&fabsf(r.second-sinf(yaw))<1e-5f);
    }
    int w=argc>=2?atoi(argv[1]):896,h=int(round(w*414./896));int v=argc>=3?atoi(argv[2]):3;
    EGLDisplay display=eglGetDisplay(EGL_DEFAULT_DISPLAY);assert(eglInitialize(display,0,0));
    EGLint cfg[]={EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_RED_SIZE,8,EGL_GREEN_SIZE,8,EGL_BLUE_SIZE,8,EGL_DEPTH_SIZE,24,EGL_NONE};
    EGLConfig config; EGLint choices=0;assert(eglChooseConfig(display,cfg,&config,1,&choices)&&choices);
    EGLint dims[]={EGL_WIDTH,w,EGL_HEIGHT,h,EGL_NONE},ctx[]={EGL_CONTEXT_CLIENT_VERSION,v,EGL_NONE};
    EGLSurface surf=eglCreatePbufferSurface(display,config,dims);EGLContext context=eglCreateContext(display,config,EGL_NO_CONTEXT,ctx);
    assert(eglMakeCurrent(display,surf,surf,context));printf("%s %s %dx%d\n",glGetString(GL_VERSION),glGetString(GL_RENDERER),w,h);
    // Nonzero drawable with its own color and depth objects, like GLKView.
    GLuint target,rb[2];glGenFramebuffers(1,&target);glBindFramebuffer(GL_FRAMEBUFFER,target);glGenRenderbuffers(2,rb);
    for(int i=0;i<2;i++){glBindRenderbuffer(GL_RENDERBUFFER,rb[i]);glRenderbufferStorage(GL_RENDERBUFFER,i?GL_DEPTH_COMPONENT16:GL_RGBA8,w,h);glFramebufferRenderbuffer(GL_FRAMEBUFFER,i?GL_DEPTH_ATTACHMENT:GL_COLOR_ATTACHMENT0,GL_RENDERBUFFER,rb[i]);}
    assert(glCheckFramebufferStatus(GL_FRAMEBUFFER)==GL_FRAMEBUFFER_COMPLETE);
    auto* g=pf_create(0);pf_gl_surface_created(g,0xFF88AAAA);pf_gl_surface_changed(g,w,h);
    auto shot=[&](const char* name,bool fp=false,float yaw=0,float pitch=0){
        GLint old=0;glGetIntegerv(GL_FRAMEBUFFER_BINDING,&old);assert(GLuint(old)==target);
        pf_gl_draw_frame(g,1.f/60,0,0,yaw,pitch,fp);glFinish();
        glGetIntegerv(GL_FRAMEBUFFER_BINDING,&old);assert(GLuint(old)==target);
        char e[2048]={};pf_gl_last_error(g,e,sizeof(e));printf("%s frame=%d diag=%s\n",name,pf_gl_frames_drawn(g),e);assert(!*e);
        std::vector<unsigned char> pixels(4*w*h);glReadPixels(0,0,w,h,GL_RGBA,GL_UNSIGNED_BYTE,pixels.data());assert(glGetError()==GL_NO_ERROR);
        std::string path=std::string(name)+".rgba";FILE* f=fopen(path.c_str(),"wb");assert(f);fwrite(pixels.data(),1,pixels.size(),f);fclose(f);
    };
    shot("vista");if(argc>3){pf_destroy(g);return 0;}
    for(int i=0;i<100;i++)g->game.update(.01f,0,0);
    g->game.vista=false;shot("first",true);shot("near");shot("right",true,.55f,.1f);
    g->game.playerX=-4.25;g->game.playerZ=-7.5;g->game.tvOn=true;g->game.wardrobeOpen=true;shot("entry",true);shot("interior");
    g->game.playerZ=3.6;g->game.hour=22;shot("night",true);pf_destroy(g);
    puts("GLES regression OK");
}
