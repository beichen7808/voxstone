import Foundation

/// 需要用户自己填写的发布信息
enum AppConfig {
    /// 默认更新源：GitHub Release API，例如
    /// https://api.github.com/repos/用户名/仓库名/releases/latest
    /// 留空时可以在「关于」页里手动填写
    static let defaultUpdateFeed = ""

    /// 内测申请接收邮箱；留空表示报名通道暂未开放
    static let betaEmail = ""

    /// 内测申请邮件的主题
    static let betaSubject = "语砚内测申请"
}

enum AppVersion {
    static var short: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    static var display: String { "v\(short)" }

    /// App 包的构建时间，作为「更新日期」展示
    static var updatedAt: Date? {
        try? Bundle.main.bundleURL
            .resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
    }

    /// 比较版本号，返回 lhs 是否比 rhs 新
    static func isNewer(_ lhs: String, than rhs: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                .split(separator: ".")
                .map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = parts(lhs)
        let b = parts(rhs)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

struct UpdateInfo {
    let version: String
    let notes: String
    let downloadURL: URL
    let pageURL: URL
}

enum UpdateChecker {
    enum CheckError: LocalizedError {
        case notConfigured
        case badResponse
        case noDownload

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "尚未配置更新源地址"
            case .badResponse: return "更新源返回了无法识别的数据"
            case .noDownload: return "更新源里没有找到下载地址"
            }
        }
    }

    /// 检查是否有新版本；success(nil) 表示已是最新
    static func check(completion: @escaping (Result<UpdateInfo?, Error>) -> Void) {
        let feed = Settings.shared.updateFeedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !feed.isEmpty, let url = URL(string: feed) else {
            completion(.failure(CheckError.notConfigured))
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        URLSession.shared.dataTask(with: request) { data, _, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else {
                DispatchQueue.main.async { completion(.failure(CheckError.badResponse)) }
                return
            }

            let notes = json["body"] as? String ?? ""
            let pageString = json["html_url"] as? String ?? ""
            let assets = json["assets"] as? [[String: Any]] ?? []
            let assetString = assets
                .compactMap { $0["browser_download_url"] as? String }
                .first { $0.hasSuffix(".dmg") || $0.hasSuffix(".zip") }
                ?? assets.first?["browser_download_url"] as? String

            guard let downloadString = assetString ?? (pageString.isEmpty ? nil : pageString),
                  let downloadURL = URL(string: downloadString),
                  let pageURL = URL(string: pageString.isEmpty ? downloadString : pageString) else {
                DispatchQueue.main.async { completion(.failure(CheckError.noDownload)) }
                return
            }

            let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            if AppVersion.isNewer(version, than: AppVersion.short) {
                let info = UpdateInfo(version: version,
                                      notes: notes,
                                      downloadURL: downloadURL,
                                      pageURL: pageURL)
                DispatchQueue.main.async { completion(.success(info)) }
            } else {
                DispatchQueue.main.async { completion(.success(nil)) }
            }
        }.resume()
    }
}
