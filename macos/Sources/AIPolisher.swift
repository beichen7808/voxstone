import Foundation

/// AI 润色：支持两种模式
/// 1. 直连：客户端拿用户的 API Key 直接调 OpenAI 兼容接口
/// 2. 代理：请求自己的服务端，Key 只在服务端，用户无需配置
enum AIPolisher {
    static func polish(_ text: String, completion: @escaping (Result<String, Error>) -> Void) {
        let s = Settings.shared
        guard s.aiEnabled else {
            completion(.success(text))
            return
        }
        if s.aiUseProxy {
            polishViaProxy(text, completion: completion)
        } else if !s.aiAPIKey.isEmpty {
            polishDirect(text, completion: completion)
        } else {
            completion(.success(text))
        }
    }

    private static func systemPrompt(for style: String) -> String {
        if style == "深度整理" {
            return "你是中文语音输入整理助手。把用户口述的内容整理成通顺、书面化的表达，保留原意，去掉口头禅和重复，补全标点，不添加用户没提到的信息。只输出整理后的文字，不要任何解释。"
        }
        return "你是中文语音输入整理助手。修正错别字、补全标点、去掉口头禅和重复，尽量保留用户原话，不改变原意，不添加内容。只输出整理后的文字，不要任何解释。"
    }

    // MARK: - 直连模式

    private static func polishDirect(_ text: String, completion: @escaping (Result<String, Error>) -> Void) {
        let s = Settings.shared
        var base = s.aiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty, let url = URL(string: base + "/chat/completions") else {
            completion(.failure(NSError(domain: "AI", code: 1,
                                        userInfo: [NSLocalizedDescriptionKey: "接口地址无效"])))
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(s.aiAPIKey)", forHTTPHeaderField: "Authorization")

        let body: [String: Any] = [
            "model": s.aiModel,
            "temperature": 0.3,
            "messages": [
                ["role": "system", "content": systemPrompt(for: s.aiStyle)],
                ["role": "user", "content": text]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: req) { data, _, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                let raw = data.flatMap { String(data: $0, encoding: .utf8) } ?? "无返回"
                vlog("AI 解析失败: \(raw.prefix(200))")
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "AI", code: 2,
                                                userInfo: [NSLocalizedDescriptionKey: "返回格式无法解析"])))
                }
                return
            }
            let result = content.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { completion(.success(result)) }
        }.resume()
    }

    // MARK: - 代理模式

    private static func polishViaProxy(_ text: String, completion: @escaping (Result<String, Error>) -> Void) {
        let s = Settings.shared
        let raw = s.aiProxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, let url = URL(string: raw) else {
            completion(.failure(NSError(domain: "AI", code: 3,
                                        userInfo: [NSLocalizedDescriptionKey: "代理地址无效"])))
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(s.aiProxyToken, forHTTPHeaderField: "X-Voice-Token")

        let body: [String: Any] = ["text": text, "style": s.aiStyle]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: req) { data, _, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "AI", code: 4,
                                                userInfo: [NSLocalizedDescriptionKey: "代理返回无法解析"])))
                }
                return
            }
            if let err = json["error"] as? String {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "AI", code: 5,
                                                userInfo: [NSLocalizedDescriptionKey: err])))
                }
                return
            }
            let content = (json["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { completion(.success(content)) }
        }.resume()
    }
}
