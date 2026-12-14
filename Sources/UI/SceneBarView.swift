import SwiftUI

struct SceneBarView: View {
    let scenes: [DisplayScene]
    let activeSceneID: String?
    let displays: [DisplayState]
    let canSaveScene: Bool
    let defaultSaveName: String
    let onApply: (DisplayScene) -> Void
    let onSaveNew: (String) -> Void
    let onRename: (String, String) -> Void
    let onDelete: (String) -> Void

    private enum ComposerMode: Equatable {
        case none
        case create
        case rename(sceneID: String)
    }

    @State private var composerMode: ComposerMode = .none
    @State private var inputText: String = ""
    @FocusState private var isInputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SCENES")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .kerning(0.5)

                Spacer()

                if composerMode == .none {
                    Button {
                        inputText = defaultSaveName
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            composerMode = .create
                        }
                        isInputFocused = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("Save")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(canSaveScene ? Color.accentColor : Color.secondary.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSaveScene)
                    .help(canSaveScene ? "Save current display arrangement as a scene" : "Toggle a display arrangement first to save as a custom scene")
                }
            }
            .padding(.horizontal, 14)

            if composerMode != .none {
                inlineComposer
                    .padding(.horizontal, 14)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(scenes) { scene in
                        ScenePillView(
                            scene: scene,
                            isActive: activeSceneID == scene.id,
                            displays: displays,
                            onApply: { onApply(scene) },
                            onStartRename: {
                                inputText = scene.name
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    composerMode = .rename(sceneID: scene.id)
                                }
                                isInputFocused = true
                            },
                            onDelete: { onDelete(scene.id) }
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 2)
            }
            .frame(height: 30)
            .mask(
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 8)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 16)
                }
            )
        }
    }

    // MARK: - Scene Composer

    private var inlineComposer: some View {
        HStack(spacing: 6) {
            TextField(
                composerMode == .create ? "Scene name…" : "Rename scene…",
                text: $inputText
            )
            .textFieldStyle(.plain)
            .font(.system(size: 11.5))
            .focused($isInputFocused)
            .onSubmit { commitComposer() }
            .onExitCommand { cancelComposer() }

            Button("Cancel") {
                cancelComposer()
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)

            Button(composerMode == .create ? "Save" : "Done") {
                commitComposer()
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .buttonStyle(.plain)
            .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.75)
                )
        )
    }

    private func commitComposer() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        switch composerMode {
        case .none:
            break
        case .create:
            onSaveNew(trimmed)
        case .rename(let sceneID):
            onRename(sceneID, trimmed)
        }
        cancelComposer()
    }

    private func cancelComposer() {
        isInputFocused = false
        withAnimation(.easeOut(duration: 0.16)) {
            composerMode = .none
        }
    }
}

// MARK: - Scene Pill

private struct ScenePillView: View {
    let scene: DisplayScene
    let isActive: Bool
    let displays: [DisplayState]
    let onApply: () -> Void
    let onStartRename: () -> Void
    let onDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        Button(action: onApply) {
            HStack(spacing: 5) {
                // Proportional mini display-state indicator dots
                HStack(spacing: 2) {
                    ForEach(displays) { display in
                        let isOnInScene = scene.state[String(display.id)] ?? false
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(isOnInScene ? dotActiveFill : Color.clear)
                            .overlay(
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .strokeBorder(
                                        isOnInScene ? Color.clear : dotInactiveStroke,
                                        lineWidth: 0.75
                                    )
                            )
                            .frame(width: display.isBuiltin ? 4.5 : 6, height: 4.5)
                    }
                }

                Text(scene.name)
                    .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(isActive ? Color.accentColor : Color.primary.opacity(isHovering ? 0.95 : 0.82))
            .background {
                Capsule()
                    .fill(pillFill)
                    .overlay {
                        Capsule()
                            .strokeBorder(pillBorder, lineWidth: isActive ? 1.0 : 0.75)
                    }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .contextMenu {
            Button("Apply Scene") { onApply() }
            if !scene.isBuiltIn {
                Divider()
                Button("Rename…") { onStartRename() }
                Button("Delete", role: .destructive) { onDelete() }
            }
        }
    }

    private var pillFill: Color {
        if isActive {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14)
        }
        if isHovering {
            return Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
        }
        return Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055)
    }

    private var pillBorder: Color {
        if isActive {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.55 : 0.45)
        }
        return Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)
    }

    private var dotActiveFill: Color {
        isActive ? Color.accentColor : Color.primary.opacity(0.72)
    }

    private var dotInactiveStroke: Color {
        isActive ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.32)
    }
}
