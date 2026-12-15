import Foundation

public enum LocalAIProbe {
    private static let highCPUThreshold = 15.0
    private static let llamaBatchTools: Set<String> = [
        "llama-quantize", "llama-bench", "llama-imatrix", "llama-perplexity", "llama-export-lora",
    ]
    private static let llamaInteractiveTools: Set<String> = ["llama-cli", "llama-mtmd-cli"]

    private static let noProxySession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 0.3
        cfg.timeoutIntervalForResource = 0.3
        return URLSession(configuration: cfg)
    }()

    public static func detectActive() -> Set<String> {
        guard let r = runProcess("/bin/ps", ["-axo", "uid=,pcpu=,comm=,args="], timeout: 2),
              r.status == 0 else { return [] }
        return classify(psOutput: r.stdout, uid: getuid(), httpFetch: fetchLocal)
    }

    private static func fetchLocal(_ url: URL) -> Data? {
        let box = DataBox()
        let sem = DispatchSemaphore(value: 0)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 0.3)
        req.httpMethod = "GET"
        let task = noProxySession.dataTask(with: req) { data, resp, err in
            if err == nil, let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode), let data {
                box.set(data)
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 0.4) == .timedOut {
            task.cancel()
            return nil
        }
        let data = box.get()
        return data.isEmpty ? nil : data
    }

    /// Classifies active Local AI jobs from `ps -axo uid=,pcpu=,comm=,args=` output.
    /// Idle background servers/apps are excluded so they never hold sleep locks.
    public static func classify(psOutput: String, uid: uid_t, httpFetch: (URL) -> Data?) -> Set<String> {
        var active = Set<String>()
        var endpointCache: [URL: Data?] = [:]

        func cachedFetch(_ url: URL) -> Data? {
            if let hit = endpointCache[url] { return hit }
            let fetched = httpFetch(url)
            endpointCache[url] = fetched
            return fetched
        }

        for rawLine in psOutput.split(whereSeparator: \.isNewline) {
            guard let row = parseRow(String(rawLine)), row.uid == uid else { continue }
            let tokens = row.args.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard !tokens.isEmpty else { continue }
            let rawExec = basename(tokens[0])
            if rawExec == "lidawake" { continue }

            let (execName, subTokens) = unwrapPython(exec0: rawExec, tokens: tokens)
            let subcommand = subTokens.first(where: { !$0.hasPrefix("-") })

            // 1. Batch CLI tools (active whenever running).
            if let execName {
                if execName.hasPrefix("mlx_audio."), execName != "mlx_audio.server" {
                    active.insert("local-ai:mlx-audio")
                    continue
                }
                if execName.hasPrefix("mlx_lm."), execName != "mlx_lm.server", execName != "mlx_lm.chat" {
                    active.insert("local-ai:mlx-lm")
                    continue
                }
                if execName == "ollama", subcommand == "pull" || subcommand == "create" {
                    active.insert("local-ai:ollama-pull")
                    continue
                }
                if (execName == "hf" || execName == "huggingface-cli"), subcommand == "download" {
                    active.insert("local-ai:hf-download")
                    continue
                }
                if execName == "lms", subcommand == "get" {
                    active.insert("local-ai:lms-download")
                    continue
                }
                if llamaBatchTools.contains(execName) {
                    active.insert("local-ai:llama-cpp")
                    continue
                }
            }

            // 2. llama-server: active when any slot is processing (or high CPU while loading).
            if execName == "llama-server" {
                let port = extractPort(from: tokens, defaultPort: 8090)
                if let url = URL(string: "http://127.0.0.1:\(port)/slots"),
                   let busy = cachedFetch(url).flatMap(isLlamaServerBusy) {
                    if busy { active.insert("local-ai:llama-server") }
                } else if row.pcpu >= highCPUThreshold {
                    active.insert("local-ai:llama-server")
                }
                continue
            }

            // 3. ComfyUI: active when running/pending queue is non-empty (or high CPU fallback).
            let lowerArgs = row.args.lowercased()
            if execName == "main.py",
               lowerArgs.contains("comfy") || row.args.contains("--preview-method") || row.args.contains("8188") {
                let port = extractPort(from: tokens, defaultPort: 8188)
                if let url = URL(string: "http://127.0.0.1:\(port)/queue"),
                   let busy = cachedFetch(url).flatMap(isComfyUIBusy) {
                    if busy { active.insert("local-ai:comfyui") }
                } else if row.pcpu >= highCPUThreshold {
                    active.insert("local-ai:comfyui")
                }
                continue
            }

            // 4. Long-lived servers / interactive tools: active only under sustained compute load.
            guard row.pcpu >= highCPUThreshold else { continue }

            if execName == "ollama" {
                active.insert("local-ai:ollama")
            } else if (row.args.contains(".lmstudio/extensions/backends/") || execName == "llmster"),
                      !row.args.contains("Renderer"),
                      !row.args.contains("GPU Process"),
                      !row.args.contains("--type=renderer"),
                      !row.args.contains("--type=gpu-process") {
                active.insert("local-ai:lmstudio")
            } else if execName?.lowercased() == "acestep" || lowerArgs.contains("acestep") || lowerArgs.contains("ace-step") {
                active.insert("local-ai:acestep")
            } else if execName == "mlx_lm.server" || execName == "mlx_lm.chat" {
                active.insert("local-ai:mlx-lm")
            } else if execName == "mlx_audio.server" {
                active.insert("local-ai:mlx-audio")
            } else if let execName, llamaInteractiveTools.contains(execName) {
                active.insert("local-ai:llama-cpp")
            }
        }
        return active
    }

    static func isLlamaServerBusy(_ data: Data) -> Bool? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let slots: [[String: Any]]
        if let list = obj as? [[String: Any]] {
            slots = list
        } else if let dict = obj as? [String: Any], let list = dict["slots"] as? [[String: Any]] {
            slots = list
        } else {
            return nil
        }
        return slots.contains { slot in
            (slot["is_processing"] as? Bool) == true || ((slot["state"] as? Int) ?? 0) != 0
        }
    }

    static func isComfyUIBusy(_ data: Data) -> Bool? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let running = obj["queue_running"] as? [Any]
        let pending = obj["queue_pending"] as? [Any]
        if running == nil && pending == nil { return nil }
        return (running?.isEmpty == false) || (pending?.isEmpty == false)
    }

    private struct Row {
        let uid: uid_t
        let pcpu: Double
        let args: String
    }

    private static func parseRow(_ line: String) -> Row? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let uidEnd = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }),
              let uid = uid_t(trimmed[..<uidEnd]) else { return nil }

        let afterUID = trimmed[uidEnd...].drop(while: { $0 == " " || $0 == "\t" })
        guard let cpuEnd = afterUID.firstIndex(where: { $0 == " " || $0 == "\t" }),
              let pcpu = Double(String(afterUID[..<cpuEnd]).replacingOccurrences(of: ",", with: ".")) else {
            return nil
        }

        let afterCPU = afterUID[cpuEnd...].drop(while: { $0 == " " || $0 == "\t" })
        guard let commEnd = afterCPU.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
        let args = String(afterCPU[commEnd...].drop(while: { $0 == " " || $0 == "\t" }))
        guard !args.isEmpty else { return nil }
        return Row(uid: uid, pcpu: pcpu, args: args)
    }

    private static func basename(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    private static func unwrapPython(exec0: String, tokens: [String]) -> (execName: String?, subTokens: [String]) {
        let lower0 = exec0.lowercased()
        guard lower0 == "python" || lower0.hasPrefix("python3") || lower0.hasPrefix("python2") else {
            return (exec0, Array(tokens.dropFirst()))
        }
        var i = 1
        while i < tokens.count {
            let tok = tokens[i]
            if tok == "-c" { return (nil, []) }
            if tok == "-m" {
                guard i + 1 < tokens.count else { return (nil, []) }
                return (basename(tokens[i + 1]), Array(tokens.dropFirst(i + 2)))
            }
            if tok == "-W" || tok == "-X" {
                i += 2
                continue
            }
            if tok.hasPrefix("-") {
                i += 1
                continue
            }
            return (basename(tok), Array(tokens.dropFirst(i + 1)))
        }
        return (exec0, [])
    }

    private static func extractPort(from tokens: [String], defaultPort: Int) -> Int {
        for (i, tok) in tokens.enumerated() {
            if tok == "--port", i + 1 < tokens.count, let port = Int(tokens[i + 1]), (1...65535).contains(port) {
                return port
            }
            if tok.hasPrefix("--port="), let port = Int(tok.dropFirst(7)), (1...65535).contains(port) {
                return port
            }
        }
        return defaultPort
    }
}
