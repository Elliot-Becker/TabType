# Isolated test worktrees only. Run exactly the same CPU-only llama.cpp settings
# on 2.3.1 and the candidate when a macOS guest can't complete the Metal run.
from pathlib import Path
import sys
root = Path(sys.argv[1])
p = root / 'Sources/TabTypeKit/Inference/LlamaRuntime.swift'
s = p.read_text()
assert 'modelParams.n_gpu_layers = -1' in s
s = s.replace('modelParams.n_gpu_layers = -1   // everything on Metal', '''modelParams.n_gpu_layers = 0
        let cpuOnly = UnsafeMutablePointer<OpaquePointer?>.allocate(capacity: 1)
        cpuOnly.initialize(to: nil)
        defer { cpuOnly.deinitialize(count: 1); cpuOnly.deallocate() }
        modelParams.devices = cpuOnly''')
s = s.replace('var contextParams = llama_context_default_params()', '''var contextParams = llama_context_default_params()
        contextParams.offload_kqv = false
        contextParams.op_offload = false
        contextParams.n_threads = 3
        contextParams.n_threads_batch = 3''')
s = s.replace('llama_log_set({ _, _, _ in }, nil)', 'if ProcessInfo.processInfo.environment["TRACE_LOAD"] == nil { llama_log_set({ _, _, _ in }, nil) }')
p.write_text(s)
