import Foundation

enum WeiBeiResources {
    static var officeRuntimeURL: URL? { editor("office-entry", "js.deflate") }
    static var selectionRuntimeURL: URL? { editor("selection-runtime", "js") }
    static var editorURL: URL? { editor("index", "html") }

    private static func editor(_ name: String, _ ext: String) -> URL? {
        bundle.url(forResource: name, withExtension: ext, subdirectory: "Editor")
    }

    static let bundle: Bundle = {
#if targetEnvironment(macCatalyst)
        return Bundle.main
#else
        let name = "WeiBei_WeiBei.bundle"
        let packaged = Bundle.main.resourceURL?.appendingPathComponent(name)
        return packaged.flatMap(Bundle.init(url:))
            ?? Bundle(url: Bundle.main.bundleURL.appendingPathComponent(name))
            ?? Bundle.module
#endif
    }()
}
