import Foundation

public enum LaunchAgentPlistBuilder {
    public static let launchAgentLabel = "app.tally.autostart"

    public static func makePlistData(
        executablePath: String,
        label: String = launchAgentLabel
    ) -> Data? {
        let payload: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executablePath],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": ["Aqua"]
        ]
        return try? PropertyListSerialization.data(
            fromPropertyList: payload,
            format: .xml,
            options: 0
        )
    }
}
