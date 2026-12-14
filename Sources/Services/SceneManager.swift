import Foundation
import Observation

@MainActor
@Observable
final class SceneManager {
    static let shared = SceneManager()

    private(set) var userScenes: [DisplayScene] = []

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadFromUserDefaults()
    }

    /// Computes dynamic built-in scenes tailored to currently connected hardware.
    func builtInScenes(for displays: [DisplayState]) -> [DisplayScene] {
        guard !displays.isEmpty else { return [] }

        var scenes: [DisplayScene] = []
        let allState = Dictionary(uniqueKeysWithValues: displays.map { (String($0.id), true) })
        scenes.append(DisplayScene(id: "builtin-all", name: "All Displays", state: allState, isBuiltIn: true))

        let externals = displays
            .filter { !$0.isBuiltin }
            .sorted {
                if $0.physicalSizeInches != $1.physicalSizeInches {
                    return $0.physicalSizeInches > $1.physicalSizeInches
                }
                return $0.id < $1.id
            }

        let internalKey = displays.first(where: { $0.isBuiltin }).map { String($0.id) }

        if !externals.isEmpty, let iKey = internalKey {
            var externalState = Dictionary(uniqueKeysWithValues: displays.map { (String($0.id), true) })
            externalState[iKey] = false
            scenes.append(DisplayScene(
                id: "builtin-externals-only",
                name: externals.count == 1 ? "External Only" : "Externals Only",
                state: externalState,
                isBuiltIn: true
            ))
        }

        // Add per-monitor focus scenes when 2+ externals are connected; with a single
        // external, "External Only" already covers that arrangement.
        if externals.count > 1 {
            var sizeCounts: [Int: Int] = [:]
            for ext in externals where ext.physicalSizeInches > 0 {
                let rounded = Int(ext.physicalSizeInches.rounded())
                sizeCounts[rounded, default: 0] += 1
            }

            var seenPerSize: [Int: Int] = [:]
            for external in externals {
                let rounded = Int(external.physicalSizeInches.rounded())
                let label: String
                if external.physicalSizeInches > 0 {
                    let base = "\(rounded)\""
                    if (sizeCounts[rounded] ?? 0) > 1 {
                        let ordinal = (seenPerSize[rounded] ?? 0) + 1
                        seenPerSize[rounded] = ordinal
                        label = "\(base) (\(ordinal))"
                    } else {
                        label = base
                    }
                } else {
                    label = external.name
                }

                var state = Dictionary(uniqueKeysWithValues: displays.map { (String($0.id), false) })
                state[String(external.id)] = true
                scenes.append(DisplayScene(
                    id: "builtin-focus-\(external.id)",
                    name: "Focus \(label)",
                    state: state,
                    isBuiltIn: true
                ))
            }
        }

        if !externals.isEmpty, let iKey = internalKey {
            var internalState = Dictionary(uniqueKeysWithValues: displays.map { (String($0.id), false) })
            internalState[iKey] = true
            scenes.append(DisplayScene(
                id: "builtin-internal-only",
                name: "Built-in Only",
                state: internalState,
                isBuiltIn: true
            ))
        }

        return scenes
    }

    func allScenes(for displays: [DisplayState]) -> [DisplayScene] {
        builtInScenes(for: displays) + userScenes
    }

    func matchedScene(displays: [DisplayState], among scenes: [DisplayScene]) -> DisplayScene? {
        guard !displays.isEmpty else { return nil }
        return scenes.first { scene in
            displays.allSatisfy { d in scene.state[String(d.id)] == d.isEnabled }
        }
    }

    func save(_ scene: DisplayScene) {
        let trimmed = scene.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var normalized = scene
        normalized.name = trimmed
        normalized.isBuiltIn = false
        userScenes.append(normalized)
        saveToUserDefaults()
    }

    func rename(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let idx = userScenes.firstIndex(where: { $0.id == id && !$0.isBuiltIn }) {
            userScenes[idx].name = trimmed
            saveToUserDefaults()
        }
    }

    func delete(_ id: String) {
        userScenes.removeAll { $0.id == id && !$0.isBuiltIn }
        saveToUserDefaults()
    }

    private func loadFromUserDefaults() {
        guard let data = defaults.data(forKey: PreferenceKey.savedUserScenes),
              let decoded = try? JSONDecoder().decode([DisplayScene].self, from: data) else {
            return
        }
        userScenes = decoded.filter { !$0.isBuiltIn }
    }

    private func saveToUserDefaults() {
        guard let data = try? JSONEncoder().encode(userScenes) else { return }
        defaults.set(data, forKey: PreferenceKey.savedUserScenes)
    }
}
