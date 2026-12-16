import AppKit
import WebKit

/// Um desenho pronto para a tela.
@MainActor
final class SVGPicture {
    let image: NSImage
    /// O desenho é claro (um logo branco): some num fundo branco e precisa de um escuro.
    let isLight: Bool

    init(image: NSImage, isLight: Bool) {
        self.image = image
        self.isLight = isLight
    }
}

/// Transforma SVG em imagem com o WebKit do sistema. O `NSImage` também abre SVG, mas erra a fonte, o
/// peso e as cores do CSS, e num logo isso é mostrar outra arte.
///
/// O código veio do modelo, e pode ter saído de texto de fora: ele entra como imagem (`<img>`), que
/// não roda script nem busca nada na rede, numa página sem JavaScript e com uma CSP que só aceita a
/// própria imagem. A página existe só para a foto: cada desenho abre uma, fotografa e a descarta, um
/// por vez, e as imagens ficam num cache com teto.
@MainActor
final class SVGRenderer {
    static let shared = SVGRenderer()

    private let cache = NSCache<NSString, SVGPicture>()
    private var last: Task<SVGPicture?, Never>?

    init() { cache.totalCostLimit = 48 * 1024 * 1024 }

    /// O desenho com `size` pontos, ou `nil` se o WebKit não desenhou nada.
    func picture(of drawing: SVGDrawing, size: CGSize) async -> SVGPicture? {
        let key = "\(Int(size.width))x\(Int(size.height)) \(drawing.markup)" as NSString
        if let ready = cache.object(forKey: key) { return ready }
        let task = Task { [previous = last] () -> SVGPicture? in
            _ = await previous?.value
            if let ready = self.cache.object(forKey: key) { return ready }
            guard let photo = await SVGPhoto.take(of: drawing.markup, size: size), let picture = Self.picture(photo, size: size) else {
                return nil
            }
            self.cache.setObject(picture, forKey: key, cost: Int(size.width * size.height) * 16)
            return picture
        }
        last = task
        return await task.value
    }

    /// A foto vem com a escala da tela principal da hora (1x ou 2x): sai daqui sempre com dois pixels
    /// por ponto, num bitmap nosso, que não segura nada do WebKit.
    private static func picture(_ photo: CGImage, size: CGSize) -> SVGPicture? {
        guard let canvas = redraw(photo, width: Int(size.width) * 2, height: Int(size.height) * 2), let image = canvas.makeImage(),
              let light = light(of: photo)
        else { return nil }
        return SVGPicture(image: NSImage(cgImage: image, size: size), isLight: light > 0.75)
    }

    /// A luz média do que está pintado, de 0 a 1, medida numa cópia pequena; `nil` quando nada está.
    private static func light(of photo: CGImage) -> Double? {
        guard let canvas = redraw(photo, width: 96, height: 96), let data = canvas.data else { return nil }
        let pixels = UnsafeRawBufferPointer(start: data, count: canvas.bytesPerRow * canvas.height)
        var alpha = 0.0
        var light = 0.0
        for row in 0..<canvas.height {
            for index in stride(from: row * canvas.bytesPerRow, to: row * canvas.bytesPerRow + canvas.width * 4, by: 4) {
                alpha += Double(pixels[index + 3])
                light += 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1]) + 0.0722 * Double(pixels[index + 2])
            }
        }
        return alpha > 0 ? light / alpha : nil
    }

    private static func redraw(_ photo: CGImage, width: Int, height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(photo, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }
}

/// Uma foto de um SVG: a página, o prazo e a entrega, uma vez só.
@MainActor
private final class SVGPhoto: NSObject, WKNavigationDelegate {
    private static let deadline = Duration.seconds(10)

    private let view: WKWebView
    private var finish: CheckedContinuation<CGImage?, Never>?

    static func take(of markup: String, size: CGSize) async -> CGImage? {
        await SVGPhoto(size: size).photo(of: markup)
    }

    private init(size: CGSize) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        // O dobro dos pontos, para a tela Retina.
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2), configuration: configuration)
        view.underPageBackgroundColor = .clear
        view.setValue(false, forKey: "drawsBackground")
        super.init()
        view.navigationDelegate = self
    }

    private func photo(of markup: String) async -> CGImage? {
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.deadline)
            if !Task.isCancelled { self?.end(nil) }
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { continuation in
            finish = continuation
            view.loadHTMLString(Self.page(markup), baseURL: nil)
        }
    }

    private static func page(_ markup: String) -> String {
        """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        <style>html,body{margin:0;overflow:hidden}img{display:block;width:100vw;height:100vh;object-fit:contain}</style>
        <img decoding="sync" src="data:image/svg+xml;base64,\(Data(markup.utf8).base64EncodedString())">
        """
    }

    private func end(_ image: CGImage?) {
        finish?.resume(returning: image)
        finish = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: view.bounds.width)
        webView.takeSnapshot(with: configuration) { [weak self] image, _ in
            self?.end(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { end(nil) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { end(nil) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { end(nil) }
}
