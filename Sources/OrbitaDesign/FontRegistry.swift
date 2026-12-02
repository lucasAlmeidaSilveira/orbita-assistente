import CoreText
import Foundation

/// Registra as fontes embutidas (Space Grotesk e JetBrains Mono, licença OFL) para este processo.
public enum FontRegistry {
    /// Chame uma vez, antes de desenhar a primeira tela. Repetir não tem efeito.
    public static func registerBundledFonts() {
        _ = registered
    }

    /// Nomes PostScript das fontes registradas, para diagnóstico e testes.
    public static var registeredFaces: [String] { registered }

    private static let registered: [String] = {
        let folder = DesignResources.folder("Fonts")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var faces: [String] = []
        for file in files where file.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
            let descriptors = (CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor]) ?? []
            for descriptor in descriptors {
                if let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String {
                    faces.append(name)
                }
            }
        }
        return faces.sorted()
    }()
}

enum DesignResources {
    /// Dentro do app as pastas ficam em `Contents/Resources`; com `swift run` e nos testes,
    /// no bundle gerado pelo SwiftPM.
    static func folder(_ name: String) -> URL {
        if let url = Bundle.main.resourceURL?.appendingPathComponent(name, isDirectory: true),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return (Bundle.module.resourceURL ?? Bundle.module.bundleURL).appendingPathComponent(name, isDirectory: true)
    }
}
