import Testing
import Foundation
@testable import LidAwakeCore

@Suite struct LocalAIProbeTests {
    let uid: uid_t = 501

    @Test func batchToolsAlwaysActive() {
        let ps = """
        501  2.0 /Users/u/.local/sh /Users/u/.local/share/uv/tools/mlx-audio/bin/python /Users/u/.local/bin/mlx_audio.stt.generate --audio a.m4a
        501  1.5 /Users/u/.local/sh /Users/u/.local/share/uv/tools/mlx-lm/bin/python -m mlx_lm.lora --model foo
        501  0.5 /opt/homebrew/bi /opt/homebrew/bin/ollama pull qwen4:35b-a3b
        501  0.3 /Users/u/.local/sh /Users/u/.local/share/uv/tools/huggingface-hub/bin/python /Users/u/.local/bin/hf download repo file
        501  0.2 /Users/u/.lmstudio/ /Users/u/.lmstudio/bin/lms get qwen
        501  3.0 /opt/homebrew/bi /opt/homebrew/bin/llama-quantize model.gguf out.gguf Q4_K_M
        """
        let got = LocalAIProbe.classify(psOutput: ps, uid: uid) { _ in nil }
        #expect(got == [
            "local-ai:mlx-audio",
            "local-ai:mlx-lm",
            "local-ai:ollama-pull",
            "local-ai:hf-download",
            "local-ai:lms-download",
            "local-ai:llama-cpp",
        ])
    }

    @Test func filtersOtherUsersAndLidawakeItself() {
        let ps = """
        502 90.0 /opt/homebrew/bi /opt/homebrew/bin/ollama pull qwen4
        501  0.0 /Users/u/.local/bi /Users/u/.local/bin/lidawake run -- ollama pull qwen4
        """
        let got = LocalAIProbe.classify(psOutput: ps, uid: uid) { _ in nil }
        #expect(got.isEmpty)
    }

    @Test func llamaServerRespectsSlotsAndCpuFallback() {
        let ps = "501  0.2 /opt/homebrew/bi /opt/homebrew/bin/llama-server -m qwen.gguf --port 8095\n"

        let idle = LocalAIProbe.classify(psOutput: ps, uid: uid) { url in
            #expect(url.absoluteString == "http://127.0.0.1:8095/slots")
            return Data(#"[{"id":0,"is_processing":false,"state":0}]"#.utf8)
        }
        #expect(idle.isEmpty)

        let busy = LocalAIProbe.classify(psOutput: ps, uid: uid) { _ in
            Data(#"[{"id":0,"is_processing":true,"state":1}]"#.utf8)
        }
        #expect(busy == ["local-ai:llama-server"])

        let psLoading = "501 42.0 /opt/homebrew/bi /opt/homebrew/bin/llama-server -m qwen.gguf --port=8091\n"
        let loading = LocalAIProbe.classify(psOutput: psLoading, uid: uid) { url in
            #expect(url.absoluteString == "http://127.0.0.1:8091/slots")
            return nil
        }
        #expect(loading == ["local-ai:llama-server"])
    }

    @Test func comfyUIRespectsQueueAndCpuFallback() {
        let ps = "501  0.5 /Users/u/AI/ComfyU /Users/u/AI/ComfyUI/.venv/bin/python main.py --listen 127.0.0.1 --port 8188 --preview-method auto\n"

        let idle = LocalAIProbe.classify(psOutput: ps, uid: uid) { url in
            #expect(url.absoluteString == "http://127.0.0.1:8188/queue")
            return Data(#"{"queue_running":[],"queue_pending":[]}"#.utf8)
        }
        #expect(idle.isEmpty)

        let running = LocalAIProbe.classify(psOutput: ps, uid: uid) { _ in
            Data(#"{"queue_running":[["x"]],"queue_pending":[]}"#.utf8)
        }
        #expect(running == ["local-ai:comfyui"])

        let pending = LocalAIProbe.classify(psOutput: ps, uid: uid) { _ in
            Data(#"{"queue_running":[],"queue_pending":[["y"]]}"#.utf8)
        }
        #expect(pending == ["local-ai:comfyui"])

        let psWarm = "501 30.0 /Users/u/AI/ComfyU /Users/u/AI/ComfyUI/.venv/bin/python main.py --listen 127.0.0.1 --port 8190 --preview-method auto\n"
        let fallback = LocalAIProbe.classify(psOutput: psWarm, uid: uid) { url in
            #expect(url.absoluteString == "http://127.0.0.1:8190/queue")
            return nil
        }
        #expect(fallback == ["local-ai:comfyui"])
    }

    @Test func longLivedRunnersRequireHighCPU() {
        let idlePS = """
        501  0.1 /Applications/Ol /Applications/Ollama.app/Contents/Resources/ollama serve
        501  0.0 /opt/homebrew/bi /opt/homebrew/bin/ollama run qwen4
        501  1.2 /Users/u/.lmstudio/ /Users/u/.lmstudio/extensions/backends/llama.cpp-mac/bin/llama-server-worker
        501 80.0 /Applications/LM /Applications/LM Studio.app/Contents/Frameworks/LM Studio Helper (Renderer).app/Contents/MacOS/LM Studio Helper (Renderer) --type=renderer
        501  0.5 /Users/u/AI/ACE-St /Users/u/AI/ACE-Step-1.5/.venv/bin/python /Users/u/AI/ACE-Step-1.5/.venv/bin/acestep --port 7860
        501  0.2 /Users/u/.local/sh /Users/u/.local/share/uv/tools/mlx-lm/bin/python /Users/u/.local/bin/mlx_lm.server
        501  0.2 /Users/u/.local/sh /Users/u/.local/share/uv/tools/mlx-audio/bin/python /Users/u/.local/bin/mlx_audio.server
        """
        #expect(LocalAIProbe.classify(psOutput: idlePS, uid: uid) { _ in nil }.isEmpty)

        let activePS = """
        501 45.0 /Applications/Ol /Applications/Ollama.app/Contents/Resources/ollama serve
        501 25.0 /Users/u/.lmstudio/ /Users/u/.lmstudio/extensions/backends/mlx-llm/worker
        501 55.0 /Users/u/AI/ACE-St /Users/u/AI/ACE-Step-1.5/.venv/bin/python /Users/u/AI/ACE-Step-1.5/.venv/bin/acestep --port 7860
        501 30.0 /Users/u/.local/sh /Users/u/.local/share/uv/tools/mlx-lm/bin/python /Users/u/.local/bin/mlx_lm.server
        501 20.0 /Users/u/.local/sh /Users/u/.local/share/uv/tools/mlx-audio/bin/python /Users/u/.local/bin/mlx_audio.server
        501 18.0 /opt/homebrew/bi /opt/homebrew/bin/llama-cli -m m.gguf
        """
        #expect(LocalAIProbe.classify(psOutput: activePS, uid: uid) { _ in nil } == [
            "local-ai:ollama",
            "local-ai:lmstudio",
            "local-ai:acestep",
            "local-ai:mlx-lm",
            "local-ai:mlx-audio",
            "local-ai:llama-cpp",
        ])
    }

    @Test func runnerParseArgs() {
        #expect(Runner.parseArgs([]) == nil)
        #expect(Runner.parseArgs(["--"]) == nil)
        #expect(Runner.parseArgs(["--agent"]) == nil)
        #expect(Runner.parseArgs(["--session"]) == nil)
        #expect(Runner.parseArgs(["--unknown", "echo"]) == nil)

        let simple = Runner.parseArgs(["ollama", "run", "qwen4"], defaultSession: "s0")
        #expect(simple == RunnerOptions(agent: "local-ai", session: "s0", grace: false, command: "ollama", arguments: ["run", "qwen4"]))

        let full = Runner.parseArgs(["--agent", "comfy", "--session", "c1", "--grace", "--", "python3", "--version"], defaultSession: "s0")
        #expect(full == RunnerOptions(agent: "comfy", session: "c1", grace: true, command: "python3", arguments: ["--version"]))

        let stopAtCmd = Runner.parseArgs(["echo", "--grace"], defaultSession: "s0")
        #expect(stopAtCmd == RunnerOptions(agent: "local-ai", session: "s0", grace: false, command: "echo", arguments: ["--grace"]))
    }

    @Test func runnerExecuteEngagesAndReleases() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lidawake-runner-\(UUID().uuidString)")
        let paths = Paths.current(env: ["LIDAWAKE_HOME": dir.path])
        let probe = FakeProbe()
        let power = RecordingPower()
        let store = StateStore(paths: paths)
        let engine = Engine(store: store, probe: probe, power: power, log: EventLog(url: paths.log), config: .default)

        let ok = RunnerOptions(agent: "local-ai", session: "r1", grace: false, command: "/usr/bin/true", arguments: [])
        #expect(Runner.execute(ok, engine: engine, renewInterval: 60) == 0)
        #expect(power.calls == ["set(true)", "set(false)"])
        #expect(store.read().leases.isEmpty)

        let fail = RunnerOptions(agent: "local-ai", session: "r2", grace: false, command: "/bin/sh", arguments: ["-c", "exit 7"])
        #expect(Runner.execute(fail, engine: engine, renewInterval: 60) == 7)
        #expect(power.calls == ["set(true)", "set(false)", "set(true)", "set(false)"])
        #expect(store.read().leases.isEmpty)

        let missing = RunnerOptions(agent: "local-ai", session: "r3", grace: false, command: "definitely-not-a-real-binary-\(UUID().uuidString)", arguments: [])
        #expect(Runner.execute(missing, engine: engine, renewInterval: 60) == 127)
        #expect(store.read().leases.isEmpty)
    }
}
