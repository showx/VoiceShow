import Foundation

enum Preset: String, Codable, CaseIterable, Identifiable {
    case vivian = "Vivian", serena = "Serena", uncle = "Uncle_Fu"
    case dylan = "Dylan", eric = "Eric", ryan = "Ryan", aiden = "Aiden"
    case anna = "Ono_Anna", sohee = "Sohee"

    var id: String { rawValue }
    var name: String { rawValue.replacingOccurrences(of: "_", with: " ") }
    var description: String {
        switch self {
        case .vivian: "明亮女声 · 普通话"
        case .serena: "柔和女声 · 普通话"
        case .uncle: "醇厚男声 · 普通话"
        case .dylan: "青年男声 · 北京话"
        case .eric: "活力男声 · 四川话"
        case .ryan: "清晰男声 · 英语"
        case .aiden: "自然男声 · 英语"
        case .anna: "轻快女声 · 日语"
        case .sohee: "温暖女声 · 韩语"
        }
    }
}
enum Language: String, Codable, CaseIterable, Identifiable {
    case chinese, english, japanese, korean
    var id: String { rawValue }
    var label: String {
        switch self {
        case .chinese: "中文"
        case .english: "英语"
        case .japanese: "日语"
        case .korean: "韩语"
        }
    }
    var examples: [String] {
        switch self {
        case .chinese: [
            "天刚亮，街角的面包店就开门了。空气里飘着黄油的香味。",
            "请把照片拖进时间线，再点右上角的按钮，就能导出视频。",
            "你听见了吗？窗外的雨停了，我们出去走走吧！",
            "明天上午九点半，第二趟列车将从三号站台出发。"
        ]
        case .english: ["The bakery opened at sunrise. The whole street smelled of warm bread.",
                        "Did you hear that? The rain has stopped. Let's go for a walk!"]
        case .japanese: ["朝早く、街角のパン屋さんが開きました。焼きたてのパンの香りがします。",
                         "雨が止みましたね。ちょっと散歩に行きませんか。"]
        case .korean: ["이른 아침에 골목 빵집이 문을 열었어요. 따뜻한 빵 냄새가 나요.",
                       "비가 그쳤네요. 같이 산책하러 갈까요?"]
        }
    }
}
