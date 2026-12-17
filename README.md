<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="assets/basalt-lockup-dark.png"><img src="assets/basalt-lockup-light.png" alt="Basalt" width="420"></picture></p>

<h1 align="center">Basalt on two RTX 5080s</h1>

<p align="center">
A tuned fork of <a href="https://github.com/jesdga95/basalt">Basalt</a>, the local LLM inference engine,<br>
set up for one machine and one job: a private, always-on coding model for several agents at once.
</p>

<p align="center"><img src="docs/img/slots-console.png" alt="The console's Slots tab: each slot names its caller and task" width="820"></p>

## At a glance

| | |
| --- | --- |
| **Model** | Qwen4-35B-A3B abliterated, NVFP4 (35B mixture of experts, about 3B active per token) |
| **Hardware** | 2x RTX 5080 16 GB at a 250 W cap, Ryzen 9 7950X, 64 GB DDR5 |
| **Serves** | 6 concurrent requests, 147,456 tokens of context each, OpenAI and Anthropic APIs on `127.0.0.1:8080` |
| **Speed** | about 90-110 tok/s decode on a code prompt, about 10-12k tok/s prefill on a 47K-token prompt |
| **Fork additions** | slot cards show who is calling and why, RAM-safe config, self-healing start/restart/watchdog scripts |
| **Start it** | double-click `start.bat` |

This page records what changed from stock Basalt, why, and the measurements behind each choice. The upstream README is
kept at [docs/upstream-readme.md](docs/upstream-readme.md); the upstream docs under `docs/` are unchanged.

## Contents

