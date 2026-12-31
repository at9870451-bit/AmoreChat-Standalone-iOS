import UIKit

/// 全局方向锁（fix53）：默认竖屏（与此前整 App 竖屏行为一致），
/// 进蜜桃农场切横屏、退出恢复竖屏。系统取三者交集：
/// Info.plist UISupportedInterfaceOrientations（竖+左右横，
/// fix53 补齐——此前只有 project.yml 的 INFOPLIST_KEY，与显式
/// info 文件并存时不进生成的 Info.plist，横屏被系统直接挡掉）、
/// AppDelegate supportedInterfaceOrientationsFor 返回的本掩码、
/// 当前视图控制器 supportedInterfaceOrientations。
@MainActor
final class OrientationLock {
    static let shared = OrientationLock()
    private(set) var mask: UIInterfaceOrientationMask = .portrait
    private init() {}

    /// 打开农场自动横屏全屏，不等用户手动转手机。
    static func enterLandscape() {
        shared.mask = .landscape
        apply(.landscape)
    }

    /// 退出农场恢复竖屏。
    static func exitToPortrait() {
        guard shared.mask != .portrait else { return }
        shared.mask = .portrait
        apply(.portrait)
    }

    private static func apply(_ mask: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            // 先通知整棵 VC 树方向掩码变了（fullScreenCover 的
            // hosting VC 也在树里），再向系统请求几何更新。
            for window in scene.windows {
                window.rootViewController?
                    .setNeedsUpdateOfSupportedInterfaceOrientationsRecursively()
            }
            if #available(iOS 16.0, *) {
                scene.requestGeometryUpdate(
                    .iOS(interfaceOrientations: mask)) { error in
                    // 请求被拒（呈现动画中/场景未激活）时旧路径兜底，
                    // 调用方还会在呈现完成后延迟再 apply 一次。
                    NSLog("[PeachFarm] requestGeometryUpdate failed: %@",
                          String(describing: error))
                    legacyRotate(to: mask)
                }
            } else {
                legacyRotate(to: mask)
            }
        }
    }

    /// iOS 16 以下兼容路径（部署目标已是 iOS 18，实际走不到，
    /// 保留给降部署目标时）：KVC 设设备方向 + attemptRotation。
    private static func legacyRotate(to mask: UIInterfaceOrientationMask) {
        let orientation: UIInterfaceOrientation =
            mask.contains(.landscape) ? .landscapeRight : .portrait
        UIDevice.current.setValue(orientation.rawValue, forKey: "orientation")
        UIViewController.attemptRotationToDeviceOrientation()
    }
}

extension UIViewController {
    fileprivate func setNeedsUpdateOfSupportedInterfaceOrientationsRecursively() {
        if #available(iOS 16.0, *) {
            setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        presentedViewController?
            .setNeedsUpdateOfSupportedInterfaceOrientationsRecursively()
        children.forEach {
            $0.setNeedsUpdateOfSupportedInterfaceOrientationsRecursively()
        }
    }
}
