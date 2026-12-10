// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import ZirbeTrust

public enum ImagesSetting {
    public static let key = "settings.images"
    static let legacyKey = "settings.loadRemoteImages"

    public static func settle(in defaults: UserDefaults) {
        let legacy = defaults.object(forKey: legacyKey) as? Bool
        let images = ImagesFrom.stored(defaults.string(forKey: key), loadedRemoteImages: legacy)
        defaults.set(images.rawValue, forKey: key)
        defaults.removeObject(forKey: legacyKey)
    }
}
