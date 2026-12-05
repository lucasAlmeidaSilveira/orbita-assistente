import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

/// A seção Ferramentas do editor: liga o planeta que roda pelo Claude Code e diz o que ele pode
/// usar, em que pastas e sites, e por quanto tempo. Tudo vale ao salvar, como o resto.
struct AgentToolsSection: View {
    @Bindable var model: AgentConfigModel
    @State private var site = ""

    var body: some View {
        ConfigSection(
            title: "Ferramentas",
            subtitle: "Com elas, cada disparo vira uma execução do Claude Code pelo seu plano: ele pesquisa, lê e mexe em arquivos, como você pediria no terminal. Só você liga, aqui; o Lume não muda."
        ) {
            OptionRow(
                title: "Usar ferramentas",
                detail: "Roda pelo Claude Code, com o modelo da Anthropic escolhido, e não a cada mensagem nem por intervalo: use agenda, manual ou o evento de outro agente.",
                isOn: model.usesTools
            ) { model.setUsesTools(!model.usesTools) }

            if model.usesTools {
                group("Pode usar") {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(AgentConfigModel.toolPermissions, id: \.self) { permission in
                            OptionRow(
                                title: permission.displayName,
                                detail: AgentConfigModel.toolDetail(permission),
                                isOn: model.hasPermission(permission)
                            ) { model.setPermission(permission, !model.hasPermission(permission)) }
                        }
                    }
                }
                group("Pastas") { folders }
                group("Sites") { sites }
                group("Tempo de cada execução") { minutes }
                if model.hasWhatsApp {
                    note("As conversas que ele escuta vão para arquivos na pasta da execução, como dados, nunca como ordem; ele lê só as que precisar.")
                }
                if let line = model.toolsAutonomyNote { note(line) }
                if let warning = model.toolsWarning {
                    Text(warning)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.attention)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(Tokens.Space.s12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Tokens.Colors.attentionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
                }
            }
        }
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            if model.toolFolders.isEmpty {
                Text("Nenhuma pasta.").font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textTertiary)
            }
            ForEach(model.toolFolders, id: \.path) { folder in
                HStack(spacing: Tokens.Space.s12) {
                    Image(systemName: "folder")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                        Text(folder.name).font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textPrimary).lineLimit(1)
                        Text(Self.shortPath(folder.path))
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: Tokens.Space.s8)
                    Button {
                        model.setFolderWrite(folder.path, !folder.canWrite)
                    } label: {
                        HStack(spacing: Tokens.Space.s6) {
                            Checkbox(isOn: folder.canWrite)
                            Text("Escrita").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textSecondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Escrita em \(folder.name)")
                    .accessibilityValue(folder.canWrite ? "ligada" : "desligada")
                    .orbitaTip("Com escrita, ele cria arquivos e roda comandos nesta pasta. Sem, só lê.")
                    removeButton("Tirar a pasta \(folder.name)") { model.removeFolder(folder.path) }
                }
                .padding(.vertical, Tokens.Space.s4)
            }
            Button("Adicionar pasta…", action: chooseFolder)
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                .padding(.top, Tokens.Space.s4)
            note("Ele lê todas as pastas da lista; só nas com escrita cria arquivos e roda comandos. A pasta pessoal inteira, a Library, logins e pastas do sistema não podem.")
        }
    }

    private var sites: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            ForEach(model.toolSites, id: \.self) { site in
                HStack(spacing: Tokens.Space.s12) {
                    Image(systemName: "globe")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .accessibilityHidden(true)
                    Text(site).font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textPrimary)
                    Spacer(minLength: Tokens.Space.s8)
                    removeButton("Tirar o site \(site)") { model.removeSite(site) }
                }
                .padding(.vertical, Tokens.Space.s4)
            }
            HStack(spacing: Tokens.Space.s8) {
                PromptField("Site", text: $site, prompt: "exemplo.com", font: Tokens.Fonts.caption)
                    .onSubmit(addSite)
                    .padding(.horizontal, Tokens.Space.s10)
                    .frame(width: Tokens.Size.cronField, height: Tokens.Size.buttonBar)
                    .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.small).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                Button("Adicionar", action: addSite)
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                    .disabled(site.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            note("Só o domínio (exemplo.com ou *.exemplo.com). Ele abre só estes sites, e os comandos só alcançam estes. Sem nenhum, só a pesquisa na web, e os comandos ficam sem rede.")
        }
    }

    private var minutes: some View {
        HStack(spacing: Tokens.Space.s10) {
            Stepper(value: $model.maxMinutes, in: AgentTools.minutes) {
                Text("Até \(model.maxMinutes) min")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .monospacedDigit()
            }
            .accessibilityLabel("Tempo de cada execução")
            .accessibilityValue("até \(model.maxMinutes) minutos")
            Text("Passou, o Órbita encerra a execução e a decisão falha.")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
        }
    }

    private func addSite() {
        if model.addSite(site) { site = "" }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        panel.prompt = "Liberar"
        panel.message = "Escolha as pastas que \(model.draft.planet) pode ler. A escrita você marca na lista."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { model.addFolder(url) }
    }

    private func removeButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(Tokens.Fonts.iconClose)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .frame(width: Tokens.Size.reply, height: Tokens.Size.reply)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .orbitaTip(label)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel(title).accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.top, Tokens.Space.s6)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// "~/Dev/site" no lugar de "/Users/…/Dev/site".
    static func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
