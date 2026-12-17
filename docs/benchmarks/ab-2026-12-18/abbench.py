"""Fixed A/B workload against a running Basalt server. Prints one JSON line of medians.
usage: python abbench.py <label> <long_ctx_file> [out.jsonl]"""
import json, sys, time, uuid, statistics, threading, urllib.request

URL = "http://127.0.0.1:8080/v1/chat/completions"
CODE_Q = ("Write a complete Python module implementing an LRU cache with TTL expiry, thread safety, "
          "type hints, docstrings, and a unittest suite covering eviction, expiry and concurrency.")


def run(messages, max_tokens):
    body = json.dumps({"model": "basalt", "messages": messages, "max_tokens": max_tokens, "temperature": 0,
                       "stream": True, "stream_options": {"include_usage": True}}).encode()
    req = urllib.request.Request(URL, body, {"Content-Type": "application/json"})
    t0 = time.time(); first = None; chunks = 0; usage = None
    with urllib.request.urlopen(req, timeout=1800) as r:
        for line in r:
            line = line.strip()
            if not line.startswith(b"data:") or line == b"data: [DONE]":
                continue
            d = json.loads(line[5:])
            if d.get("usage"):
                usage = d["usage"]
            for c in d.get("choices") or []:
                delta = c.get("delta") or {}
                if delta.get("content") or delta.get("reasoning_content"):
                    chunks += 1
                    first = first or time.time()
    end = time.time()
    n = (usage or {}).get("completion_tokens") or chunks
    p = (usage or {}).get("prompt_tokens")
    first = first or end
    return {"ttft": first - t0, "decode_tps": (n - 1) / max(end - first, 1e-6), "n": n, "prompt": p,
            "prefill_tps": p / (first - t0) if p else None}


def med(xs, k):
    v = [x[k] for x in xs if x.get(k)]
    return round(statistics.median(v), 2) if v else None


def main():
    label, long_file = sys.argv[1], sys.argv[2]
    long_text = open(long_file, encoding="utf-8").read()
    run([{"role": "user", "content": "hi"}], 16)   # warm-up
    short = [run([{"role": "user", "content": CODE_Q}], 512) for _ in range(3)]
    # a fresh nonce first so each long run prefills from scratch, not from the prefix cache
    long_ = [run([{"role": "user", "content": f"[{uuid.uuid4()}]\n{long_text}\n\nSummarise the design of the "
                   "configuration system above and list every setting that affects VRAM."}], 400) for _ in range(2)]
    par = []
    for _ in range(2):
        res = [None] * 4; t0 = time.time()
        ts = [threading.Thread(target=lambda i=i: res.__setitem__(i, run([{"role": "user", "content": f"{CODE_Q} Variant {i}."}], 512)))
              for i in range(4)]
        [t.start() for t in ts]; [t.join() for t in ts]
        par.append({"agg_tps": sum(r["n"] for r in res) / (time.time() - t0)})
    out = {"label": label, "short_decode_tps": med(short, "decode_tps"), "short_ttft": med(short, "ttft"),
           "long_prompt_tokens": long_[0]["prompt"], "long_prefill_tps": med(long_, "prefill_tps"),
           "long_decode_tps": med(long_, "decode_tps"), "par4_agg_tps": med(par, "agg_tps")}
    print(json.dumps(out))
    if len(sys.argv) > 3:
        with open(sys.argv[3], "a") as f:
            f.write(json.dumps(out) + "\n")


if __name__ == "__main__":
    main()
