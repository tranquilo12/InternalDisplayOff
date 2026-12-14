import SwiftUI
import AppKit

struct PopoverView: View {
    @Bindable var displayManager: DisplayManager
    @Bindable var sceneManager: SceneManager
    @Bindable var launchManager: LaunchManager
    @Bindable var hotkeyManager: HotkeyManager
    @Bindable var brightnessStore: BrightnessStore
    var onQuit: () -> Void

    @State private var showingSettings = false
    @State private var isHoveringQuit = false
    @State private var isHoveringSettings = false
    @State private var draftEnabled: [CGDirectDisplayID: Bool] = [:]

    init(
        displayManager: DisplayManager = .shared,
        sceneManager: SceneManager = .shared,
        launchManager: LaunchManager = .shared,
        hotkeyManager: HotkeyManager = .shared,
        brightnessStore: BrightnessStore = .shared,
        onQuit: @escaping () -> Void
    ) {
        self.displayManager = displayManager
        self.sceneManager = sceneManager
        self.launchManager = launchManager
        self.hotkeyManager = hotkeyManager
        self.brightnessStore = brightnessStore
        self.onQuit = onQuit
    }

    // MARK: - Draft Helpers

    private var displays: [DisplayState] { displayManager.displays }
    private var onCount: Int { displayManager.enabledDisplayCount }

    private func isDraftOn(_ id: CGDirectDisplayID) -> Bool {
        draftEnabled[id] ?? (displays.first(where: { $0.id == id })?.isEnabled ?? false)
    }

    private var draftOnCount: Int {
        displays.filter { isDraftOn($0.id) }.count
    }

    private var stagedChangeCount: Int {
        displays.filter { draftEnabled[$0.id] != nil && draftEnabled[$0.id] != $0.isEnabled }.count
    }

    private var isDirty: Bool { stagedChangeCount > 0 }

    private func stageToggle(_ id: CGDirectDisplayID) -> Bool {
        let currentlyDraftOn = isDraftOn(id)
        if currentlyDraftOn && draftOnCount <= 1 {
            return false
        }
        withAnimation(.easeInOut(duration: 0.16)) {
            let actual = displays.first(where: { $0.id == id })?.isEnabled
            let next = !currentlyDraftOn
            if next == actual {
                draftEnabled.removeValue(forKey: id)
            } else {
                draftEnabled[id] = next
            }
        }
        return true
    }

    private func resetDraft() {
        withAnimation(.easeInOut(duration: 0.16)) {
            draftEnabled.removeAll()
        }
    }

    private func applyDraft() {
        let state = Dictionary(uniqueKeysWithValues: displays.map { (String($0.id), isDraftOn($0.id)) })
        displayManager.applySceneState(state, sceneName: "Custom")
        draftEnabled.removeAll()
    }

    // MARK: - Body

