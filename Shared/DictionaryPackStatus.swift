import Foundation

/// Per-pack row status for the dictionary settings page.
/// Pure derivation so the page can list every manifest
/// pack with its own state instead of one global
/// "更新中" line: a live download/pause for THIS pack
/// wins, then the installed-vs-latest comparison.
enum DictionaryPackStatus {
    static func resolve(
        installedVersion: String?,
        latestVersion: String,
        isAddon: Bool,
        hasBaseDictionary: Bool,
        pending: (paused: Bool, fraction: Double)?,
        override: String?
    ) -> String {
        if let override, !override.isEmpty {
            return override
        }
        if let pending {
            let percent = Int(
                (min(max(pending.fraction, 0), 1) * 100)
                    .rounded())
            return pending.paused
                ? "已暂停 \(percent)%"
                : "下载中 \(percent)%"
        }
        if let installedVersion {
            return installedVersion == latestVersion
                ? "已是最新" : "可更新"
        }
        return isAddon && !hasBaseDictionary
            ? "待基础库" : "未安装"
    }
}
