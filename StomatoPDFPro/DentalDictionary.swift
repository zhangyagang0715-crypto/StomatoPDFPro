import Foundation

/// 内置中英文口腔专业词典（离线，无需联网）。
/// 用途：术语库页中英互查；AI 翻译时把命中的术语对照注入指令，统一译名。
struct DentalTermEntry: Identifiable, Hashable {
    var id: String { english.lowercased() + "|" + chinese }
    let english: String
    let chinese: String
    let category: String
    /// 常用缩写，如 GBR / PRF / CBCT；无缩写为空。
    let abbreviation: String

    init(_ english: String, _ chinese: String, _ category: String, _ abbreviation: String = "") {
        self.english = english
        self.chinese = chinese
        self.category = category
        self.abbreviation = abbreviation
    }
}

enum DentalDictionary {
    static let categories = ["种植", "牙周", "正畸", "修复", "牙体牙髓", "颌面外科", "材料", "影像与诊断", "通用"]

    static let entries: [DentalTermEntry] = [
        // MARK: 种植
        .init("dental implant", "种植体", "种植"),
        .init("implant placement", "种植体植入", "种植"),
        .init("immediate implant placement", "即刻种植", "种植"),
        .init("delayed implant placement", "延期种植", "种植"),
        .init("early implant placement", "早期种植", "种植"),
        .init("osseointegration", "骨结合", "种植"),
        .init("primary stability", "初期稳定性", "种植"),
        .init("secondary stability", "二期稳定性", "种植"),
        .init("insertion torque", "植入扭矩", "种植"),
        .init("implant stability quotient", "种植体稳定系数", "种植", "ISQ"),
        .init("peri-implantitis", "种植体周炎", "种植"),
        .init("peri-implant mucositis", "种植体周黏膜炎", "种植"),
        .init("marginal bone loss", "边缘骨吸收", "种植"),
        .init("crestal bone loss", "牙槽嵴顶骨吸收", "种植"),
        .init("guided bone regeneration", "引导骨再生术", "种植", "GBR"),
        .init("bone augmentation", "骨增量", "种植"),
        .init("ridge augmentation", "牙槽嵴增量", "种植"),
        .init("sinus floor elevation", "上颌窦底提升术", "种植"),
        .init("lateral window approach", "侧壁开窗入路", "种植"),
        .init("transcrestal approach", "经牙槽嵴顶入路", "种植"),
        .init("extraction socket", "拔牙窝", "种植"),
        .init("socket preservation", "拔牙窝保存术", "种植", "ARP"),
        .init("alveolar ridge preservation", "牙槽嵴保存术", "种植", "ARP"),
        .init("soft tissue augmentation", "软组织增量", "种植"),
        .init("keratinized mucosa", "角化黏膜", "种植"),
        .init("emergence profile", "穿龈轮廓", "种植"),
        .init("abutment", "基台", "种植"),
        .init("healing abutment", "愈合基台", "种植"),
        .init("custom abutment", "个性化基台", "种植"),
        .init("platform switching", "平台转移", "种植"),
        .init("immediate loading", "即刻负重", "种植"),
        .init("early loading", "早期负重", "种植"),
        .init("delayed loading", "延期负重", "种植"),
        .init("full-arch rehabilitation", "全牙弓修复", "种植"),
        .init("all-on-four", "All-on-4 全口种植修复", "种植"),
        .init("zygomatic implant", "颧种植体", "种植"),
        .init("short implant", "短种植体", "种植"),
        .init("narrow-diameter implant", "窄径种植体", "种植"),
        .init("guided implant surgery", "导板引导种植手术", "种植"),
        .init("computer-guided surgery", "计算机引导手术", "种植"),
        .init("digital workflow", "数字化流程", "种植"),
        .init("implant survival rate", "种植体存留率", "种植"),
        .init("implant success rate", "种植体成功率", "种植"),
        .init("biologic width", "生物学宽度", "种植"),
        .init("supracrestal tissue attachment", "嵴上组织附着", "种植"),
        .init("platelet-rich fibrin", "富血小板纤维蛋白", "种植", "PRF"),
        .init("platelet-rich plasma", "富血小板血浆", "种植", "PRP"),
        .init("concentrated growth factors", "浓缩生长因子", "种植", "CGF"),
        // MARK: 牙周
        .init("periodontitis", "牙周炎", "牙周"),
        .init("gingivitis", "牙龈炎", "牙周"),
        .init("periodontal pocket", "牙周袋", "牙周"),
        .init("probing depth", "探诊深度", "牙周", "PD"),
        .init("clinical attachment level", "临床附着水平", "牙周", "CAL"),
        .init("bleeding on probing", "探诊出血", "牙周", "BOP"),
        .init("gingival recession", "牙龈退缩", "牙周"),
        .init("scaling and root planing", "龈下刮治和根面平整", "牙周", "SRP"),
        .init("periodontal regeneration", "牙周组织再生", "牙周"),
        .init("guided tissue regeneration", "引导组织再生术", "牙周", "GTR"),
        .init("furcation involvement", "根分叉病变", "牙周"),
        .init("tooth mobility", "牙齿松动度", "牙周"),
        .init("dental plaque", "牙菌斑", "牙周"),
        .init("dental calculus", "牙石", "牙周"),
        .init("free gingival graft", "游离龈移植术", "牙周", "FGG"),
        .init("connective tissue graft", "结缔组织移植术", "牙周", "CTG"),
        .init("crown lengthening", "牙冠延长术", "牙周"),
        .init("root coverage", "根面覆盖", "牙周"),
        .init("periodontal maintenance", "牙周维护治疗", "牙周"),
        // MARK: 正畸
        .init("malocclusion", "错𬌗畸形", "正畸"),
        .init("orthodontic treatment", "正畸治疗", "正畸"),
        .init("clear aligner", "隐形矫治器", "正畸"),
        .init("fixed appliance", "固定矫治器", "正畸"),
        .init("bracket", "托槽", "正畸"),
        .init("archwire", "弓丝", "正畸"),
        .init("mini-implant anchorage", "微种植体支抗", "正畸", "TAD"),
        .init("temporary anchorage device", "临时支抗装置", "正畸", "TAD"),
        .init("overjet", "覆盖", "正畸"),
        .init("overbite", "覆𬌗", "正畸"),
        .init("crossbite", "反𬌗", "正畸"),
        .init("open bite", "开𬌗", "正畸"),
        .init("crowding", "牙列拥挤", "正畸"),
        .init("diastema", "牙间隙", "正畸"),
        .init("retainer", "保持器", "正畸"),
        .init("orthognathic surgery", "正颌外科手术", "正畸"),
        .init("cephalometric analysis", "头影测量分析", "正畸"),
        .init("rapid maxillary expansion", "快速上颌扩弓", "正畸", "RME"),
        // MARK: 修复
        .init("dental crown", "牙冠", "修复"),
        .init("fixed partial denture", "固定义齿", "修复"),
        .init("removable partial denture", "可摘局部义齿", "修复", "RPD"),
        .init("complete denture", "全口义齿", "修复"),
        .init("overdenture", "覆盖义齿", "修复"),
        .init("dental veneer", "贴面", "修复"),
        .init("inlay", "嵌体", "修复"),
        .init("onlay", "高嵌体", "修复"),
        .init("post and core", "桩核", "修复"),
        .init("occlusion", "咬合", "修复"),
        .init("occlusal vertical dimension", "咬合垂直距离", "修复", "OVD"),
        .init("centric relation", "正中关系", "修复", "CR"),
        .init("temporomandibular disorder", "颞下颌关节紊乱病", "修复", "TMD"),
        .init("bruxism", "磨牙症", "修复"),
        .init("dental impression", "印模", "修复"),
        .init("intraoral scanner", "口内扫描仪", "修复"),
        .init("CAD/CAM", "计算机辅助设计与制造", "修复", "CAD/CAM"),
        .init("shade matching", "比色", "修复"),
        .init("marginal fit", "边缘适合性", "修复"),
        .init("retention and resistance form", "固位形与抗力形", "修复"),
        // MARK: 牙体牙髓
        .init("dental caries", "龋病", "牙体牙髓"),
        .init("pulpitis", "牙髓炎", "牙体牙髓"),
        .init("apical periodontitis", "根尖周炎", "牙体牙髓"),
        .init("root canal treatment", "根管治疗", "牙体牙髓", "RCT"),
        .init("root canal obturation", "根管充填", "牙体牙髓"),
        .init("working length", "工作长度", "牙体牙髓"),
        .init("apical foramen", "根尖孔", "牙体牙髓"),
        .init("pulp capping", "盖髓术", "牙体牙髓"),
        .init("pulpotomy", "活髓切断术", "牙体牙髓"),
        .init("regenerative endodontics", "牙髓再生治疗", "牙体牙髓"),
        .init("composite resin restoration", "复合树脂修复", "牙体牙髓"),
        .init("dental erosion", "酸蚀症", "牙体牙髓"),
        .init("dentin hypersensitivity", "牙本质敏感症", "牙体牙髓"),
        .init("tooth fracture", "牙折裂", "牙体牙髓"),
        .init("cracked tooth", "牙隐裂", "牙体牙髓"),
        .init("periapical lesion", "根尖周病变", "牙体牙髓"),
        .init("apicoectomy", "根尖切除术", "牙体牙髓"),
        // MARK: 颌面外科
        .init("third molar extraction", "第三磨牙拔除术", "颌面外科"),
        .init("impacted tooth", "阻生牙", "颌面外科"),
        .init("orthognathic surgery", "正颌手术", "颌面外科"),
        .init("mandibular fracture", "下颌骨骨折", "颌面外科"),
        .init("maxillofacial trauma", "颌面部创伤", "颌面外科"),
        .init("oral squamous cell carcinoma", "口腔鳞状细胞癌", "颌面外科", "OSCC"),
        .init("cleft lip and palate", "唇腭裂", "颌面外科"),
        .init("salivary gland", "唾液腺", "颌面外科"),
        .init("temporomandibular joint", "颞下颌关节", "颌面外科", "TMJ"),
        .init("alveolar bone graft", "牙槽骨移植术", "颌面外科"),
        .init("bone graft", "骨移植材料", "颌面外科"),
        .init("autogenous bone graft", "自体骨移植", "颌面外科"),
        .init("allograft", "同种异体移植物", "颌面外科"),
        .init("xenograft", "异种移植物", "颌面外科"),
        .init("inferior alveolar nerve", "下牙槽神经", "颌面外科", "IAN"),
        .init("maxillary sinus", "上颌窦", "颌面外科"),
        .init("bisphosphonate-related osteonecrosis of the jaw", "双膦酸盐相关颌骨坏死", "颌面外科", "BRONJ"),
        .init("medication-related osteonecrosis of the jaw", "药物相关性颌骨坏死", "颌面外科", "MRONJ"),
        // MARK: 材料
        .init("zirconia", "氧化锆", "材料"),
        .init("lithium disilicate", "二硅酸锂", "材料"),
        .init("titanium alloy", "钛合金", "材料"),
        .init("hydroxyapatite", "羟基磷灰石", "材料", "HA"),
        .init("beta-tricalcium phosphate", "β-磷酸三钙", "材料", "β-TCP"),
        .init("collagen membrane", "胶原膜", "材料"),
        .init("resorbable membrane", "可吸收膜", "材料"),
        .init("bone substitute material", "骨替代材料", "材料"),
        .init("deproteinized bovine bone mineral", "脱蛋白牛骨矿物质", "材料", "DBBM"),
        .init("glass ionomer cement", "玻璃离子水门汀", "材料", "GIC"),
        .init("resin cement", "树脂水门汀", "材料"),
        .init("polymethyl methacrylate", "聚甲基丙烯酸甲酯", "材料", "PMMA"),
        .init("polyetheretherketone", "聚醚醚酮", "材料", "PEEK"),
        .init("surface roughness", "表面粗糙度", "材料"),
        .init("sandblasted large-grit acid-etched", "喷砂酸蚀表面处理", "材料", "SLA"),
        // MARK: 影像与诊断
        .init("cone beam computed tomography", "锥形束计算机断层扫描", "影像与诊断", "CBCT"),
        .init("periapical radiograph", "根尖片", "影像与诊断"),
        .init("panoramic radiograph", "全景片", "影像与诊断"),
        .init("bitewing radiograph", "𬌗翼片", "影像与诊断"),
        .init("magnetic resonance imaging", "磁共振成像", "影像与诊断", "MRI"),
        .init("bone density", "骨密度", "影像与诊断"),
        .init("bone quality", "骨质量", "影像与诊断"),
        .init("biopsy", "活组织检查", "影像与诊断"),
        .init("histopathology", "组织病理学", "影像与诊断"),
        // MARK: 通用
        .init("oral health", "口腔健康", "通用"),
        .init("stomatology", "口腔医学", "通用"),
        .init("prosthodontics", "口腔修复学", "通用"),
        .init("periodontology", "牙周病学", "通用"),
        .init("endodontics", "牙体牙髓病学", "通用"),
        .init("orthodontics", "口腔正畸学", "通用"),
        .init("oral and maxillofacial surgery", "口腔颌面外科学", "通用"),
        .init("pediatric dentistry", "儿童口腔医学", "通用"),
        .init("preventive dentistry", "口腔预防医学", "通用"),
        .init("evidence-based dentistry", "循证口腔医学", "通用"),
        .init("randomized controlled trial", "随机对照试验", "通用", "RCT"),
        .init("systematic review", "系统评价", "通用"),
        .init("meta-analysis", "荟萃分析", "通用"),
        .init("follow-up", "随访", "通用"),
        .init("complication", "并发症", "通用"),
        .init("patient-reported outcome", "患者报告结局", "通用", "PROM"),
        .init("oral health-related quality of life", "口腔健康相关生活质量", "通用", "OHRQoL"),
        .init("local anesthesia", "局部麻醉", "通用"),
        .init("antibiotic prophylaxis", "预防性使用抗生素", "通用"),
        .init("informed consent", "知情同意", "通用")
    ]

