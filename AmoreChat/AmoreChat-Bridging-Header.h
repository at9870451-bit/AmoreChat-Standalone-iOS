// AmoreChat Swift <-> Objective-C++ 桥接头（fix50 新增）：
// 只暴露蜜桃农场 C++ 核心的 ObjC 桥，Swift 宿主经它调用
// 共享 C++17 核心（AmoreChat/PeachFarmCpp/farm_*）。
// project.yml 主 target 已配 SWIFT_OBJC_BRIDGING_HEADER 指向本文件。
#import "PeachFarmCpp/PeachFarmBridge.h"
#import "AmoreCpp/AmoreCoreBridge.h"
