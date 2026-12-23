import Foundation
import Security

/// Azure 密钥只存 Keychain（D-08），不进 JSON、不进日志。
///
/// D-81 key 丢失定案：旧实现先 SecItemDelete 再 SecItemAdd
/// 且不查 Add 状态——容器（LiveStore 客体）签名形态变化时
/// 默认 keychain access group 随之变，Add 可因缺 entitlement
/// 失败（-34018），旧 key 已删、新 key 没存，界面还无提示，
/// 表现为「key 没了」。修：
/// - 保存走 SecItemUpdate 优先、不存在才 Add，绝不先删；
/// - 读取跨全部可达 access group 匹配（matchAll），旧签名
///   形态下存的 key 只要组仍在 entitlement 内就能读回；
/// - 保存后回读校验，失败把状态码交 UI 明示，不假装已存。
enum Keychain {
    private static let service = "com.novelreader.app.azure"
    private static let account = "speech-key"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// 保存结果：成功，或失败状态码（UI 明示用）
    enum SaveResult: Equatable {
        case saved
        case failed(OSStatus)
    }

    /// 纯判定（单测覆盖）：Update 状态 → 下一步动作
    enum SaveStep: Equatable {
        case done
        case addNew
        case fail(OSStatus)
    }

    static func saveStep(updateStatus: OSStatus) -> SaveStep {
        switch updateStatus {
        case errSecSuccess: return .done
        case errSecItemNotFound: return .addNew
        default: return .fail(updateStatus)
        }
    }

    /// 纯判定（单测覆盖）：跨组匹配结果里挑第一条非空
    static func pickKey(from candidates: [String?]) -> String? {
        candidates.compactMap { $0 }
            .first { !$0.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty }
    }

    @discardableResult
    static func saveAzureKey(_ key: String) -> SaveResult {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { deleteAzureKey(); return .saved }
        let data = Data(trimmed.utf8)
        // 先 Update（不指定 access group：更新全部可达组里
        // 已有条目），不存在才 Add 到默认组
        let updateStatus = SecItemUpdate(
            baseQuery as CFDictionary,
            [kSecValueData as String: data] as CFDictionary)
        switch saveStep(updateStatus: updateStatus) {
        case .done:
            break
        case .addNew:
            var add = baseQuery
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] =
                kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                return .failed(addStatus)
            }
        case .fail(let status):
            return .failed(status)
        }
        // 回读校验：存了读不回等于没存，明示失败不假装
        guard loadAzureKey() == trimmed else {
            return .failed(errSecInternalError)
        }
        return .saved
    }

    static func loadAzureKey() -> String? {
        // 跨全部可达 access group 匹配：签名形态变化
        // （容器多组/单组）后旧组条目仍可读回（D-81）
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item)
                == errSecSuccess else { return nil }
        if let datas = item as? [Data] {
            return pickKey(from: datas.map {
                String(data: $0, encoding: .utf8)
            })
        }
        if let data = item as? Data {
            return pickKey(from: [String(data: data, encoding: .utf8)])
        }
        return nil
    }

    static func deleteAzureKey() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}