- [The machine](#the-machine)
- [Live configuration](#live-configuration)
- [How it was tuned](#how-it-was-tuned)
- [RAM budget](#ram-budget)
- [Dashboard changes](#dashboard-changes)
- [Running it unattended](#running-it-unattended)
- [Syncing with upstream](#syncing-with-upstream)
- [Everything changed from upstream](#everything-changed-from-upstream)
- [Reproducing the tests](#reproducing-the-tests)

## The machine

| Part | Spec |
| --- | --- |
| GPUs | 2x NVIDIA GeForce RTX 5080, 16 GB each, **capped at 250 W** (`nvidia-smi -pl 250`) |
| CPU / RAM | Ryzen 9 7950X (16C/32T), 64 GB DDR5-4800 |
| PCIe | Gen4 x8 per card |
| Software | Windows 11, CUDA 13.5, Visual Studio 2022 Build Tools |
| Model | `Qwen4-35B-A3B-abliterated-NVFP4.basalt` (a Basalt-format pack of the abliterated Qwen4 build) |

A 35B mixture-of-experts model does not fit in 32 GB of VRAM at useful context, so Basalt keeps the hottest experts on the
two cards and the rest in page-locked system RAM. Most of the tuning is about how the 64 GB of RAM and the two cards share
that job without starving the rest of the machine.

## Live configuration

`basalt_config.json` is what `start.bat`, `restart.bat` and the watchdog launch:

```json
{
  "version": 2,
  "models": [{
    "alias": "qwen4-abliterated-nvfp4",
    "model": "C:/Users/jus/Documents/Models/Qwen4-35B-A3B-abliterated-NVFP4.basalt",
    "gpu": "0,1",
    "gpu-mode": "peer",
    "peer-reserve-mib": 2048,
    "ram-reserve-mib": 3000,
    "kv": "int8",
    "max-context": 147456,
    "checkpoint-pool-mib": 1024,
    "max-running": 6,
    "ple-io": "ram",
    "vision": "dynamic",
    "resident-budget-gib": 6
  }],
  "server": { "host": "127.0.0.1", "port": 8080 }
}
```

| Setting | Value | Why |
| --- | --- | --- |
| `gpu-mode` | `peer` | Both cards cooperate on every expert tier. Beat a layer split by +37% prefill at 16K and +15% at 128K (see [the earlier rounds](docs/benchmarks/dual-5080-qwen4-35b-a3b.md)). |
| `max-context` | 147,456 | Sized with 6 slots so the KV pool fits beside the experts. Down from 196,608 (4 slots) and 262,144 originally. |
| `max-running` | 6 | Six agents at once. More slots reserve more memory at start, so context and slots are tuned together. |
| `kv` | `int8` | Halves the KV cache against fp16; this is what makes six slots of long context fit. |
| `peer-reserve-mib` | 2048 | VRAM the peer card keeps free. Halving it to 1024 gave no reliable win ([results](#peer-reserve-mib-2048-vs-1024)), so the safer margin stays. |
| `ram-reserve-mib` | 3000 | The RAM guard: below this much free RAM the server refuses a request instead of letting Windows page. Was 4144; see [RAM budget](#ram-budget). |
| `resident-budget-gib` | 6 | Caps experts held in page-locked RAM. Was 10; lowering it freed about 4 GB. |
| `ple-io` | `ram` | Locks the n-gram table in RAM instead of 4 KiB SSD reads; faster rows for the price of RAM. |
| `checkpoint-pool-mib` | 1024 | Per-slot checkpoint pool. Was 4096; the RAM went to experts instead. |
| `vision` | `dynamic` | Vision weights load only when an image arrives. |
| `drafter`, `mtp-window` | unset | The pack's default drafter won the A/B below. Both overrides lost. |

`basalt_config_abliterated.json` is kept identical to the live file as a known-good copy.

## How it was tuned

Everything was measured on this machine with both cards at 250 W. Three rounds, oldest first.

### Round 1: layout and drafter (Dec 9-11)

`basalt-bench`, ABBA order, three repetitions, full tables and charts in
[docs/benchmarks/dual-5080-qwen4-35b-a3b.md](docs/benchmarks/dual-5080-qwen4-35b-a3b.md).

- **Peer vs split:** peer won by +37% (16K) and +15% (128K) on prefill; split led structured decode by about 6%. Peer kept.
- **DFlash 2 vs MTP drafter:** MTP won conversation by about 6% and prose by about 14%; structured text was a tie. That
  moved the config from `dflash2` to `mtp` on the Unbound model.
- **A/B'd to a wash and reverted to stock:** `ram-reserve-mib`, the adaptive-tier trio, `pool-workers` and grammar settings.

### Round 2: moved to the abliterated model, 6 slots, 147K context (Dec 17-18)

Switched the model, reduced context to 147,456 and raised slots to 6, then re-tested the knobs that mattered. This round used
a real HTTP workload instead of `basalt-bench`, so it measures what agents see end to end
([script](docs/benchmarks/ab-2026-12-18/abbench.py)):

- 3 short coding generations (512 tokens): decode tok/s and time to first token
- 2 cold 47K-token prompts (nonce-prefixed so the prefix cache cannot help): prefill tok/s and decode tok/s
- 4 simultaneous generations: aggregate tok/s

The server was restarted per variant and the whole run held a cross-process lock so no other benchmark was mid-trial.

#### Pass 1: one run per variant

| Variant | Short decode | 47K prefill | Long decode | 4x parallel (total) |
| --- | --- | --- | --- | --- |
| **Baseline** (pack default drafter) | **110.4** | 9,843 | 70.3 | 90.9 |
| `drafter: "mtp"` | 57.1 | 9,767 | 61.4 | 59.2 |
| `drafter: "mtp"` + `mtp-window: 0` | 76.0 | 9,507 | 52.5 | **92.1** |
| `mtp-window: 0` only | 63.4 | 8,931 | 100.4 | 64.6 |
| `peer-reserve-mib: 1024` | 74.0 | **12,054** | **125.1** | 76.3 |

(all tok/s, medians)

- **`drafter: "mtp"`: rejected.** About half the short-decode speed of the default and lower parallel throughput. The pack's
  default drafter (`dmtp`: MTP drafts the first token, a DFlash 2 block drafts the rest) is better on this model. This reverses
  the Round 1 result on the Unbound model, so do not assume the drafter choice transfers between packs.
- **`mtp-window: 0`: rejected.** Attending to the whole context instead of the last 32K cells does not speed anything up
  here and lost short decode in both runs.
- **`peer-reserve-mib` halved:** mixed, so it got a second pass.

#### peer-reserve-mib: 2048 vs 1024

ABBA order (1024, 2048, 2048, 1024), same workload, [raw results](docs/benchmarks/ab-2026-12-18/pass2-abba-results.jsonl):

| Metric | 2048 (kept) | 1024 | Read |
| --- | --- | --- | --- |
| Short decode | 93.6 | 78.3 | 2048 ahead |
| 47K prefill | 11,453 | 11,201 | tie |
| Long decode | 95.4 | 104.2 | 1024 ahead |
| 4x parallel | 74.5 | 86.2 | 1024 ahead |

Run-to-run spread is about 15%, which is the size of every gap, so there is no reliable winner. Halving the reserve frees
about 1 GiB on the peer card but leaves less room for graphs and scratch at 6 slots, so **2048 stays**. Revisit it if a
longer context is wanted and the start log says VRAM is the limit.

Caveats: n is 2-3 per cell, one machine, and decode speed with a drafter depends on how predictable the text is (code and
summaries differ), so absolute numbers move with the prompt.

### Round 3: what the server must leave alone

The server shares the box with builds and benchmark runners. During a parallel build, free RAM fell to 3 GB and Basalt's
RAM guard refused requests, which invalidated other benchmark trials. Two outcomes:

- RAM is budgeted explicitly, see [RAM budget](#ram-budget).
- Anything that stops or restarts the server takes `C:\ed-uat\model.lock` first (a directory plus a `pid` file), and builds
  run one at a time with `--parallel 4`. Restart windows and the config they ran with are appended to
  `research/local-only/basalt-restarts.log`.

## RAM budget

The 64 GB is the scarcest resource on this machine. At one point Basalt answered `RAM low: 2494 MiB free < 4144 MiB
guard: request stopped; other programs took 13968 MiB since the engine was ready`. The accounting at that moment:

| Holder | RAM |
| --- | --- |
| Basalt engine (experts 10 GB, model pages, n-gram table, slot buffers) | ~31 GB |
| WSL (`vmmemWSL`) | 4.8 GB |
| Chrome | 3.3 GB |
| Claude, ChatGPT and Hermes apps | ~3.9 GB |
| Python, Node, Defender, services | ~4 GB |
| Free | ~2 GB |

What was done about it:

- `resident-budget-gib` 10 -> 6: experts held in RAM dropped from 10.0 to 6.6 GiB, and free RAM after the restart was about 13 GB.
- `ram-reserve-mib` 4144 -> 3000: the guard still refuses before Windows starts paging, with 1 GB less slack.
- The rest is yours to manage: `wsl --shutdown` (or `memory=` in `.wslconfig`) frees 4.8 GB, a Chrome restart about 3 GB.
- Next steps if it recurs: `ple-io: "direct"` (frees the n-gram table's RAM, costs SSD reads) or `max-running: 4`.

## Dashboard changes

The console's **Slots** tab now says who is using each slot and what for:

```
Slot 1 · Idle · chat
from opencode · session sess-7f3a · "audit the moe router for overflow"
```

- Each slot card shows the calling app, its session id and the first line of the task. An idle slot keeps its last caller.
- The queue entries for waiting requests carry the same caller info.
- [serve/client_info.py](serve/client_info.py) names the app from a session header (opencode, Claude Code, Grok), else the
  `User-Agent` product, else the body's `user` / `metadata.user_id`. The session id and the newest user message (clipped) come
  from the request. All of it travels with the request through the service layer into the slot rows and the queue.
- The full line is in the tooltip when it is truncated. Translated in the six non-English console dictionaries
  (`slots.from`, `slots.session` keys).
- Tests: caller attribution in `serve/tests/test_concurrency.py` and `test_console_page.py`, plus
  `test_client_info.py`. The page-contract harness is now CRLF-tolerant, because a Windows checkout keeps `\r`.

Touched: `serve/handler.py`, `service_finish.py`, `service_raw.py`, `service_status.py`, `web/console-panes.js`,
`web/app.css`, `web/i18n-*.js`.

## Running it unattended

| File | Does |
| --- | --- |
| `start.bat` | Starts the server from `basalt_config.json` (the abliterated model) with the venv's CUDA runtime on `PATH`. Refuses to start if a benchmark is running or the server is already up. |
| `restart.bat` / `restart.ps1` | Stops the live server, waits for port 8080 and VRAM to free, starts it again. |
| `basalt-start.bat`, `basalt-stop.bat` | Idempotent start; kill the serve process tree. |
| `guard-start.ps1` | The "is it safe to start" check used by `start.bat`. |
| `basalt-watchdog.ps1` (+ hidden `.vbs`) | Scheduled task, every minute: if the server is down and no benchmark is active, restart it. |

## Syncing with upstream

This fork tracks `jesdga95/basalt` (remote `origin`) and publishes to `whos-json/basalt-dual5080` (remote `dual5080`).
On Dec 18 it was merged with upstream main (255 commits); the only conflicts were documentation tables and `.gitignore`,
resolved in favor of upstream. Windows build notes from that merge:

- Use CMake from the venv (`.venv\Scripts\cmake.exe`) if none is installed.
- The `release` preset passes `$env{CUDA_PATH}` through unexpanded in some shells. Configure explicitly:
  `cmake -S . -B build -G "Visual Studio 17 2022" -T "cuda=%CUDA_PATH%"`, then
  `cmake --build build --config Release --parallel 4`.
- Stop the server first: the link step cannot overwrite a running `bin\basalt.exe`.

## Everything changed from upstream

**Configuration**
- Dual-GPU peer layout, int8 KV, RAM-resident experts and n-gram table, vision loaded on demand
- Model: Qwen4-35B-A3B abliterated NVFP4; context 147,456; 6 slots; peer VRAM reserve 2048 MiB, RAM guard 3000 MiB, 6 GiB of experts in RAM
- Tuning history: 262,144 ctx -> 196,608 ctx / 4 slots -> 147,456 ctx / 6 slots; drafter `dflash2` -> `mtp` (Unbound, Dec 11) -> pack default (abliterated, Dec 18)

**Code**
- Slot cards show caller, session and task (above)
- Telemetry reports the real CPU model and RAM cache correctly on Windows

**Operations**
- Start / restart / stop / guard / watchdog scripts (above)
- Cross-process model lock and restart log shared with the benchmark runners

**Docs and evidence**
- [Dual-5080 benchmark write-up](docs/benchmarks/dual-5080-qwen4-35b-a3b.md) with raw bench JSON and charts
- [Dec 18 A/B](docs/benchmarks/ab-2026-12-18/) raw results, variant configs and scripts
- Repository README moved to `docs/upstream-readme.md`

## Reproducing the tests

```powershell
# the run takes C:\ed-uat\model.lock, restarts Basalt per variant, benchmarks, then restores the live config
powershell -NoProfile -File docs\benchmarks\ab-2026-12-18\abrun.ps1 -Variants "A-base,E-base-peer1024"
```

`abrun.ps1` and `abbench.py` are the exact scripts used; they expect the variant configs in a `variants\` folder beside them
(included) and a long prompt file `long.txt` (about 170 KB of the docs concatenated). Paths inside are this machine's; edit
them for yours. The first-round `basalt-bench` commands are in the
[benchmark write-up](docs/benchmarks/dual-5080-qwen4-35b-a3b.md#reproducing-the-numbers).

Questions about the engine itself: [upstream docs](docs/upstream-readme.md) and the [Basalt Discord](https://discord.gg/HMakYWw9G6).
