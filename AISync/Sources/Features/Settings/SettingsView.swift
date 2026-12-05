import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var sourceName = ""
    @State private var sourceProvider: ProviderID = .codex
    @State private var newBindingName = ""
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    PageHeading(title: "Settings", subtitle: "Paths, executable locations, and local inputs stay on this Mac. Saving invalidates an existing comparison; it never uploads files.")
                    SettingsSection(title: "Provider locations", systemImage: "folder.badge.gearshape") {
                        VStack(alignment: .leading, spacing: 14) {
                            ProviderLabel(provider: .codex).font(AppTheme.sectionTitle)
                            location("Codex root", path: $model.preferences.codexRoot, directory: true)
                            location("Codex skills", path: $model.preferences.codexSkillsRoot, directory: true)
                            executableLocation("Codex executable", path: $model.preferences.codexExecutable)
                            Divider().overlay(AppTheme.separator).padding(.vertical, 4)
                            ProviderLabel(provider: .claude).font(AppTheme.sectionTitle)
                            location("Claude Code root", path: $model.preferences.claudeRoot, directory: true)
                            location("Claude user configuration", path: $model.preferences.claudeConfiguration, directory: false)
                            executableLocation("Claude executable", path: $model.preferences.claudeExecutable)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Choose absolute executable paths to read provider CLI plugin inventories. Unsupported inventories remain unavailable; no deletion is inferred.")
                            Text("Updating Codex MCP settings rewrites TOML formatting and comments. Review the portable fields and this formatting change before applying; a protected backup retains the original file.")
                        }.font(AppTheme.body).foregroundStyle(AppTheme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    SettingsSection(title: "Shared skill folders", systemImage: "folder.badge.person.crop") {
                        Text("Allow existing skill links to use these folders. Downloads edit the original folder and can affect both Codex and Claude Code. AISync does not recreate links or folder layouts on another Mac.")
                            .font(AppTheme.caption).foregroundStyle(AppTheme.muted).fixedSize(horizontal: false, vertical: true)
                        ForEach(ProviderID.allCases, id: \.self) { provider in
                            VStack(alignment: .leading, spacing: 10) {
                                ProviderLabel(provider: provider).font(AppTheme.sectionTitle)
                                let folders = model.preferences.sharedSkillRoots(provider)
                                if folders.isEmpty {
                                    Text("No shared folders allowed.").foregroundStyle(AppTheme.muted)
                                }
                                ForEach(folders, id: \.path) { folder in
                                    HStack(alignment: .top, spacing: 12) {
                                        Text(folder.path).font(AppTheme.code).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Button("Remove", systemImage: "minus.circle") { removeSharedSkillRoot(folder.path, provider: provider) }
                                            .labelStyle(.iconOnly)
                                            .accessibilityLabel("Remove shared skill folder for \(provider.title): \(folder.path)")
                                    }
                                }
                                Button(actionTitle: "Choose folder…") { chooseSharedSkillRoot(provider) }
                                    .accessibilityLabel("Choose shared skill folder for \(provider.title)")
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text("Folder permissions take effect when you save local settings.").font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                    }.disabled(model.busy)
                    SettingsSection(title: "Authored local plugin sources", systemImage: "puzzlepiece.extension") {
                        Text("Select an authored marketplace directory or restoration destination. Installation caches cannot be used as sources.")
                            .font(AppTheme.caption).foregroundStyle(AppTheme.muted).fixedSize(horizontal: false, vertical: true)
                        ForEach(ProviderID.allCases, id: \.self) { provider in
                            let sources = provider == .codex ? model.preferences.codexSources : model.preferences.claudeSources
                            ForEach(sources.keys.sorted(), id: \.self) { name in
                                HStack(alignment: .top, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text("\(provider.title): \(name)")
                                        Text(sources[name] ?? "").font(AppTheme.code).foregroundStyle(AppTheme.muted).textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    Button("Remove", systemImage: "minus.circle") {
                                        if provider == .codex { model.preferences.codexSources.removeValue(forKey: name) }
                                        else { model.preferences.claudeSources.removeValue(forKey: name) }
                                    }.labelStyle(.iconOnly)
                                        .accessibilityLabel("Remove \(provider.title) source \(name)")
                                }
                            }
                        }
                        HStack(alignment: .bottom, spacing: 12) {
                            VStack(alignment: .leading, spacing: 7) {
                                Text("Provider").font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                                Picker("Provider", selection: $sourceProvider) { ForEach(ProviderID.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden()
                            }.frame(width: 155)
                            VStack(alignment: .leading, spacing: 7) {
                                Text("Source ID").font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                                TextField("Source ID", text: $sourceName).textFieldStyle(.roundedBorder)
                            }
                        }
                        Button(actionTitle: "Choose folder…") { chooseSource() }.disabled(sourceName.isEmpty || sourceName.contains("/"))
                    }
                    SettingsSection(title: "Local bindings", systemImage: "lock.shield") {
                        Text("Secret values and machine paths are stored in a protected local file and supplied only to the provider's configuration. Existing local values are retained. Values entered here are never shown in the remote comparison.")
                            .font(AppTheme.caption).foregroundStyle(AppTheme.muted).fixedSize(horizontal: false, vertical: true)
                        ForEach(Array(Set(model.requiredBindingNames + Array(model.bindingInputs.keys))).sorted(), id: \.self) { name in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(name).font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                                SecureField(name, text: Binding(get: { model.bindingInputs[name] ?? "" }, set: { model.bindingInputs[name] = $0 })).textFieldStyle(.roundedBorder)
                            }
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Binding name from a missing-input error").font(AppTheme.caption).foregroundStyle(AppTheme.muted)
                            HStack(spacing: 10) {
                                TextField("Binding name from a missing-input error", text: $newBindingName).textFieldStyle(.roundedBorder)
                                Button(actionTitle: "Add input") { model.bindingInputs[newBindingName] = ""; newBindingName = "" }.disabled(newBindingName.isEmpty)
                            }
                        }
                    }
                }.padding(AppTheme.pagePadding).frame(maxWidth: 800, alignment: .leading).frame(maxWidth: .infinity)
            }
            Divider().overlay(AppTheme.separator)
            HStack(spacing: 12) {
                Link("Privacy Policy", destination: URL(string: "https://raw.githubusercontent.com/E-know/E-know.github.io/main/aisync/privacy-policy.txt")!)
                if model.account != nil { Button(actionTitle: "Sign out of GitHub", role: .destructive) { model.signOut() }.disabled(model.busy) }
                Spacer(minLength: 0)
                Button(actionTitle: "Save local settings") { model.saveSettings() }.buttonStyle(.borderedProminent).disabled(model.busy)
            }.padding(.horizontal, AppTheme.pagePadding).padding(.vertical, 16)
                .background(AppTheme.canvas)
        }
        .font(AppTheme.body).foregroundStyle(AppTheme.ink).tint(AppTheme.accent)
        .controlSize(.large).background(AppTheme.canvas)
    }
    private func executableLocation(_ label: String, path: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            location(label, path: path, directory: false)
            if !path.wrappedValue.hasPrefix("/") || !FileManager.default.isExecutableFile(atPath: path.wrappedValue) {
                Label("Plugins will not be checked until you choose a valid executable and save.", systemImage: "exclamationmark.circle")
                    .font(AppTheme.body).foregroundStyle(AppTheme.warning)
            }
        }
    }
    private func location(_ label: String, path: Binding<String>, directory: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(AppTheme.caption).foregroundStyle(AppTheme.muted)
            HStack(spacing: 10) {
                TextField(label, text: path).font(AppTheme.code).textFieldStyle(.roundedBorder)
                Button(actionTitle: "Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = directory; panel.canChooseFiles = !directory; panel.allowsMultipleSelection = false
                    panel.prompt = "Choose"
                    if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
                }.accessibilityLabel("Choose \(label)")
            }
        }
    }
    private func removeSharedSkillRoot(_ path: String, provider: ProviderID) {
        if provider == .codex { model.preferences.codexSharedSkillRoots?.removeAll { $0 == path } }
        else { model.preferences.claudeSharedSkillRoots?.removeAll { $0 == path } }
    }
    private func chooseSharedSkillRoot(_ provider: ProviderID) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        let folder = selected.resolvingSymlinksInPath().standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
        var isDirectory = ObjCBool(false)
        guard folder.path != "/", folder.path != home.path,
              FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue,
              FileManager.default.isReadableFile(atPath: folder.path) else {
            model.error = "Choose a readable skill folder. The filesystem root and your home folder cannot be allowed."
            return
        }
        guard !model.preferences.sharedSkillRoots(provider).contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL == folder }) else { return }
        let alert = NSAlert()
        alert.messageText = "Allow shared skill folder for \(provider.title)?"
        alert.informativeText = "\(folder.path)\n\nExisting skill links may read this folder. Downloads edit the original files and can affect both providers. Links and folder layouts are not recreated on another Mac. This permission takes effect when you save local settings."
        alert.addButton(withTitle: "Allow folder")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if provider == .codex { model.preferences.codexSharedSkillRoots = (model.preferences.codexSharedSkillRoots ?? []) + [folder.path] }
        else { model.preferences.claudeSharedSkillRoots = (model.preferences.claudeSharedSkillRoots ?? []) + [folder.path] }
    }
    private func chooseSource() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try SafeFileStore.validateRelativePaths([sourceName]); try LocalPluginSources.validateSelection(url)
                if sourceProvider == .codex { model.preferences.codexSources[sourceName] = url.path }
                else { model.preferences.claudeSources[sourceName] = url.path }
                sourceName = ""
            } catch { model.error = error.localizedDescription }
        }
    }
}
