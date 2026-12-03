import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Repositório local e stack de um projeto. A pasta é conferida e a stack detectada pelo Helper
/// ao salvar; aqui só se digita ou escolhe.
struct RepositoryFields: View {
    @Binding var path: String
    @Binding var stack: String

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            HStack(alignment: .bottom, spacing: Tokens.Space.s8) {
                LabeledField(label: "Repositório (pasta local)", text: $path, prompt: "~/Dev/loja")
                Button("Escolher pasta…", action: choose)
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
            }
            LabeledField(label: "Stack", text: $stack, prompt: "Em branco: detectada pelos arquivos da pasta")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Usar esta pasta"
        panel.message = "Escolha a pasta do repositório do projeto."
        if !path.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        path = (url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// Folha "Configurar projeto" do detalhe da tarefa: só repositório e stack.
struct ProjectRepositorySheet: View {
    let model: TasksModel
    let project: Project
    let close: () -> Void
    @State private var path: String
    @State private var stack: String
    @State private var isSaving = false

    init(model: TasksModel, project: Project, close: @escaping () -> Void) {
        self.model = model
        self.project = project
        self.close = close
        self._path = State(initialValue: project.repositoryPath ?? "")
        self._stack = State(initialValue: project.stack ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s14) {
            HUDLabel("Configurar projeto \(project.name)").accessibilityAddTraits(.isHeader)
            Text("O Galileo lê o CLAUDE.md e a estrutura de pastas do repositório para escrever o prompt, e “Abrir no Claude Code” abre o Terminal nessa pasta.")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            RepositoryFields(path: $path, stack: $stack)
            if let notice = model.notice {
                Text(notice)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Tokens.Space.s8) {
                Spacer()
                Button("Cancelar", action: close).buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                Button("Salvar") {
                    Task {
                        isSaving = true
                        var changed = project
                        let folder = path.trimmingCharacters(in: .whitespacesAndNewlines)
                        let typed = stack.trimmingCharacters(in: .whitespacesAndNewlines)
                        // Pasta trocada: a stack antiga não vale mais; em branco, o Helper detecta de novo.
                        let folderChanged = folder != (project.repositoryPath ?? "")
                        changed.stack = typed.isEmpty || (folderChanged && typed == (project.stack ?? "")) ? nil : typed
                        changed.repositoryPath = folder.isEmpty ? nil : folder
                        if await model.saveProject(changed) { close() }
                        isSaving = false
                    }
                }
                .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                .disabled(isSaving)
            }
        }
        .padding(Tokens.Space.s20)
        .frame(width: Tokens.Size.banner)
        .background(Tokens.Colors.bgChrome)
        .preferredColorScheme(.dark)
    }
}

#if DEBUG
struct RepositoryFields_Previews: PreviewProvider {
    @MainActor
    private static func sheet(_ project: Project) -> some View {
        ProjectRepositorySheet(model: TasksModel(client: DemoRuntimeClient()), project: project) {}
    }

    static var previews: some View {
        RepositoryFields(path: .constant("~/dev/loja"), stack: .constant("Next.js + Tailwind"))
            .padding()
            .frame(width: Tokens.Size.popover)
            .background(Tokens.Colors.bgChrome)
            .preferredColorScheme(.dark)
            .previewDisplayName("Campos preenchidos")
        RepositoryFields(path: .constant(""), stack: .constant(""))
            .padding()
            .frame(width: Tokens.Size.popover)
            .background(Tokens.Colors.bgChrome)
            .preferredColorScheme(.dark)
            .previewDisplayName("Campos vazios")
        sheet(Project(name: "Site novo")).previewDisplayName("Folha · sem repositório")
        sheet(Project(name: "Loja", repositoryPath: "~/dev/loja", stack: "Next.js + Tailwind")).previewDisplayName("Folha · com repositório")
    }
}
#endif
