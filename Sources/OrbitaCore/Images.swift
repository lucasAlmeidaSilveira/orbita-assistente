import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// As imagens do Órbita: as que o usuário anexa na conversa e as fotos do WhatsApp das conversas
/// escutadas. Toda imagem é guardada num formato só (`ImageNormalizer`): JPEG, sem metadados, do
/// tamanho que o modelo lê sem reduzir de novo.
public enum OrbitaImage {
    /// O lado maior e a área, em pixels. Acima disso a Anthropic reduz a imagem antes de ler; reduzir
    /// aqui deixa o arquivo pequeno e cada imagem perto de 1.600 tokens.
    public static let maxSide = 1_568
    public static let maxPixels = 1_150_000
    public static let quality = 0.85
    public static let mediaType = "image/jpeg"
    /// Quantas imagens uma mensagem do usuário leva.
    public static let perMessage = 4
    /// Arquivo original maior que isto nem é aberto.
    public static let maxSourceBytes = 40 * 1024 * 1024
    /// Imagem com mais pixels que isto (declarados no arquivo) nem é aberta: abrir pediria memória demais.
    public static let maxSourcePixels = 120_000_000
    /// A imagem já no formato do Órbita nunca passa disto.
    public static let maxStoredBytes = 4 * 1024 * 1024
}

public enum ImageProblem: Error, Equatable, Sendable {
    /// Não abre como imagem.
    case unreadable
    /// Arquivo ou imagem grande demais para abrir.
    case tooLarge

    public var text: String {
        switch self {
        case .unreadable: "O arquivo não abre como imagem."
        case .tooLarge: "A imagem é grande demais."
        }
    }
}

/// Uma imagem no formato do Órbita.
public struct NormalizedImage: Sendable, Hashable {
    public let data: Data
    public let width: Int
    public let height: Int

    public init(data: Data, width: Int, height: Int) {
        self.data = data
        self.width = width
        self.height = height
    }
}

public enum ImageNormalizer {
    /// Abre a imagem (JPEG, PNG, HEIC, WebP, GIF…), aplica a orientação da câmera, reduz para caber em
    /// `maxSide` e `maxPixels` e grava em JPEG, sobre fundo branco (o JPEG não tem transparência) e
    /// sem metadados: localização, câmera e data ficam para trás. De um arquivo animado, só o primeiro
    /// quadro. Imagem menor que o teto fica do tamanho que tem.
    public static func normalize(_ data: Data) throws -> NormalizedImage {
        guard data.count <= OrbitaImage.maxSourceBytes else { throw ImageProblem.tooLarge }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetType(source) != nil, CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0
        else { throw ImageProblem.unreadable }
        guard width * height <= OrbitaImage.maxSourcePixels else { throw ImageProblem.tooLarge }

        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide(width: width, height: height),
        ]
        guard let reduced = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary) else {
            throw ImageProblem.unreadable
        }
        let flat = try flatten(reduced)
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ImageProblem.unreadable
        }
        CGImageDestinationAddImage(destination, flat, [kCGImageDestinationLossyCompressionQuality: OrbitaImage.quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ImageProblem.unreadable }
        guard output.length <= OrbitaImage.maxStoredBytes else { throw ImageProblem.tooLarge }
        return NormalizedImage(data: output as Data, width: flat.width, height: flat.height)
    }

    /// O lado maior da imagem reduzida. O ImageIO arredonda o lado menor para o inteiro mais
    /// próximo, então a conta supõe o arredondamento para cima: assim a imagem nunca passa da área,
    /// e reduzir de novo uma imagem já no formato não muda nada.
    static func longSide(width: Int, height: Int) -> Int {
        let long = max(width, height)
        let short = min(width, height)
        var side = min(long, OrbitaImage.maxSide)
        func area(_ side: Int) -> Int {
            side * Int((Double(short) * Double(side) / Double(long)).rounded(.up))
        }
        while side > 1, area(side) > OrbitaImage.maxPixels { side -= 1 }
        return side
    }

    /// A imagem desenhada sobre branco, em sRGB e sem canal alfa.
    private static func flatten(_ image: CGImage) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { throw ImageProblem.unreadable }
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(frame)
        context.interpolationQuality = .high
        context.draw(image, in: frame)
        guard let flat = context.makeImage() else { throw ImageProblem.unreadable }
        return flat
    }
}
