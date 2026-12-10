# Dual RTX 5080: Qwen4-35B-A3B at 256K context

This fork of [Basalt](https://github.com/jesdga95/basalt) serves Qwen4-35B-A3B (NVFP4) on two
RTX 5080 cards: 262,144 tokens of context, six concurrent slots, and the experts that do not
fit in VRAM held in system RAM. This page records the hardware, the shipped configuration, the
benchmark rounds that picked it, and what the machine serves in daily use.

![The Basalt web UI while serving](../img/webui-dashboard.png)

## Hardware

| Part | What this machine has |
| --- | --- |
| CPU | AMD Ryzen 9 7950X, 16 cores / 32 threads |
| RAM | 2 x 32 GB Crucial DDR5-4800 (64 GB) |
| GPU | 2 x NVIDIA GeForce RTX 5080 16 GB, capped at 250 W each (max 360 W) |
| PCIe | Gen4 x8 per card, as installed |
| Driver / CUDA | 621.24, CUDA 13.5 (toolkit 13.0.88) |
| Engine | Basalt v0.7.2, commit c696074aa |
| Model | Qwen4-35B-A3B NVFP4, `models/nvfp4/Qwen4-35B-A3B-NVFP4.basalt` |

The 250 W cap is a deliberate power limit set with `nvidia-smi -pl 250`, not the cards' rating.
Every number on this page was taken with both cards pinned at 250 W.

## Shipped configuration

`basalt_config.json`:

```json
{
  "version": 2,
  "engine": { "ram-reserve-mib": 8192 },
  "models": [{
    "model": "models/nvfp4/Qwen4-35B-A3B-NVFP4.basalt",
    "gpu": "1,0",
    "gpu-mode": "peer",
    "peer-reserve-mib": 2048,
    "kv": "int8",
    "max-context": 262144,
    "checkpoint-pool-mib": 1024,
    "max-running": 6,
    "ple-io": "ram",
    "vision": "dynamic"
  }],
  "server": { "host": "127.0.0.1", "port": 8080 }
}
```

What the knobs do here:

- `gpu-mode: peer` both cards cooperate on every expert tier instead of each owning a slice of
  the model.
- `ple-io: ram` locks the n-gram (PLE) table in RAM instead of reading it from the SSD.
- The experts that do not fit the main card's VRAM stay in a resident RAM complement (on by
  default once an expert profile is present), with a VRAM tier on the peer card; that is where
  the 64 GB of DDR5 earns its keep.
- `kv: int8` halves the KV cache against fp16, which is what makes 256K context fit six slots.
- `max-context: 262144` the full 256K window.
- `max-running: 6` six concurrent requests, the number the confirmation round was run at.
- `ram-reserve-mib: 8192` leaves 8 GiB of system RAM for the OS and the desktop.
- `peer-reserve-mib: 2048` and `checkpoint-pool-mib: 1024` keep a small margin on each card and
  a checkpoint pool for the server.

## Choosing the configuration

Three candidates went into the tuning:

| id | layout | drafting |
| --- | --- | --- |
| T0 | peer | MTP, the engine default |
| T1 | peer | DFlash 2 (`--drafter dflash2`) |
| T2 | split | MTP |

### Method

- `basalt-bench`, engine v0.7.2 (c696074aa), both cards at 250 W, trials run serially because
  the GPUs are shared and parallel trials would invalidate the numbers.
- Fixtures: prefill at 16,384 and 131,072 prompt tokens (engine tok/s), and decode on three
  fixtures: conversational, structured and prose.
- Screening round: 8 slots, one run per config.
- Confirmation round: 6 slots, the shipped slot count, 3 reps per trial (`-r 3`) in ABBA order
  so linear drift (thermal, power) cancels between the two candidates.

### Screening (8 slots, one run each)

| config | prefill 16K | prefill 128K | conv | struct | prose |
| --- | --- | --- | --- | --- | --- |
| T0 peer + MTP | 10,892 | 16,093 | 289.4 | 555.9 | 245.9 |
| T1 peer + DFlash 2 | 10,942 | 16,264 | 224.6 | 573.3 | 221.0 |
| T2 split + MTP | 8,115 | 14,432 | 295.1 | 593.7 | 229.9 |

![Screening round](img/screening.png)

T1 was dropped here. DFlash 2 drafts well on structured text but its conversational and prose
decode (224.6 / 221.0) sits far below T0's (289.4 / 245.9), and a draft method that loses that
much real-world decode is not a config. T2 stayed in as the runner-up because its decode looked
best; the prefill loss was the open question for the confirmation round.

### Confirmation (6 slots, ABBA, 3 reps)

Run order, per-trial 3-rep means:

| test | C1 T0 | C2 T2 | C3 T2 | C4 T0 |
| --- | --- | --- | --- | --- |
| prefill 16K | 10,777 | 7,917 | 7,686 | 10,611 |
| prefill 128K | 16,541 | 14,549 | 14,247 | 16,497 |
| conv | 276.4 | 289.5 | 280.8 | 262.7 |
| struct | 540.9 | 584.6 | 564.7 | 535.4 |
| prose | 234.6 | 226.0 | 213.5 | 235.4 |