    var body: some View {
        let allScenes = sceneManager.allScenes(for: displays)
        let activeScene = sceneManager.matchedScene(displays: displays, among: allScenes)

        Group {
            if showingSettings {
                SettingsView(
                    displayManager: displayManager,
                    launchManager: launchManager,
                    hotkeyManager: hotkeyManager,
                    onBack: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            showingSettings = false
                        }
                    }
                )
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else {
                mainDisplaysContent(allScenes: allScenes, activeScene: activeScene)
                    .transition(.opacity.combined(with: .move(edge: .leading)))
            }
        }
        .frame(width: 364)
        .onAppear {
            draftEnabled.removeAll()
            brightnessStore.refresh(for: displayManager.enabledExternalDisplays)
        }
        .onChange(of: displayManager.displays) { _, newDisplays in
            pruneStaleDrafts(against: newDisplays)
            brightnessStore.refresh(for: displayManager.enabledExternalDisplays)
        }
    }

    // MARK: - Main Displays Page

    private func mainDisplaysContent(
        allScenes: [DisplayScene],
        activeScene: DisplayScene?
    ) -> some View {
        let canSaveScene = activeScene == nil && displays.count > 1 && onCount < displays.count

        return VStack(spacing: 0) {
            headerView(activeScene: activeScene)

            SpatialDisplayMapView(
                displays: displays,
                draftEnabled: draftEnabled,
                onStageToggle: { stageToggle($0) },
                onImmediateToggle: { displayManager.toggle($0) },
                onSolo: { displayManager.solo($0) }
            )
            .padding(.horizontal, 14)
            .padding(.top, 2)
            .padding(.bottom, 10)

            actionBarSection
                .padding(.horizontal, 14)
                .padding(.bottom, 12)

            if !brightnessStore.items.isEmpty {
                Divider().opacity(0.3).padding(.horizontal, 14)

                BrightnessControlSection(items: brightnessStore.items) { displayID, value in
                    brightnessStore.setBrightness(
                        value,
                        for: displayID,
                        externals: displayManager.enabledExternalDisplays
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }

            if !allScenes.isEmpty {
                Divider().opacity(0.3).padding(.horizontal, 14)

                SceneBarView(
                    scenes: allScenes,
                    activeSceneID: activeScene?.id,
                    displays: displays,
                    canSaveScene: canSaveScene,
                    defaultSaveName: "Custom \(sceneManager.userScenes.count + 1)",
                    onApply: { scene in
                        draftEnabled.removeAll()
                        displayManager.applySceneState(scene.state, sceneName: scene.name)
                    },
                    onSaveNew: { name in
                        let state = Dictionary(uniqueKeysWithValues: displays.map { (String($0.id), $0.isEnabled) })
                        let scene = DisplayScene(
                            id: "user-\(Int(Date().timeIntervalSince1970))",
                            name: name,
                            state: state,
                            isBuiltIn: false
                        )
                        sceneManager.save(scene)
                        ToastManager.shared.showToast(message: "Saved \"\(name)\"", symbol: "checkmark.circle")
                    },
                    onRename: { id, newName in
                        sceneManager.rename(id, to: newName)
                    },
                    onDelete: { id in
                        sceneManager.delete(id)
                    }
                )
                .padding(.vertical, 10)
            }

            if let error = displayManager.lastError {
                errorBanner(error)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }

            Divider().opacity(0.3)

            footerView
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
    }

    // MARK: - Header

    private func headerView(activeScene: DisplayScene?) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(headerTintColor.opacity(0.16))
                    .frame(width: 28, height: 28)
                Image(systemName: headerSymbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(headerTintColor)
                    .contentTransition(.symbolEffect(.replace))
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text("Displays")
                    .font(.system(size: 13.5, weight: .semibold))
                Text(headerSubtitle(activeScene: activeScene))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 6) {
                // Active display count pill
                HStack(spacing: 4.5) {
                    Circle()
                        .fill(onCount < displays.count ? Color.orange : Color.green)
                        .frame(width: 6, height: 6)
                    Text("\(onCount)/\(displays.count)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.primary.opacity(0.06)))

                // Settings toggle button
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        showingSettings = true
                    }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isHoveringSettings ? .primary : .secondary)
                        .frame(width: 26, height: 26)
                        .background(
                            Circle().fill(
                                isHoveringSettings ? Color.primary.opacity(0.1) : Color.primary.opacity(0.05)
                            )
                        )
                }
                .buttonStyle(.plain)
                .onHover { isHoveringSettings = $0 }
                .help("Settings")
                .accessibilityLabel("Settings")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var headerSymbol: String {
        if displayManager.isInternalDisplayOff {
            return "laptopcomputer.slash"
        }
        if displays.count > 1 && onCount == displays.count {
            return "display.2"
        }
        return "display"
    }

    private var headerTintColor: Color {
        displayManager.isInternalDisplayOff ? .orange : .accentColor
    }

    private func headerSubtitle(activeScene: DisplayScene?) -> String {
        if isDirty {
            return stagedChangeCount == 1 ? "1 change staged" : "\(stagedChangeCount) changes staged"
        }
        if let activeScene {
            return activeScene.name
        }
        return displayManager.isInternalDisplayOff ? "Built-in Off · External Active" : "Custom Arrangement"
    }

    // MARK: - Actions

    private var actionBarSection: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 8) {
                if isDirty {
                    Button {
                        resetDraft()
                    } label: {
                        Text("Reset")
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .adaptiveGlassButton()
                    .controlSize(.large)

                    Button {
                        applyDraft()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .bold))
                            Text(stagedChangeCount == 1 ? "Apply Change" : "Apply (\(stagedChangeCount))")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .adaptiveProminentGlassButton()
                    .controlSize(.large)
                } else {
                    primaryBuiltInToggleButton

                    if displayManager.hasDisabledDisplays {
                        Button {
                            displayManager.enableAll()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "display.2")
                                    .font(.system(size: 11, weight: .medium))
                                Text("All On")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .padding(.horizontal, 4)
                        }
                        .adaptiveGlassButton()
                        .controlSize(.large)
                        .help("Re-enable every connected display")
                    }
                }
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.85), value: isDirty)
        }
    }

    @ViewBuilder
    private var primaryBuiltInToggleButton: some View {
        if displayManager.isInternalDisplayOff {
            Button {
                displayManager.enableInternalDisplay()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Turn On Built-in")
                        .font(.system(size: 12, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .adaptiveProminentGlassButton(tint: .orange)
            .controlSize(.large)
        } else if displayManager.canDisableInternalDisplay {
            Button {
                displayManager.disableInternalDisplay()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "laptopcomputer.slash")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Turn Off Built-in")
                        .font(.system(size: 12, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .adaptiveProminentGlassButton()
            .controlSize(.large)
        } else {
            Button {} label: {
                HStack(spacing: 6) {
                    Image(systemName: "cable.connector")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("No External Display")
                        .font(.system(size: 12, weight: .medium))
                }
                .frame(maxWidth: .infinity)
            }
            .adaptiveGlassButton()
            .controlSize(.large)
            .disabled(true)
            .help("Connect an external monitor before disabling the built-in screen")
        }
    }

    // MARK: - Error Banner

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            Text(error)
                .font(.system(size: 10.5))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                displayManager.lastError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.25), lineWidth: 0.75)
                )
        )
    }

    // MARK: - Footer

    private var footerView: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                KeycapBadge(caps: hotkeyManager.toggleHotkey.keyCaps)
                Text("Toggle")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            if displayManager.autoMode {
                Text("· Auto")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor.opacity(0.85))
            }

            Spacer()

            Button(action: onQuit) {
                HStack(spacing: 4) {
                    Image(systemName: "power")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("Quit")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(isHoveringQuit ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Capsule()
                        .fill(isHoveringQuit ? Color.primary.opacity(0.09) : Color.clear)
                )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) { isHoveringQuit = hovering }
            }
            .help("Quit InternalDisplayOff and restore all displays")
        }
    }

    // MARK: - Helpers

    private func pruneStaleDrafts(against newDisplays: [DisplayState]) {
        let currentByID = Dictionary(uniqueKeysWithValues: newDisplays.map { ($0.id, $0.isEnabled) })
        for id in Array(draftEnabled.keys) {
            guard let actual = currentByID[id] else {
                draftEnabled.removeValue(forKey: id)
                continue
            }
            if draftEnabled[id] == actual {
                draftEnabled.removeValue(forKey: id)
            }
        }
    }
}
