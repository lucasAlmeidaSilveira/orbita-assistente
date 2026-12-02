// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Orbita",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Orbita", targets: ["Orbita"]),
        .executable(name: "OrbitaHelper", targets: ["OrbitaHelper"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.0"),
    ],
    targets: [
        // Domínio e contratos. Não depende de nada além do Foundation.
        .target(name: "OrbitaCore"),

        // Persistência: um único SQLite via GRDB.
        .target(
            name: "OrbitaStore",
            dependencies: ["OrbitaCore", .product(name: "GRDB", package: "GRDB.swift")]
        ),

        // Protocolo LLMProvider, adaptadores e Keychain.
        .target(name: "OrbitaProviders", dependencies: ["OrbitaCore"]),

        // Fontes de eventos: WhatsApp (bridge por JSON-RPC, filtro de escuta); métricas depois.
        .target(name: "OrbitaConnectors", dependencies: ["OrbitaCore"]),

        // Barramento, agentes, portões, scheduler e o servidor XPC.
        .target(
            name: "OrbitaRuntime",
            dependencies: ["OrbitaCore", "OrbitaStore", "OrbitaProviders", "OrbitaConnectors"],
            resources: [.copy("Prompts")]
        ),

        // Tokens e componentes visuais. Só depende do Core.
        .target(
            name: "OrbitaDesign",
            dependencies: ["OrbitaCore"],
            resources: [.copy("Fonts")]
        ),

        // Interface SwiftUI. Fala com o Helper só pelo RuntimeClient (XPC).
        .executableTarget(name: "Orbita", dependencies: ["OrbitaCore", "OrbitaDesign"]),

        // Processo em segundo plano que roda o runtime.
        .executableTarget(name: "OrbitaHelper", dependencies: ["OrbitaRuntime"]),

        // Bridge de mentira e utilidades comuns aos testes. Não entra em nenhum produto.
        .target(name: "OrbitaTestSupport", dependencies: ["OrbitaCore", "OrbitaConnectors"], path: "Tests/OrbitaTestSupport"),

        .testTarget(name: "OrbitaCoreTests", dependencies: ["OrbitaCore"]),
        .testTarget(name: "OrbitaStoreTests", dependencies: ["OrbitaStore"]),
        .testTarget(name: "OrbitaProvidersTests", dependencies: ["OrbitaProviders"]),
        .testTarget(name: "OrbitaConnectorsTests", dependencies: ["OrbitaConnectors", "OrbitaTestSupport"]),
        .testTarget(name: "OrbitaRuntimeTests", dependencies: ["OrbitaRuntime", "OrbitaTestSupport"]),
        .testTarget(name: "OrbitaDesignTests", dependencies: ["OrbitaDesign"]),
        .testTarget(
            name: "OrbitaTests",
            dependencies: ["Orbita", "OrbitaCore", "OrbitaDesign", "OrbitaProviders", "OrbitaRuntime", "OrbitaStore"]
        ),
    ]
)
