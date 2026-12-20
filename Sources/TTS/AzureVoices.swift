import Foundation

/// Azure 音色（voices/list 返回结构 + 内置表共用）。
/// 内置表 ID 于 2026-12-19 核实：微软官方语言/音色支持页与神经容器镜像清单
/// （learn.microsoft.com language-support、speech-container-ntts）及多源交叉；
/// 区域实际可用集以在线拉取 voices/list 为准（D-27）。
struct AzureVoice: Identifiable, Codable, Equatable, Hashable {
    var name: String        // 显示名（中文名或 Name）
    var shortName: String   // SSML voice name，如 zh-CN-XiaoxiaoNeural
    var gender: String      // Female / Male
    var locale: String      // zh-CN / zh-HK / zh-TW ...
    var localeName: String = ""
    /// voices/list 返回的 StyleList（第十一波）：该音色支持的
    /// 情感风格全集，style 选择以此为准不编造；内置表无此数据
    /// 为空，需在线拉取后才有。旧缓存 JSON 无字段取空。
    var styleList: [String] = []
    var id: String { shortName }
    var genderLabel: String { gender == "Female" ? "女" : (gender == "Male" ? "男" : gender) }

    private enum CodingKeys: String, CodingKey {
        case name = "Name", localName = "LocalName", shortName = "ShortName"
        case gender = "Gender", locale = "Locale", localeName = "LocaleName"
        case styleList = "StyleList"
    }
    init(name: String, shortName: String, gender: String, locale: String, localeName: String = "") {
        self.name = name; self.shortName = shortName; self.gender = gender
        self.locale = locale; self.localeName = localeName
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shortName = try c.decode(String.self, forKey: .shortName)
        name = try c.decodeIfPresent(String.self, forKey: .localName)
            ?? c.decodeIfPresent(String.self, forKey: .name) ?? shortName
        gender = try c.decodeIfPresent(String.self, forKey: .gender) ?? ""
        locale = try c.decodeIfPresent(String.self, forKey: .locale) ?? ""
        localeName = try c.decodeIfPresent(String.self, forKey: .localeName) ?? ""
        styleList = try c.decodeIfPresent([String].self, forKey: .styleList) ?? []
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(shortName, forKey: .shortName)
        try c.encode(gender, forKey: .gender)
        try c.encode(locale, forKey: .locale)
        try c.encode(localeName, forKey: .localeName)
        try c.encode(styleList, forKey: .styleList)
    }

    /// 内置中文音色 30 个：zh-CN 女 13 + 男 9（含云杰）+ 方言 2 + zh-HK 3 + zh-TW 3
    static let builtin: [AzureVoice] = [
        // zh-CN 女声
        .init(name: "晓晓", shortName: "zh-CN-XiaoxiaoNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓伊", shortName: "zh-CN-XiaoyiNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓辰", shortName: "zh-CN-XiaochenNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓涵", shortName: "zh-CN-XiaohanNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓梦", shortName: "zh-CN-XiaomengNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓墨", shortName: "zh-CN-XiaomoNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓秋", shortName: "zh-CN-XiaoqiuNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓睿", shortName: "zh-CN-XiaoruiNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓双", shortName: "zh-CN-XiaoshuangNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓萱", shortName: "zh-CN-XiaoxuanNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓颜", shortName: "zh-CN-XiaoyanNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓悠", shortName: "zh-CN-XiaoyouNeural", gender: "Female", locale: "zh-CN"),
        .init(name: "晓甄", shortName: "zh-CN-XiaozhenNeural", gender: "Female", locale: "zh-CN"),
        // zh-CN 男声
        .init(name: "云希", shortName: "zh-CN-YunxiNeural", gender: "Male", locale: "zh-CN"),
        .init(name: "云健", shortName: "zh-CN-YunjianNeural", gender: "Male", locale: "zh-CN"),
        .init(name: "云扬", shortName: "zh-CN-YunyangNeural", gender: "Male", locale: "zh-CN"),
        .init(name: "云枫", shortName: "zh-CN-YunfengNeural", gender: "Male", locale: "zh-CN"),
        .init(name: "云皓", shortName: "zh-CN-YunhaoNeural", gender: "Male", locale: "zh-CN"),
        .init(name: "云杰", shortName: "zh-CN-YunjieNeural", gender: "Male", locale: "zh-CN"),
        .init(name: "云夏", shortName: "zh-CN-YunxiaNeural", gender: "Male", locale: "zh-CN"),
        .init(name: "云野", shortName: "zh-CN-YunyeNeural", gender: "Male", locale: "zh-CN"),
        .init(name: "云泽", shortName: "zh-CN-YunzeNeural", gender: "Male", locale: "zh-CN"),
        // 方言
        .init(name: "晓北（辽宁）", shortName: "zh-CN-liaoning-XiaobeiNeural", gender: "Female", locale: "zh-CN-liaoning"),
        .init(name: "晓妮（陕西）", shortName: "zh-CN-shaanxi-XiaoniNeural", gender: "Female", locale: "zh-CN-shaanxi"),
        // zh-HK 粤语
        .init(name: "晓佳（粤语）", shortName: "zh-HK-HiuGaaiNeural", gender: "Female", locale: "zh-HK"),
        .init(name: "晓曼（粤语）", shortName: "zh-HK-HiuMaanNeural", gender: "Female", locale: "zh-HK"),
        .init(name: "云龙（粤语）", shortName: "zh-HK-WanLungNeural", gender: "Male", locale: "zh-HK"),
        // zh-TW
        .init(name: "晓臻（台湾）", shortName: "zh-TW-HsiaoChenNeural", gender: "Female", locale: "zh-TW"),
        .init(name: "晓雨（台湾）", shortName: "zh-TW-HsiaoYuNeural", gender: "Female", locale: "zh-TW"),
        .init(name: "云哲（台湾）", shortName: "zh-TW-YunJheNeural", gender: "Male", locale: "zh-TW"),
    ]

