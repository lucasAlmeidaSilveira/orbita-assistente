import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import OrbitaCore

/// As imagens: o formato único em que o Órbita guarda cada uma e as mensagens que as citam.
@Suite("Imagens")
struct ImageTests {
    /// Uma imagem de teste: metade da esquerda vermelha, a da direita transparente, com localização
    /// e câmera nos metadados.
    static func sample(width: Int, height: Int, type: UTType = .png, metadata: Bool = true) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [:]
        if metadata {
            properties[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 23.55, kCGImagePropertyGPSLatitudeRef: "S"]
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFModel: "Câmera de teste"]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private static func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    /// A cor de um pixel da imagem, de 0 a 255.
    private static func pixel(_ data: Data, x: Int, y: Int) throws -> (red: Int, green: Int, blue: Int) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        }
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    @Test("A imagem grande vira JPEG que cabe no teto, sobre branco e sem localização nem câmera")
    func normalizesLargeImage() throws {
        let normalized = try ImageNormalizer.normalize(try Self.sample(width: 4_000, height: 1_000))
        #expect(normalized.width <= OrbitaImage.maxSide && normalized.height <= OrbitaImage.maxSide)
        #expect(normalized.width * normalized.height <= OrbitaImage.maxPixels)
        // A proporção fica: 4 por 1.
        #expect(abs(Double(normalized.width) / Double(normalized.height) - 4) < 0.05)
        #expect(normalized.data.count <= OrbitaImage.maxStoredBytes)
        let properties = try Self.properties(normalized.data)
        let source = try #require(CGImageSourceCreateWithData(normalized.data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFModel] == nil)
        // A metade transparente virou branco; a vermelha continua vermelha.
        let left = try Self.pixel(normalized.data, x: 10, y: normalized.height / 2)
        let right = try Self.pixel(normalized.data, x: normalized.width - 10, y: normalized.height / 2)
        #expect(left.red > 230 && left.green < 30 && left.blue < 30)
        #expect(right.red > 240 && right.green > 240 && right.blue > 240)
    }

    @Test("A imagem reduzida nunca passa do teto, e reduzir de novo não muda o tamanho")
    func idempotent() throws {
        for (width, height) in [(4_000, 3_000), (3_000, 4_000), (1_569, 1_000), (1_073, 1_073), (1_200, 959), (10_000, 10), (7, 9_000)] {
            let once = try ImageNormalizer.normalize(try Self.sample(width: width, height: height, metadata: false))
            #expect(once.width * once.height <= OrbitaImage.maxPixels, "\(width)×\(height)")
            #expect(max(once.width, once.height) <= OrbitaImage.maxSide, "\(width)×\(height)")
            let twice = try ImageNormalizer.normalize(once.data)
            #expect(twice.width == once.width && twice.height == once.height, "\(width)×\(height)")
        }
        // A conta não deixa folga à toa: 4000×3000 vai a 1237×928, a maior que cabe.
        #expect(ImageNormalizer.longSide(width: 4_000, height: 3_000) == 1_237)
        #expect(ImageNormalizer.longSide(width: 1_000, height: 800) == 1_000)
    }

    @Test("A imagem pequena fica do tamanho que tem")
    func keepsSmallImage() throws {
        let normalized = try ImageNormalizer.normalize(try Self.sample(width: 300, height: 200, type: .jpeg))
        #expect(normalized.width == 300 && normalized.height == 200)
    }

    @Test("O que não abre como imagem e o arquivo grande demais são recusados, cada um com o seu motivo")
    func refuses() throws {
        #expect(throws: ImageProblem.unreadable) { try ImageNormalizer.normalize(Data("não sou imagem".utf8)) }
        #expect(throws: ImageProblem.unreadable) { try ImageNormalizer.normalize(Data()) }
        #expect(throws: ImageProblem.tooLarge) { try ImageNormalizer.normalize(Data(count: OrbitaImage.maxSourceBytes + 1)) }
        #expect(ImageProblem.unreadable.text == "O arquivo não abre como imagem.")
        #expect(ImageProblem.tooLarge.text == "A imagem é grande demais.")
    }

    /// O JSON de um valor sem as chaves que versões antigas não gravavam.
    private static func without<Value: Encodable>(_ keys: [String], in value: Value) throws -> Data {
        var object = try #require(try JSONSerialization.jsonObject(with: try OrbitaJSON.encode(value)) as? [String: Any])
        for key in keys { object[key] = nil }
        return try JSONSerialization.data(withJSONObject: object)
    }

    @Test("Mensagens gravadas antes das imagens continuam abrindo, sem imagem; as novas voltam iguais do JSON")
    func oldMessagesDecode() throws {
        let image = UUID()
        let new = ConversationMessage(conversationID: UUID(), author: .user, text: "Oi", createdAt: Date(timeIntervalSince1970: 0), images: [image])
        #expect(try OrbitaJSON.decode(ConversationMessage.self, from: try OrbitaJSON.encode(new)).images == [image])
        let old = try OrbitaJSON.decode(ConversationMessage.self, from: try Self.without(["images"], in: new))
        #expect(old.images.isEmpty)
        #expect(old.text == "Oi" && old.id == new.id)

        let photo = AttachmentInfo(type: "image", mimeType: "image/jpeg", fileName: nil, size: 1_024)
        let withImage = IncomingMessage(
            id: "A2", chat: "5511@s.whatsapp.net", chatName: "Ana", isGroup: false, sender: "5511@s.whatsapp.net",
            senderName: "Ana", text: "", attachments: [photo], sentAt: Date(timeIntervalSince1970: 0)
        ).withImages([image])
        #expect(withImage.hasImage)
        #expect(try OrbitaJSON.decode(IncomingMessage.self, from: try OrbitaJSON.encode(withImage)).images == [image])
        #expect(withImage.replacingText("transcrição").images == [image])
        let oldIncoming = try OrbitaJSON.decode(
            IncomingMessage.self, from: try Self.without(["images", "mentionsMe", "quoted", "attachments"], in: withImage)
        )
        #expect(oldIncoming.images.isEmpty && oldIncoming.attachments.isEmpty && !oldIncoming.mentionsMe && oldIncoming.quoted == nil)
        #expect(!oldIncoming.hasImage)
    }

    @Test("O pedido do Lume a um agente leva as referências das imagens; sem o campo, vai sem nenhuma")
    func askAgentImages() throws {
        func turn(_ images: String) throws -> ReceptionTurn {
            try OrbitaJSON.decode(ReceptionTurn.self, from: #"""
                {"reply":"Pedi à Io.","read":{"kind":"none","agent":"","demand":""},
                 "actions":[{"kind":"askAgent","agent":"Io","planet":"","role":"","context":"","skills":[],"model":"","manual":"","routine":"","demand":"","title":"","details":"","priority":"","state":"","request":"Veja o print."\#(images)}]}
                """#)
        }
        #expect(try turn(#","images":["i1","i2"]"#).actions == [.askAgent(name: "Io", request: "Veja o print.", images: ["i1", "i2"])])
        #expect(try turn("").actions == [.askAgent(name: "Io", request: "Veja o print.")])
        #expect(ReceptionTurn.jsonSchema.contains(#""images":{"items":{"type":"string"},"type":"array"}"#))
    }
}
