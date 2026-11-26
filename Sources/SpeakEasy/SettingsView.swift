import SwiftUI

struct SettingsView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var settings: AppSettings

    @State private var launchAtLogin = LoginItemManager.isEnabled()

    var body: some View {
        Form {
            Section("Gemma Transkriptions-Modell (Ollama)") {
                HStack {
                    Text("Status:")
                    Circle()
                        .fill(controller.ollamaReachable ? Color.green : Color.red)
                        .frame(width: 9, height: 9)
                    Text(controller.ollamaReachable ? "Ollama aktiv" : "Ollama nicht erreichbar")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Neu prüfen") {
                        Task { await controller.refreshOllamaStatus() }
                    }
                }

                if controller.availableModels.isEmpty {
                    TextField("Modellname", text: $settings.selectedModel)
                } else {
                    Picker("Modell", selection: $settings.selectedModel) {
                        ForEach(controller.availableModels, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                }

                TextField("Ollama URL", text: $settings.ollamaBaseURL)
                Toggle("Ollama automatisch starten falls nötig", isOn: $settings.autoStartOllama)
            }

            Section("Bild- & Screenshot-Pfad") {
                LabeledContent("Ordner") {
                    Text(settings.photoWatchPath)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                HStack {
                    Button("Ordner wählen…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        panel.directoryURL = URL(fileURLWithPath: settings.photoWatchPath, isDirectory: true)
                        if panel.runModal() == .OK, let url = panel.url {
                            settings.photoWatchPath = url.path
                        }
                    }
                    Button("Neuestes Bild ins Clipboard") {
                        controller.copyLatestImageFromWatchPath()
                    }
                }
            }

            Section("Workflow & System") {
                Toggle("Icon dauerhaft bei Anmeldung in Menüleiste starten", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        LoginItemManager.setEnabled(enabled)
                    }
                Toggle("Transkription nach Abschluss automatisch zusätzlich kopieren", isOn: $settings.autoCopyOnFinish)
            }

            Section("Globale Tastenkürzel (überall aktiv)") {
                LabeledContent("Aufnahme starten / beenden", value: "⌥⌘I (Option + Command + I)")
                LabeledContent("In Zwischenablage kopieren", value: "⌃⌘C (Control + Command + C)")
            }

            Section("Textdatei für spätere Kalender-Erinnerungen") {
                LabeledContent("Datei") {
                    Text(controller.recordsStore.textFileURL.path)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                HStack {
                    Button("records.txt öffnen") {
                        NSWorkspace.shared.open(controller.recordsStore.textFileURL)
                    }
                    Button("Im Finder zeigen") {
                        NSWorkspace.shared.activateFileViewerSelecting([controller.recordsStore.textFileURL])
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 440)
    }
}
