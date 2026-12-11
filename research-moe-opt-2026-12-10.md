# MoE config optimization — forum research brief (2026-12-10)

Compiled by Hermes from Reddit/forums/GitHub for the Basalt config on this machine
(2x RTX 5080 peer mode, Qwen4-35B-A3B NVFP4 / Unbound v1.2, experts in RAM via `ple-io ram`,
int8 KV, max-context 262144, max-running 4, spec window 8, peer-reserve 2048 / ram-reserve 8192 /
checkpoint-pool 1024 MiB).

## Sources

1. **DocShotgun gist — "Performant local mixture-of-experts CPU inference with GPU acceleration in llama.cpp"** (Jan 2026)
   https://gist.github.com/DocShotgun/a02a4c0c0a57e43ff4f038b46ca66ae0
2. **DevelopersDigest — "llama.cpp MoE Offload: --n-cpu-moe vs the New Expert Cache"** (Oct 2026)
   https://www.developersdigest.tech/blog/llama-cpp-moe-offload-n-cpu-moe-vs-moe-cache-2026
   (covers llama.cpp PRs #29887 + #30112: GPU expert cache `--moe-cache-mib`, merged Oct 7 2026)
3. **FreakyJolly — "llama.cpp MoE Offload: n-cpu-moe, cpu-moe, override-tensor"** (Nov 2026)
   https://freakyjolly.com/llama-cpp-moe-offload/
4. **ik_llama.cpp discussion #718 — "Help w/ Faster prefill on CPU-MoE?"** (2x24GB 4090, 128k ctx, 8-bit KV)
   https://github.com/ikawrakow/ik_llama.cpp/discussions/718
5. **llama.cpp discussion #21112 — "Optimize my llama.cpp"** (community parameter swaps)
   https://github.com/ggml-org/llama.cpp/discussions/21112
6. r/LocalLLaMA threads: "Reviewing speed optimizations on llamacpp for large MoE models on multiGPU rigs
   (fitparams vs -ngl/-ncmoe vs other flags, P2P, overclocking)"; "Drastically improve prompt processing
   speed for --n-cpu-moe partially offloaded models"; "--fit can give major speedups over --ot (2x3090)".

## Findings mapped to this setup

### 1. Expert cache sizing — the "10% rule" (source 2)
llama.cpp's new GPU expert cache (`--moe-cache-mib`, PR #29887/#30112) keeps an LRU cache of
RAM-resident experts on the GPU; only cache misses go over PCIe. PR author's RTX 5090:
`--cpu-moe` + cache = 67.8 tok/s vs 30.8 for `--fit` (2.2x decode). Sizing guidance:
- chat / short turns: cache as large as VRAM allows alongside `--cpu-moe`
- **long prompts every turn: cache ~= 10% of total expert size** so whole expert layers stay
  resident for prompt processing
- cache only helps batches <= 32 tokens (design limit)
Basalt already streams experts (`ple-io ram`) and the engine reports **99.3% decode expert-cache
hit rate** (276/278) — decode is already cache-saturated. The lever is **prefill**: size the
expert cache (basalt equivalent knob) to ~10% of the expert footprint so prefill doesn't
re-stream everything. Check the knob map from session "Map Basalt tuning knobs"
(ses_da017e5d9ffdHBZRGp1hrnpslB) for the exact basalt flag.

### 2. Prefill batch size — 4096/4096 (source 1)
For CPU+GPU MoE, llama.cpp defaults (-b 2048, -ub 512) are "likely too small". Recommendation:
`-b 4096 -ub 4096` (physical batch = VRAM driver; may require giving up some resident expert
layers). Larger physical batch = fewer PCIe round-trips while streaming experts during prefill.
Find basalt's logical/physical batch knobs in the knob map and test 2048 -> 4096.

### 3. Expert-layer pinning into spare VRAM (sources 1, 3)
Keep all "always active" params (attention, dense FFN, shared expert) on GPU — already the case.
Then use **leftover VRAM to pin the hottest routed-expert layers resident** instead of streaming
every expert every token. llama.cpp does this with `-ot "blk\.(0|...|30)\.=CUDA0,exps=CPU"` or
`--n-cpu-moe N` (counts from the HIGHEST layer number). Engine log from the 20:14 bench:
CUDA1 streamed 21,920 experts, CUDA0 25,502 — pinning a few layers per GPU should cut that
volume. Multi-GPU: split pinned layers across both cards (`-ot` per-device regexes).

### 4. Primary GPU for offloaded prompt processing (source 1)
`-mg` picks the primary GPU for full-GPU prompt offload in multi-GPU setups — choose the card
with the highest PCIe bandwidth / most headroom. Verify which of GPU0/GPU1 basalt treats as
primary in peer mode and whether it matches the busier card.

### 5. Offload min-batch threshold (source 1)
`GGML_OP_OFFLOAD_MIN_BATCH` (default 32 tokens): below this, prompt processing is NOT fully
delegated to GPU. With limited PCIe and many CPU weights, 32 is too low — the copy cost can
exceed the benefit for small batches. If basalt exposes an equivalent threshold, raise it for
prefill-heavy use.

### 6. Prefill GPU utilization (source 4)
ik_llama #718: during CPU-MoE prefill both GPUs idle at 1-10% SM; suggested levers:
`-ot` FFN pinning patterns to keep both GPUs busy without OOM, practical `-ub`/`-amb` ranges
for 128k ctx with 8-bit KV, NUMA mode (distribute vs isolate) on big prefill. Directly
relevant: our 128k prefill runs at ~18k tok/s with peer streaming — same bottleneck shape.

### 7. Threads / CPU affinity (source 5)
Discussion #21112: all cores best for prompt processing, fewer threads sometimes best for
generation; `--threads` + `--cpu-range` per phase. Expert streaming from RAM is CPU/PCIe-bound —
check basalt's worker-thread knob and P-core pinning.

### 8. Misc from #21112
- `--parallel 1` for single-user latency (basalt max-running 4 is for throughput; bench shipped 6)
- `--no-mmap` / `--mlock` when RAM is ample (we have ~48-52 GB free)
- `-ctk q8_0 -ctv q8_0` (int8 KV) — already set ✓
- `-fa on` (flash attention) — verify basalt equivalent is on

### 9. Power / overclock (r/LocalLLaMA multiGPU thread)
OC + power-limit raises show up in multi-GPU MoE threads. The optimization session already
applied **320 W** to both cards — validate thermals/stability under the bench, not just idle.

## Bench context (for interpreting results)
A/B bench finished 20:20 (stock vs Unbound v1.2, ABBA, 2 reps, seed 1):
prefill 16k -1.3%, prefill 128k -1.6%, decode conv -5.0%, struct -7.2%, prose +6.8%.
Unbound's struct-decode regression is the most consistent gap — worth checking whether
Unbound changed expert placement/cache behavior vs stock.
Full results: %LOCALAPPDATA%\basalt-automation\bench-abba-20261210-201253\summary.md

## USER RULE (hard constraint)
**Never leave the system without a running server.** If a test stops the Basalt server,
guarantee auto-restart (watchdog task BasaltWatchdog or restart.ps1) and verify the server is
back up (http://127.0.0.1:8080/health loaded=true) before finishing. The bench orchestrator
pattern (disable watchdog -> stop -> run -> restart -> verify -> re-enable watchdog) is the
model to follow for any server-stopping test.