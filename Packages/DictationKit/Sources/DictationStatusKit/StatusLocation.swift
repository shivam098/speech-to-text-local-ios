import Foundation

public enum StatusLocation {
    public static let group = "group.com.speechtotextlocal.app"
    public static let relativePath = "Flow/status.json"

    public static var shared: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent(relativePath)
    }
}
