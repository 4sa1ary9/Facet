import FacetCore

enum Copy {
    static let today = "今天", automatic = "自动处理到期投递"
    static let automaticNote = "开启后每分钟检查一次，到期的投递用「处理投递」预设的 Agent 处理。多台 Mac 共用工作区时，建议只在一台上开启。"
    static let login = "登录时打开", allowLogin = "打开“登录项”设置…"
    static let due = "到期复查", pending = "待处理", failed = "处理失败", check = "需要核对", reading = "稍后读", hints = "提示"
    static let empty = "今天没有待处理事项", retry = "可在 Clewline 中重新投递。"
    static let open = "打开", record = "打开原记录", output = "打开生成的文件", done = "标为已读", details = "复查决定…", resolved = "已核对"
    static let openFailed = "无法打开该文件，可能已被移动、删除或格式不受支持。"
    static let options = "备选方案", conclusion = "决定", reason = "理由", body = "正文"
    static let valid = "仍然有效", change = "更新决定…", postpone = "推迟", next = "安排下次复查", reviewDate = "复查日期", review = "复查决定"
    static let newConclusion = "输入新的决定", newReason = "输入更新理由", created = "记录于", generated = "已生成", changed = "原记录已变更或回写失败"
    static let tomorrow = "明天", week = "1 周后", month = "1 个月后", date = "选择日期…", tonight = "今晚"
    static let save = "保存", cancel = "取消", close = "关闭", working = "正在处理"

    static func slotName(_ id: String) -> String {
        switch DeliveryMethod(rawValue: id) {
        case .knowledge: "融入知识库"
        case .memory: "存入全局记忆"
        case .later: "稍后读"
        case nil: id
        }
    }
}
