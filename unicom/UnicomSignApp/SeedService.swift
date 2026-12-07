//
//  SeedService.swift
//  UnicomSignApp — 本地凭证保险库
//  凭证只落设备沙盒；仓库内 bootstrap.json 必须保持脱敏
//

import Foundation

enum SeedService {
    static let vaultURL: URL = FileManager.default.urls(
        for: .documentDirectory, in: .userDomainMask
    ).first!.appendingPathComponent("unicom_vault.json")

    static func loadBootstrap() -> [String: Any] {
        guard let url = Bundle.main.url(forResource: "bootstrap",
                                        withExtension: "json",
                                        subdirectory: "assets"),
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj
    }

    static func loadVault() -> [String: Any] {
        guard let data = try? Data(contentsOf: vaultURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj
    }

    static func saveVault(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj,
                                                     options: [.prettyPrinted])
        else { return }
        try? data.write(to: vaultURL, options: .atomic)
    }

    static func dropVault() {
        try? FileManager.default.removeItem(at: vaultURL)
    }

    static func merged(_ base: [String: Any], _ patch: [String: Any]) -> [String: Any] {
        var out = base
        for (k, v) in patch { out[k] = v }
        return out
    }
}
