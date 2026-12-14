import Foundation

/// Centralized preference keys preserving full backward compatibility with v1.x releases.
enum PreferenceKey {
    static let isInternalDisplayOff = "IsInternalDisplayOff"
    static let autoMode = "AutoMode"
    static let autoModeDelaySeconds = "AutoModeDelaySeconds"
    static let persistAcrossSleep = "PersistAcrossSleep"
    static let showStatusNotifications = "ShowStatusNotifications"
    static let rerouteBrightnessKeys = "RerouteBrightnessKeys"
    static let backupInternalDisplayID = "BackupInternalDisplayID"
    static let disabledExternalDisplayIDs = "DisabledExternalDisplayIDs"
    static let savedUserScenes = "SavedUserScenes"
    static let globalToggleHotkey = "GlobalToggleHotkey"
}

enum AppPreferences {
    static var showStatusNotifications: Bool {
        get { UserDefaults.standard.object(forKey: PreferenceKey.showStatusNotifications) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: PreferenceKey.showStatusNotifications) }
    }

    static var rerouteBrightnessKeys: Bool {
        get { UserDefaults.standard.bool(forKey: PreferenceKey.rerouteBrightnessKeys) }
        set { UserDefaults.standard.set(newValue, forKey: PreferenceKey.rerouteBrightnessKeys) }
    }

    static var persistAcrossSleep: Bool {
        get { UserDefaults.standard.object(forKey: PreferenceKey.persistAcrossSleep) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: PreferenceKey.persistAcrossSleep) }
    }

    static var autoModeDelaySeconds: Double {
        get {
            guard let stored = UserDefaults.standard.object(forKey: PreferenceKey.autoModeDelaySeconds) as? Double else {
                return 2.0
            }
            return max(0.5, min(10.0, stored))
        }
        set {
            UserDefaults.standard.set(max(0.5, min(10.0, newValue)), forKey: PreferenceKey.autoModeDelaySeconds)
        }
    }
}
