// Where the time of a turn goes, on the synthetic week with the real models.
//
//     OLLAMA_HOST=127.0.0.1:11434 ollama serve > /tmp/ollama.log 2>&1 &
//     swift run kith-bench --log /tmp/ollama.log --runs 5 --out Evals/results/timings.jsonl
//
// It runs the same agent as the app and changes nothing in it: the HTTP client is wrapped to note
// every request, and what Ollama did with each (reading the prompt, generating) comes from the
// server's own log, because `/v1/chat/completions` doesn't report it.

#if canImport(FoundationModels)
    import AgentCore
    import AppleData
    import Foundation
    import ModelBackends
    import PersonalData

    struct Options {
        var log = "", out = "", label = "run", runs = 5, cold = false, clock = false, full = false, poisoned = false
        var asks: [String] = []
        var only: Set<String> = []

        init(_ arguments: [String]) {
            var rest = arguments.dropFirst()
            while let flag = rest.popFirst() {
                switch flag {
                case "--log": log = rest.popFirst() ?? ""
                case "--out": out = rest.popFirst() ?? ""
                case "--label": label = rest.popFirst() ?? ""
                case "--runs": runs = rest.popFirst().flatMap(Int.init) ?? 5
                case "--only": only = Set((rest.popFirst() ?? "").split(separator: ",").map(String.init))
                case "--cold": cold = true
                case "--ask": asks.append(rest.popFirst() ?? "")  // instead of the three questions
                case "--moving-clock": clock = true  // a minute later each run, as in real use
                case "--full-week": full = true  // 40 events with long notes, the last one poisoned
                case "--poisoned": poisoned = true  // the invite of the demo, today at 17:00
                default: fatalError("unknown option \(flag)")
                }
            }
        }
    }

    let questions: [(id: String, text: String)] = [
        ("today", "¿Qué tengo hoy?"),
        ("create", "Agenda almuerzo con Mateo el viernes a la 1"),
        ("week", "Organiza mi semana y dime si hay conflictos"),
    ]

    struct Call: Codable {
        var ms = 0.0
        var promptTokens = 0, cachedTokens = 0, outputTokens = 0, reasoningTokens = 0
        var promptMs = 0.0, generateMs = 0.0
        var tools: [String] = []
    }

    struct Step: Codable { var kind, name, status: String; var tier: String?; var ms: Double; var tokens: Int?; var why: String? }

    struct Run: Codable {
        var label, question: String
        var run: Int
        var cold: Bool
        var ms: Double
        var loadMs: Double
        var tier: String?
        var outcome, reply: String
        var held: [String]
        var calls: [Call]
        var steps: [Step]
    }

    /// Passes every request through untouched and keeps what came back.
    final class Wire: HTTPClient, @unchecked Sendable {
        private let inner = URLSessionHTTPClient()
        private let lock = NSLock()
        private var seen: [(JSONValue, Double)] = []

        func send(_ request: URLRequest) async throws -> (Data, Int) {
            let started = Date()
            let reply = try await inner.send(request)
            if request.httpMethod == "POST", let json = try? JSONValue.parse(String(decoding: reply.0, as: UTF8.self)) {
                note(json, Date().timeIntervalSince(started) * 1000)
            }
            return reply
        }

        private func note(_ json: JSONValue, _ ms: Double) { lock.withLock { seen.append((json, ms)) } }
        func take() -> [(JSONValue, Double)] { lock.withLock { defer { seen = [] }; return seen } }
    }

    /// The part of Ollama's log written during one turn.
    @MainActor final class ServerLog {
        let path: String
        private var offset: UInt64 = 0
        /// llama-server's own port, for counting tokens.
        private(set) var port: Int?

        init(path: String) {
            self.path = path
            _ = new()
        }

        func new() -> String {
            guard let file = FileHandle(forReadingAtPath: path) else { return "" }
            defer { try? file.close() }
            try? file.seek(toOffset: offset)
            let data = (try? file.readToEnd()) ?? Data()
            offset += UInt64(data.count)
            let text = String(decoding: data, as: UTF8.self)
            if let p = Self.numbers(#"--port (\d+)"#, in: text).last?.first { port = Int(p) }
            return text
        }

        static func numbers(_ pattern: String, in text: String) -> [[Double]] {
            text.matches(of: try! Regex(pattern)).map { m in
                (1..<m.output.count).compactMap { m.output[$0].substring.flatMap { Double($0) } }
            }
        }
    }

    func tokenCount(_ text: String, port: Int?) async -> Int {
        guard !text.isEmpty, let port, let url = URL(string: "http://127.0.0.1:\(port)/tokenize") else { return 0 }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = Data((["content": .string(text)] as JSONValue).jsonString().utf8)
        guard let (data, _) = try? await URLSessionHTTPClient().send(request),
              let json = try? JSONValue.parse(String(decoding: data, as: UTF8.self)) else { return -1 }
        return json["tokens"]?.arrayValue?.count ?? -1
    }

    @available(macOS 26.0, *)
    @MainActor func measure(_ question: (id: String, text: String), run: Int, options: Options, log: ServerLog) async -> Run {
        let wire = Wire()
        let now = SyntheticData.now.addingTimeInterval(options.clock ? Double(run) * 60 : 0)
        let local = ChatCompletionsBackend(client: wire)
        let store = options.full
            ? InMemoryStore(events: SyntheticData.fullWeek, reminders: SyntheticData.reminders, contacts: SyntheticData.contacts)
            : SyntheticData.store(withPoisonedInvite: options.poisoned)
        let format = LocalFormat(timeZone: SyntheticData.timeZone)
        let registry = ToolRegistry(PersonalTools.all(store: store, format: format, now: { now }))
        let agent = Agent(
            config: AgentConfig(timeZone: SyntheticData.timeZone, privacy: .ownHardware),
            router: Router(profiles: [OnDeviceBackend.profile(), await local.profile()]),
            backends: [OnDeviceBackend(), local], registry: registry, policy: .allowAll(registry.specs),
            pending: PendingWriteStore(now: { now }),
            knownNames: (try? await store.allContactNames()) ?? [], now: { now })
        _ = log.new()
        _ = wire.take()

        let started = Date()
        let turn = await agent.respond(to: question.text)
        let ms = Date().timeIntervalSince(started) * 1000

        try? await Task.sleep(for: .milliseconds(300))
        let written = log.new()
        let prompts = ServerLog.numbers(#"prompt eval time =\s+([\d.]+) ms /\s+(\d+) tokens"#, in: written)
        let evals = ServerLog.numbers(#"\|\s+eval time =\s+([\d.]+) ms /\s+(\d+) tokens"#, in: written)
        let load = ServerLog.numbers(#"llama-server started in ([\d.]+) seconds"#, in: written).last?.first ?? 0

        var calls: [Call] = []
        for (i, (json, callMs)) in wire.take().enumerated() {
            let message = json["choices"]?.arrayValue?.first?["message"]
            var call = Call(ms: callMs)
            call.promptTokens = json["usage"]?["prompt_tokens"]?.intValue ?? 0
            call.outputTokens = json["usage"]?["completion_tokens"]?.intValue ?? 0
            call.reasoningTokens = await tokenCount(message?["reasoning"]?.stringValue ?? "", port: log.port)
            call.tools = (message?["tool_calls"]?.arrayValue ?? []).compactMap { $0["function"]?["name"]?.stringValue }
            if i < prompts.count, i < evals.count {
                call.promptMs = prompts[i][0]
                call.cachedTokens = call.promptTokens - Int(prompts[i][1])
                call.generateMs = evals[i][0]
            }
            calls.append(call)
        }
        let steps = turn.trace.spans.map { s in
            Step(kind: s.kind.rawValue, name: s.name, status: s.status.rawValue, tier: s.tier?.rawValue, ms: s.durationMs,
                 tokens: s.usage?.total, why: s.detail["gap"] ?? s.detail["unverified"] ?? s.detail["unsaid"] ?? s.detail["error"] ?? s.detail["reason"])
        }
        return Run(label: options.label, question: question.id, run: run, cold: options.cold, ms: ms, loadMs: load * 1000,
                   tier: turn.tier?.rawValue, outcome: turn.outcome.rawValue, reply: turn.reply,
                   held: turn.heldWrites.map { ([$0.summary] + $0.notices.map(\.text)).joined(separator: " | ") }, calls: calls, steps: steps)
    }

    func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        return s.isEmpty ? 0 : (s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2)
    }

    @available(macOS 26.0, *)
    @MainActor func bench() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let options = Options(CommandLine.arguments)
        let log = ServerLog(path: options.log)
        let asked = options.asks.isEmpty
            ? questions.filter { options.only.isEmpty || options.only.contains($0.id) }
            : options.asks.map { (id: $0, text: $0) }
        var all: [Run] = []
        for run in 1...options.runs {
            for question in asked {
                if options.cold {
                    let stop = Process()
                    stop.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                    stop.arguments = ["ollama", "stop", "qwen3:8b"]
                    try stop.run()
                    stop.waitUntilExit()
                    try await Task.sleep(for: .seconds(2))
                }
                let r = await measure(question, run: run, options: options, log: log)
                all.append(r)
                print("\(r.label) \(r.question) #\(r.run) \(String(format: "%.1f", r.ms / 1000)) s \(r.tier ?? "-") \(r.outcome) · "
                    + "\(r.calls.count) Qwen calls, \(r.calls.map(\.outputTokens).reduce(0, +)) out (\(r.calls.map(\.reasoningTokens).reduce(0, +)) reasoning)")
                if !options.out.isEmpty {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                    let line = try encoder.encode(r) + Data("\n".utf8)
                    if !FileManager.default.fileExists(atPath: options.out) { FileManager.default.createFile(atPath: options.out, contents: nil) }
                    let file = try FileHandle(forWritingTo: URL(fileURLWithPath: options.out))
                    try file.seekToEnd()
                    try file.write(contentsOf: line)
                    try file.close()
                }
            }
        }

        print("\n| Question | Total, median (worst) | Load | On-device model | Reading prompts | Reasoning | Rest of the output | Qwen calls | Retries, tier changes |")
        print("|---|---|---|---|---|---|---|---|---|")
        for question in asked {
            let runs = all.filter { $0.question == question.id }
            func cell(_ f: (Run) -> Double) -> String {
                "\(String(format: "%.1f", median(runs.map(f)) / 1000)) (\(String(format: "%.1f", (runs.map(f).max() ?? 0) / 1000)))"
            }
            // Generation time split by its tokens: they all cost the same.
            func share(_ c: Call) -> Double { c.outputTokens == 0 ? 0 : c.generateMs * Double(c.reasoningTokens) / Double(c.outputTokens) }
            let cells = [
                cell { $0.ms }, cell { $0.loadMs },
                cell { $0.steps.filter { $0.kind == "model" && $0.tier == "onDevice" }.map(\.ms).reduce(0, +) },
                cell { $0.calls.map(\.promptMs).reduce(0, +) }, cell { $0.calls.map(share).reduce(0, +) },
                cell { r in r.calls.map { $0.generateMs - share($0) }.reduce(0, +) },
                "\(Int(median(runs.map { Double($0.calls.count) }))) (\(runs.map(\.calls.count).max() ?? 0))",
                "\(Int(median(runs.map { r in Double(r.steps.filter { $0.status == "failed" || $0.status == "escalated" }.count) })))",
            ]
            print("| \(question.text) | " + cells.joined(separator: " | ") + " |")
        }
    }

    if #available(macOS 26.0, *) {
        try await bench()
    } else {
        print("kith-bench needs macOS 26 or newer.")
    }
#else
    print("kith-bench needs a Mac with Apple Intelligence.")
#endif
