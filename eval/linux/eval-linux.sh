#!/usr/bin/env bash
set -euo pipefail
src="$(cd "$1" && pwd)"
kit="$src/Sources/TabTypeKit"
lib="$PWD/llama-b11490"
hdr="$PWD/llama.cpp-b11490"
mkdir -p "$2"
cp shim.swift "$2/"
cd "$2"
cp "$kit"/Inference/{LlamaRuntime,TokenModel,VocabIndex}.swift .
cp "$kit"/{Context,Decoding,Eval,Personalization,Prompting}/*.swift .
sed '/^\/\/\/ Owns the loaded model/,$d' "$kit"/Inference/InferenceEngine.swift > GenerationGate.swift
cp "$src"/Sources/TabTypeEval/{Backends,main}.swift .
sed -i '/^        llama_backend_init()/i\        ggml_backend_load_all_from_path(ProcessInfo.processInfo.environment["LLAMA_LIB"])' LlamaRuntime.swift
sed -i 's/modelParams.n_gpu_layers = -1.*/modelParams.n_gpu_layers = 0/; /contextParams.n_ctx = /i\        contextParams.n_threads = 3; contextParams.n_threads_batch = 3' LlamaRuntime.swift
python3 - <<'PY'
from pathlib import Path
p=Path('main.swift')
s=p.read_text().replace('import CryptoKit','')
a=s.index('func digest(')
b=s.index('func probability')
s=s[:a]+'''func digest(_ file: URL) throws -> String {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/sha256sum")
    proc.arguments = [file.path]
    let pipe = Pipe()
    proc.standardOutput = pipe
    try proc.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else { fail("digest failed") }
    return String(String(decoding: output, as: UTF8.self).prefix(64))
}
''' + s[b:]
s=s[:s.index('case "catalog":')] + s[s.rindex('default:'):]
p.write_text(s)
PY
printf 'module llama { header "%s/include/llama.h" header "%s/ggml/include/ggml-backend.h" export * }\n' "$hdr" "$hdr" > module.modulemap
swiftc -O -emit-library -emit-module -module-name Accelerate shim.swift -o libAccelerate.so
common=(-I . -Xcc -I"$hdr/ggml/include" -L . -L "$lib" -Xlinker -rpath -Xlinker "$lib" -Xlinker -rpath -Xlinker "$PWD" -O -swift-version 6)
mapfile -t kitfiles < <(ls *.swift | grep -vE '^(shim|Backends|main)\.swift$')
swiftc "${common[@]}" -emit-library -emit-module -module-name TabTypeKit "${kitfiles[@]}" -lAccelerate -lllama -lggml -lggml-base -o libTabTypeKit.so
swiftc "${common[@]}" Backends.swift main.swift -lTabTypeKit -o tabtype-eval