    /// 风格中文名（仅显示翻译，SSML 仍用英文原值）；未收录的
    /// 风格显示原值，不猜译名
    static func styleLabel(_ style: String) -> String {
        let labels = [
            "chat": "聊天", "cheerful": "愉快", "sad": "悲伤",
            "angry": "愤怒", "fearful": "恐惧", "disgruntled": "不满",
            "serious": "严肃", "affectionate": "亲切", "gentle": "温柔",
            "calm": "平静", "excited": "兴奋", "friendly": "友好",
            "hopeful": "期待", "lyrical": "抒情", "poetry-reading": "诗歌朗诵",
            "story": "讲故事", "narration-professional": "专业旁白",
            "narration-relaxed": "轻松旁白", "newscast": "新闻播报",
            "customerservice": "客服", "customer-service": "客服",
            "assistant": "助手", "voice-assistant": "语音助手",
            "whispering": "耳语", "shouting": "喊叫", "terrified": "惊恐",
            "unfriendly": "冷淡", "embarrassed": "尴尬", "depressed": "沮丧",
            "envious": "嫉妒", "empathetic": "共情", "sentimental": "感伤",
            "tired": "疲惫", "sincere": "真诚", "surprised": "惊讶",
            "confused": "困惑", "curious": "好奇", "disappointed": "失望",
            "encouraging": "鼓励", "anxious": "焦虑", "sorry": "抱歉",
        ]
        return labels[style].map { "\($0)（\(style)）" } ?? style
    }

    static func parseList(_ data: Data) throws -> [AzureVoice] {
        try JSONDecoder().decode([AzureVoice].self, from: data)
    }

    /// 搜索 + 语言 + 性别筛选（纯逻辑，可单测）；locale/gender 传 nil 表示全部
    static func filter(_ voices: [AzureVoice], query: String,
                       locale: String?, gender: String?) -> [AzureVoice] {
        voices.filter { v in
            (locale == nil || v.locale == locale)
                && (gender == nil || v.gender == gender)
                && (query.isEmpty
                    || v.name.localizedCaseInsensitiveContains(query)
                    || v.shortName.localizedCaseInsensitiveContains(query)
                    || v.locale.localizedCaseInsensitiveContains(query))
        }
    }
}

/// 在线拉取区域音色 + 本地缓存（UserDefaults，按区域存 JSON）
enum AzureVoiceService {
    enum VoiceError: LocalizedError {
        case noKey, http(Int), empty
        var errorDescription: String? {
            switch self {
            case .noKey: return "未填 Azure 密钥，无法拉取音色"
            case .http(let code): return "拉取音色失败（HTTP \(code)），请检查密钥与区域"
            case .empty: return "该区域返回的音色列表为空"
            }
        }
    }

    static func fetch(region: String) async throws -> [AzureVoice] {
        guard let key = Keychain.loadAzureKey(), !key.isEmpty else { throw VoiceError.noKey }
        guard let url = URL(string: "https://\(TTSSettings.regions.contains(region) ? region : TTSSettings().region).tts.speech.microsoft.com/cognitiveservices/voices/list")
        else { throw VoiceError.http(0) }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw VoiceError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let voices = try AzureVoice.parseList(data)
        guard !voices.isEmpty else { throw VoiceError.empty }
        saveCache(voices, region: region)
        return voices
    }

    static func cached(region: String) -> [AzureVoice]? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey(region)) else { return nil }
        return try? AzureVoice.parseList(data)
    }

    private static func saveCache(_ voices: [AzureVoice], region: String) {
        // 缓存写回 voices/list 同构 JSON（Name 字段为显示名，解析兼容）
        if let data = try? JSONEncoder().encode(voices) {
            UserDefaults.standard.set(data, forKey: cacheKey(region))
        }
    }
    private static func cacheKey(_ region: String) -> String { "azureVoicesCache.\(region)" }
}
