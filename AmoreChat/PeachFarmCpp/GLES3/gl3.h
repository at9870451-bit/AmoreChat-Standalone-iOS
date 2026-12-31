// iOS 垫片头：共享 C++ 核心 farm_render_gl.cpp 按安卓/NDK 习惯
// #include <GLES3/gl3.h>，iOS SDK 的对应头是 <OpenGLES/ES3/gl.h>。
// project.yml 把 AmoreChat/PeachFarmCpp 加进 HEADER_SEARCH_PATHS，
// 于是核心源码逐字不变（与 ~/workspace/peachfarm-cpp-core 一致、
// 与安卓 fix37 同一份），只在这里转发到 iOS 的 OpenGL ES 3.0 头。
// 核心用到的符号全是 ES 3.0 核心 API（VAO/VBO/FBO/阴影贴图等），
// 无扩展函数，iOS 头完整覆盖。
#pragma once

#include <OpenGLES/ES3/gl.h>
#include <OpenGLES/ES3/glext.h>
