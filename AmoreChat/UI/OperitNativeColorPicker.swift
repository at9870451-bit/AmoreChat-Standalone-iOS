import SwiftUI
import UIKit

/// Present UIKit's actual color editor explicitly instead of relying on an
/// implicit ColorPicker presentation from inside the theme editor sheet.
struct OperitNativeColorPicker: UIViewControllerRepresentable {
    let title: String
    @Binding var selection: Color
    let onDone: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection, onDone: onDone) }

    func makeUIViewController(context: Context) -> UINavigationController {
        let picker = UIColorPickerViewController()
        picker.title = title
        picker.supportsAlpha = true
        picker.selectedColor = UIColor(selection)
        picker.delegate = context.coordinator
        let done = UIBarButtonItem(title: "完成", style: .done, target: context.coordinator,
                                   action: #selector(Coordinator.finish))
        done.accessibilityIdentifier = "operit.color.done"
        picker.navigationItem.rightBarButtonItem = done
        let navigation = UINavigationController(rootViewController: picker)
        navigation.navigationBar.prefersLargeTitles = false
        return navigation
    }

    func updateUIViewController(_ navigation: UINavigationController, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.onDone = onDone
        if let picker = navigation.viewControllers.first as? UIColorPickerViewController {
            picker.title = title
            let color = UIColor(selection)
            if !picker.selectedColor.isEqual(color) { picker.selectedColor = color }
        }
    }

    @MainActor final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        var selection: Binding<Color>
        var onDone: () -> Void
        init(selection: Binding<Color>, onDone: @escaping () -> Void) {
            self.selection = selection; self.onDone = onDone
        }
        func colorPickerViewControllerDidSelectColor(_ viewController: UIColorPickerViewController) {
            selection.wrappedValue = Color(uiColor: viewController.selectedColor)
        }
        func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) { onDone() }
        @objc func finish() { onDone() }
    }
}
