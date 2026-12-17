import UIKit
import UniformTypeIdentifiers

/// UIKit document pickers. SwiftUI `.fileImporter` / `.fileExporter` were dropped
/// because they never delivered the chosen file when sheets and alerts were also attached.
enum MixDocuments {
    static var audioTypes: [UTType] {
        var types: [UTType] = [.audio, .wav, .mp3, .aiff]
        for ext in ["flac", "m4a", "aac", "ogg", "aif"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }

    static func pick(onPick: @escaping (URL) -> Void) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: audioTypes, asCopy: true)
        picker.allowsMultipleSelection = false
        present(picker, role: .open(onPick))
    }

    static func pickMany(onPick: @escaping ([URL]) -> Void) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: audioTypes, asCopy: true)
        picker.allowsMultipleSelection = true
        present(picker, role: .openMany(onPick))
    }

    static func export(url: URL) {
        export(urls: [url])
    }

    static func export(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        present(picker, role: .export)
    }

    static func share(url: URL) {
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        guard let host = topController() else { return }
        if let pop = activity.popoverPresentationController {
            pop.sourceView = host.view
            pop.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        host.present(activity, animated: true)
    }

    private static func present(_ picker: UIDocumentPickerViewController, role: PickerRole) {
        let box = PickerDelegate(role: role)
        objc_setAssociatedObject(picker, &retainKey, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        picker.delegate = box
        topController()?.present(picker, animated: true)
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.flatMap(\.windows).first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

private var retainKey: UInt8 = 0

private enum PickerRole {
    case open((URL) -> Void)
    case openMany(([URL]) -> Void)
    case export
}

private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
    let role: PickerRole
    init(role: PickerRole) { self.role = role }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        switch role {
        case .open(let onPick):
            guard let url = urls.first else { return }
            DispatchQueue.main.async { onPick(url) }
        case .openMany(let onPick):
            DispatchQueue.main.async { onPick(urls) }
        case .export:
            break
        }
    }
}