    /// 按中/英文或缩写搜索；query 为空返回全部。
    static func search(_ query: String) -> [DentalTermEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return entries }
        return entries.filter {
            $0.english.localizedCaseInsensitiveContains(q)
                || $0.chinese.localizedCaseInsensitiveContains(q)
                || (!$0.abbreviation.isEmpty && $0.abbreviation.localizedCaseInsensitiveContains(q))
        }
    }

    /// 中文术语 → 英文（检索词转换用），找不到返回 nil。
    static func english(forChinese chinese: String) -> String? {
        let q = chinese.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.first(where: { $0.chinese == q })?.english
            ?? entries.first(where: { $0.chinese.contains(q) && !q.isEmpty })?.english
    }

    /// 在待译文本中命中的术语（英文或缩写出现），供 AI 翻译指令注入，最多 20 条。
    static func matchedTerms(in text: String, limit: Int = 20) -> [DentalTermEntry] {
        let lower = text.lowercased()
        var result: [DentalTermEntry] = []
        for entry in entries {
            let hitEnglish = lower.contains(entry.english.lowercased())
            let hitAbbr = !entry.abbreviation.isEmpty && text.contains(entry.abbreviation)
            let hitChinese = text.contains(entry.chinese)
            if hitEnglish || hitAbbr || hitChinese {
                result.append(entry)
                if result.count >= limit { break }
            }
        }
        return result
    }

    /// 生成注入 AI 翻译指令的术语对照说明；无命中返回空字符串。
    static func glossaryInstruction(for text: String) -> String {
        let matched = matchedTerms(in: text)
        guard !matched.isEmpty else { return "" }
        let pairs = matched.map { entry -> String in
            entry.abbreviation.isEmpty
                ? "\(entry.english) = \(entry.chinese)"
                : "\(entry.english) (\(entry.abbreviation)) = \(entry.chinese)"
        }.joined(separator: "；")
        return "\n术语对照（必须按此译名翻译）：\(pairs)。"
    }
}