Pooled per config (n = 6, sample stddev, ddof=1):

| test | T0 peer | T2 split | T0 vs T2 |
| --- | --- | --- | --- |
| prefill 16K | 10,694 +/- 120 | 7,802 +/- 127 | +37.1% |
| prefill 128K | 16,519 +/- 526 | 14,398 +/- 272 | +14.7% |
| conv | 269.6 +/- 9.1 | 285.1 +/- 5.6 | -5.5% |
| struct | 538.1 +/- 3.1 | 574.7 +/- 13.2 | -6.4% |
| prose | 235.0 +/- 5.7 | 219.8 +/- 7.3 | +6.9% |

![Prefill confirmation](img/prefill-confirm.png)

![Decode confirmation](img/decode-confirm.png)

![ABBA drift check](img/abba-drift.png)

The drift chart is the ABBA check: C1 and C4 (peer) sit together and C2 and C3 (split) sit
together in run order, so nothing in the gap is thermal drift over the session.

### Verdict

T0, peer with MTP, the shipped config, wins:

- Prefill is the headline: +37.1% at 16K and +14.7% at 128K. On a machine whose real workload is
  long cached conversations, prefill speed is what a user feels when a reply starts.
- Decode is mixed and small: T2 leads conversational (+5.7%) and structured (+6.8%) but trails
  prose (-6.5%). Structured is the one decisive decode gap (36.6 tok/s against a 3.1 tok/s
  stddev); conversational and prose sit within a few stddevs of each other.
- A 5 to 7% decode edge does not pay for losing 15 to 37% of prefill.

So T0 ships and T2 stays documented as the runner-up if a workload ever turns decode-heavy.

### Caveats

- One machine, two rounds, no second hardware to replicate on.
- Screening is n = 1 per config; confirmation pools n = 6 per config (2 trials x 3 reps).
- Expert placement is pinned identical in every trial: same model, same tier layout, only the
  gpu-mode and the drafter differ.
- Numbers are cold first runs of the real engine at the placement real users get, at the 250 W
  power limit stated above.

## What it serves like

![The hardware tab: two RTX 5080s, the 7950X and the RAM tier](../img/webui-hardware.png)

- Expert placement at capture time: 87.9% of expert slots resident in VRAM, 9.7% on the peer
  path, 2.4% in system RAM; the hardware tab counts 8,208 of 10,240 experts held in VRAM.
- The dashboard shows 308.4 tok/s decode on the last request and a 42,770-token prompt read at
  2,245 tok/s with a 99% prefix-cache hit; during real use the same dashboard has shown
  217,680-token prompts served from cache in under a second.
- Sustained decode with six slots lands in the 270 to 310 tok/s band; 49.4 h uptime and 1,145
  requests (33.1M prompt tokens) at capture time.
- Both cards sit at their 250 W limit under load, 56 C, no throttling reported.

## Keeping the server up

The server is meant to run unattended:

- `start.bat` / `start.ps1` launch it with the CUDA 13 runtime DLLs from the venv on PATH and
  refuse to start a second server while one is live.
- `restart.bat` / `restart.ps1` stop the live server and start a fresh one.
- `basalt-watchdog.ps1` is a scheduled task (`BasaltWatchdog`) that notices a dead server and
  runs the guard again; the whole chain was tested end to end, so a crash or a reboot brings the
  server back without a hand.

## Reproducing the numbers

Screening round, per config (add `--drafter dflash2` for T1):

```sh
bin/basalt-bench.exe --model models/nvfp4/Qwen4-35B-A3B-NVFP4.basalt --gpu 1,0 \
  --max-context 262144 --kv int8 --ple-io ram --peer-reserve-mib 2048 \
  --ram-reserve-mib 8192 --checkpoint-pool-mib 1024 --max-running 8 \
  --gpu-mode peer -p 16384,131072 -t conv,struct,prose --seed 1 -o json
```

Confirmation round, ABBA order T0, T2, T2, T0:

```sh
bin/basalt-bench.exe --model models/nvfp4/Qwen4-35B-A3B-NVFP4.basalt --gpu 1,0 \
  --max-context 262144 --kv int8 --ple-io ram --peer-reserve-mib 2048 \
  --ram-reserve-mib 8192 --checkpoint-pool-mib 1024 --max-running 6 \
  --gpu-mode peer -p 16384,131072 -t conv,struct,prose --seed 1 -o json -r 3
```

The raw bench JSON for all seven trials is under [raw/](raw/), sanitized the way the project
prefers: local paths replaced with `<repo>` and `<tmp>`. Each file carries its engine args,
commit, power limit, driver and per-GPU readings, so the tables above can be recomputed from
the raw data with no trust in this page.