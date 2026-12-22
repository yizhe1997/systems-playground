# Hindsight server build 02

> **Live since 2026-12-13.** Hindsight runs on this build. Since 2026-12-23 it reaches the model through the LiteLLM hub instead of directly ([Through LiteLLM](#through-litellm)). What is left of the switch-over (the LiteLLM tools and a reboot check) is listed under [Switching Hindsight over](#switching-hindsight-over).

Build 02 replaces build 01's three models (Qwen 3.6 with its experts in RAM, Gemma 4, and the hs-decide decision model) with **one model on one llama.cpp server**:

- **Qwen4-35B-A3B at Q4_K_M, entirely in the VRAM of both RTX 3060s.**
- **Its n-gram table at BF16, in system RAM** (128 GB for this build).
- **An MTP draft head on GPU1**, which roughly doubles generation speed without changing the output.

hs-decide is left out for now. It comes back on a third GPU once that card is in the rig. The hardware, driver, firewall and the rest of [build 00](hindsight-server-build-00.md) are unchanged unless this page says otherwise.

The first half of this page is the setup as it stands. The second half, [How it got here](#how-it-got-here), is the test record that led to it.

## Contents

- [What changed](#what-changed)
- [The setup](#the-setup)
- [Results](#results)
- [Why this layout](#why-this-layout)
- [How it got here](#how-it-got-here)
- [Switching Hindsight over](#switching-hindsight-over)
- [Through LiteLLM](#through-litellm)
- [Rolling back to build 01](#rolling-back-to-build-01)
- [Next](#next)

![Hindsight server build 02](hindsight-server-build-02.svg)

The diagram's source is [hindsight-server-build-02.architecture.json](hindsight-server-build-02.architecture.json). To re-render it, run Archify's `deliver architecture` command on that file, then use the viewer's Export → SVG. Its labels follow build 01's: each arrow names the operations it carries.

## What changed

| | Build 01 | Build 02 |
|---|---|---|
| Models | Qwen 3.6-35B-A3B (retain, reflect), Gemma 4-26B-A4B (consolidation), hs-decide-1-flash (decisions) | **Qwen4-35B-A3B Q4_K_M for everything**, no decision model |
| Where the main model lives | Qwen: experts in RAM (`--n-cpu-moe 40`). Gemma: split over both GPUs | **All of it in VRAM**, split by layer over GPU0 and GPU1 |
| RAM use | Qwen's experts, about 20 GiB | The BF16 n-gram table (41 GB), kept resident, plus up to 32 GiB of prompt cache |
| Speculative decoding | none | MTP head, Q4_0, on GPU1 |
| Engine | llama.cpp build 12840, three systemd services on ports 8001–8003 | llama.cpp build 12992 (`~/llama.cpp-qwen4`), one server on port 8001 |
| Context | Qwen 32k, 1 slot. Gemma 16k | 64k shared by 2 slots (32k each) |
| Prompt reading | about 280 tokens/s | **1,762 tokens/s** on a 9.5k-token prompt |
| Generation | 32.5 tokens/s | **112.3 tokens/s** |
| Official eval, all operations | not run | **91.1** (first layout, 2 passes). The final layout scores the same within noise |

## The setup

### Files

All on the AI server, checked against the sha256 that Hugging Face lists:

| File | From | Size | Goes to |
|---|---|---|---|
| `~/models/qwen4-35b-a3b/Qwen4-35B-A3B-Q4_K_M-0000{1,2,3}-of-00003.gguf` | `ggml-org/Qwen4-35B-A3B-GGUF` | 31 GB | VRAM, except its own n-gram table, which `--ple` replaces |
| `~/models/qwen4-unsloth/engram/Qwen4-35B-A3B-engram-BF16.gguf_file` | `unsloth/Qwen4-35B-A3B-GGUF` | 40.96 GB | RAM |
| `~/models/qwen4-35b-a3b/mtp/mtp-Qwen4-35B-A3B-Q4_0.gguf` | `ggml-org/Qwen4-35B-A3B-GGUF` (uploaded Dec 7) | 1.09 GB | GPU1 |

What is inside the main file, inspected with `gguf-py`:

| Part | Type | Size |
|---|---|---|
| Routed experts (`*_exps`) | Q4_K | 16.88 GiB |
| Attention, shared expert, norms, embeddings | Q8_0 / BF16 / F32 | 3.02 GiB |
| N-gram table (PLE: 3-grams, 8 heads, about 10M rows per head, read at layer 1) | IQ4_NL | 10.73 GiB, not used: replaced by the BF16 file |
| MTP head | — | not in this file, hence the separate download |

### Running it

It runs as the systemd service `hindsight-qwen4` (see [Switching Hindsight over](#switching-hindsight-over)). During testing it ran from `~/build02/run-qwen4-llamacpp-mtp-q4.sh` with the same flags:

```bash
exec /home/<user>/llama.cpp-qwen4/build/bin/llama-server \
  -m /home/<user>/models/qwen4-35b-a3b/Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf \
  --alias qwen4-35b-a3b \
  --host 0.0.0.0 --port 8001 --api-key-file /home/<user>/.config/hindsight/qwen.key \
  -ngl 99 -sm layer --fit on -fitt 512 -ts 21,19 \
  -c 65536 -np 2 \
  -lzm off --cache-ram 32768 \
  --ple /home/<user>/models/qwen4-unsloth/engram/Qwen4-35B-A3B-engram-BF16.gguf_file \
  -md /home/<user>/models/qwen4-35b-a3b/mtp/mtp-Qwen4-35B-A3B-Q4_0.gguf \
  --spec-type draft-mtp --spec-draft-n-max 2 -devd CUDA1 \
  -t 20 --metrics
```

| Flag | Why |
|---|---|
| `-ngl 99 -sm layer` | Every layer on a GPU, split by whole layers over both cards. No P2P is needed. |
| `-ts 21,19` | One more layer on GPU0 than the default split, which leaves room for the MTP head on GPU1. Without it the head misses fitting by 32 MiB. |
| `-c 65536 -np 2` | Two requests at once (Hindsight's `LLM_MAX_CONCURRENT=2`), 32k context each. The largest input build 01 saw was 8,269 tokens, plus up to 16k of output. |
| `-lzm off` | Keep the n-gram table resident in RAM. The default, `auto`, reads tensors over 4 GiB from disk on demand. |
| `--cache-ram 32768` | Up to 32 GiB of prompt cache in RAM. The default is 8 GiB. |
| `--ple <file>` | Load the BF16 n-gram table in place of the model's own IQ4_NL one. |
| `-md … --spec-type draft-mtp --spec-draft-n-max 2 -devd CUDA1` | The MTP head drafts up to 2 tokens ahead and runs on GPU1. |
| `--alias qwen4-35b-a3b` | The model name Hindsight and the eval send. |
| port 8001, `qwen.key` | The same port and key as build 01's Qwen. |

### Memory budget

Measured after loading:

| | GPU0 | GPU1 |
|---|---|---|
| Used | 11,817 MiB | 11,465 MiB |
| Free, of 12,288 | about 470 MiB | about 820 MiB |

**System RAM.** Plan on about 75 to 80 GB of the 123 GiB for the server. Two flags set most of it:

| What | Where the number comes from | RAM |
|---|---|---|
| N-gram table (BF16) | `--ple`: the whole file is held in RAM, so it takes the file's size | about 41 GB, fixed |
| Prompt cache | `--cache-ram 32768`, a ceiling in MiB. It starts small and grows as new prompts arrive | up to 32 GiB |
| Everything else in llama-server | working buffers; not a setting | a few GB |

That leaves about 40 GB for everything else on the box. `--cache-ram` is the only number here that is a choice: lower it, and restart the service, to free RAM. The table has to stay. If it falls out of RAM, the model reads it from disk and slows down.

`free -h` shows the table under `buff/cache`, not `used`, because llama-server maps the file rather than copying it. To see what the server actually holds:

```bash
grep -E "VmRSS|RssAnon|RssFile" /proc/$(systemctl show -p MainPID --value hindsight-qwen4)/status
```

`RssFile` is the table and `RssAnon` is the server's own memory, mostly the prompt cache. On 2026-12-13, two hours in, those were 40.5 GB and 25.3 GB, with 94 GiB still `available`.

## Results

**Speed** (`~/build02/speedtest.py`: a made-up 9.5k-token meeting log, then the same prompt again with a different last line):

| | Prompt reading | Generation | Wall time, first / repeat |
|---|---|---|---|
| Build 01 Qwen | about 280 tokens/s | 32.5 tokens/s | — |
| Build 02, first layout (IQ4_NL table, no MTP) | 2,254 tokens/s | 62.7 tokens/s | 14.0 s / 5.2 s |
| **Build 02, final** | **1,762 tokens/s** | **112.3 tokens/s** | **10.8 s / 3.1 s** |

**Quality**, the official Hindsight eval (method under [The eval](#the-eval)). Each figure is cases passed of cases run. The all-operations figure is the mean of the four rates.

| Run | Passes | Retain | Consolidation | Reflect | Refresh pages | All-ops | Time per pass |
|---|---|---|---|---|---|---|---|
| First layout, thinking off | 2 | 83/84 | 46/50 | 31/34 | 33/40 | **91.1** | 1 h 31 min |
| + BF16 table | 1 | 42/42 | 24/25 | 15/17 | 14/20 | 88.6 | 1 h 20 min |
| + BF16 table + MTP (final) | 1 | 42/42 | 22/25 | 15/17 | 15/20 | 87.8 | **1 h 09 min** |
| Final, reasoning effort `low` | 1 | 40/42 | 23/25 | 15/17 | 18/20 | **91.4** | 1 h 52 min |
| Final, reasoning effort `high` | 1 | 41/42 | 20/25 | 16/17 | 17/20 | 89.2 | 2 h 13 min |
| Strata Ultra + Q8_0 table | 1 | 41/42 | 23/25 | 15/17 | 15/20 | 88.2 | 2 h 10 min |
| Leaderboard: Qwen4 alone (OpenRouter, full precision) | | 96.4 | 82.0 | 91.2 | 77.5 | 86.8 | |
| Leaderboard: Qwen4 + hs-decide-1-flash (#2) | | 96.4 | 92.0 | 91.2 | 82.5 | 90.5 | |

How to read it:

- **The single passes are all within noise of each other.** By total, the first layout's two passes scored 95 and 98 of 104. The single passes scored 94 to 95.
- **A one-pass all-ops figure isn't comparable with the two-pass 91.1.** Refresh pages has only 20 cases a pass, so one case moves the figure by more than a point.
- **The local Q4 build, with no decision model, scored above both leaderboard Qwen4 entries.** A two-pass run has some noise, so treat that as "at least as good", not "better".

## Why this layout

- **One model, fully in VRAM.** Qwen4-35B-A3B is a mixture-of-experts model with 35B parameters in total but only about 3B active per token. Build 00 showed that keeping the experts in RAM cuts prompt reading by about 8×, because reading a prompt is limited by compute and has to stream the experts over PCIe. At Q4 the main weights are 19.9 GiB, which fits on two 12 GB cards with room for the KV cache.
- **What the RAM is for.** Qwen4 has a 20B-parameter n-gram embedding table, an Engram-style lookup (`per_layer_token_embd`, "PLE"). Each token reads only a few rows of it, so it works well from RAM and never needs VRAM. That is why the table can be BF16, the highest precision, at no cost in speed or VRAM. The rest of the RAM goes to llama.cpp's prompt cache. Every Hindsight retain and consolidation call starts with the same long instruction prompt, so a cached prefix saves reading it again.
- **Why Q4 and not a 3-bit quant.** A 3-bit file would have left room for hs-decide on GPU1. The owner chose to fill the VRAM with the higher-quality Q4 now and run hs-decide on a separate third GPU later.
- **Why MTP, and why on GPU1.** MTP's drafts are checked by the main model, so the output is the same as without it, only faster. The head reads every prompt token too, so it must be on a GPU, and making room for it by moving experts to the CPU costs more prompt speed than MTP gains. One layer moved with `-ts` was enough. See [MTP](#4-mtp).
- **Why llama.cpp.** It supports Qwen4 at this build, serves two requests at once from VRAM, and ran each eval pass about 40 minutes faster than Strata's one slot. Strata isn't ruled out: see [Strata](#2-strata).
- **Reasoning effort `low`, except consolidation.** Retain, reflect and refresh send `{"chat_template_kwargs":{"reasoning_effort":"low"}}`. Consolidation runs with thinking off, because with thinking on it sometimes thought for thousands of tokens or looped; see [Reasoning effort](#5-reasoning-effort).

## How it got here

All tests ran on 2026-12-12 and 2026-12-13, in this order.

### 1. First layout: Q4_K_M with its own table

The main file alone, with its built-in IQ4_NL n-gram table and no MTP. It is the setup in the first rows of the speed and quality tables above. The script is kept as `~/build02/run-qwen4-llamacpp.sh`: the final command without `-ts`, `--ple` and the MTP flags.

- Memory after loading: 11,501 MiB used on GPU0 and 11,037 MiB on GPU1. About 117 GiB of RAM stayed available.
- A JSON-schema extraction request with thinking off returned clean, valid JSON with no reasoning text.
- Speed and the two-pass eval are in [Results](#results). Each pass took about 1 h 31 min (95/104, then 98/104).

### The eval

The quality check uses Hindsight's own eval suite, the same one the [public model leaderboard](https://benchmarks.hindsight.ai/leaderboards/all-operations) is built from: [hindsightai/hindsight-benchmarks](https://github.com/hindsightai/hindsight-benchmarks), `hindsight-evals`.

**How it works.** It checks out the Hindsight commit the leaderboard used (`7b46a07c`) and starts its own throwaway Hindsight server and pg0 database for the run. The live server is never touched. Each pass runs 104 cases: retain 42, consolidation 25, reflect 17, refresh pages 20. The leaderboard uses two passes. Later tests here ran one to save time.

The grader is `gemini-3.1-flash-lite`, never the model under test. Each operation's score is cases passed divided by cases run, with errors counted as failures. Recall isn't part of the all-operations figure.

**Local setup on the AI box**, all under `~/build02`:

1. `uv` is installed in a venv at `~/venvs/uv`. The box's Python is 3.14, so `UV_PYTHON=3.12` pins the evals to a uv-managed 3.12.
2. The runner is cloned at `hindsight-benchmarks/` (commit `33dfb9a`). Its `uv.lock` points at a folder on a Hindsight developer's laptop, so `uv run hindsight-evals` fails to install. The run script calls the module directly instead (`python -m hindsight_benchmark.evals`), which needs only the standard library.
3. **`evals.json`**: an entry under `model_settings` sets how the model thinks. The runner deletes every `HINDSIGHT_EVAL_*` variable from the shell, so this file is the only place the setting can go. The model name is also mapped to its OpenRouter id, so costs are priced the same way as the leaderboard. The original is kept as `evals.json.orig`, and the thinking-off version as `evals.json.thinkoff`.

   ```json
   "qwen4-35b-a3b": {"LLM_EXTRA_BODY": "{\"chat_template_kwargs\": {\"enable_thinking\": false}}"}
   ```

4. **Grader through OpenRouter**: the suite's grader expects a Gemini API key, and there isn't one. A short block at the end of `src/hindsight_benchmark/evals_plugin.py` sends the same model (`google/gemini-3.1-flash-lite`), the same system prompt and the same temperatures through OpenRouter, with retries on 429 and 5xx errors. It switches on only when `OPENROUTER_API_KEY` is set and `GEMINI_API_KEY` isn't. The original is kept as `evals_plugin.py.orig`.
5. `run-evals.sh` sets `INTERNAL_BASE_URL=http://127.0.0.1:8001`, `INTERNAL_API_KEY` from `qwen.key`, and the OpenRouter key, then runs:

   ```bash
   ./run-evals.sh --operations retain --repeats 1   # smoke test, about 7 minutes
   ./run-evals.sh --repeats 1                       # one pass of all 4 operations
   ./run-evals.sh                                   # full run: 2 passes
   ```

   Results go to `hindsight-benchmarks/results/leaderboard/evals/internal-qwen4-35b-a3b.json`. The first layout's two-pass result is also saved as `~/build02/result-llamacpp-q4km-thinkoff.json`. Every model call's prompt and reply is saved under `.hindsight/runs/<run>/traces/`.

The cost each run reports is Qwen4's token use priced at OpenRouter rates, not real spend. The real spend is the grader calls on the OpenRouter key.

**Cases that failed at least once** in the first layout's two passes:

- **Retain:** `temporal/relative-dates-resolved`.
- **Consolidation:** `update/employer-supersedes`, `update/cascade-to-group`, `recency/recency-is-when-stated`, `repetition/repetitive-service-catalogue`.
- **Reflect:** `source_authority/sp-approvals`, `aggregation/sp-friday-deploy`.
- **Refresh pages:** `aggregation/du-incident-table` (both passes), `stability/du-rerecorded-history` (both passes), `consistency/pump-maintenance-en`, `consistency/pump-maintenance-zh`.

The later runs failed mostly the same cases.

### 2. Strata

A first look at [Strata](https://huggingface.co/strata-engine/Qwen4-35B-A3B-Strata) as the engine. It is **not a final verdict**: the run was stopped after one pass.

**Setup.**

- Strata 0.2.30, control 0.1.79, q4_lite engine 0.1.79 (cuda13). It installs into the user's home folders, with no sudo and no CUDA toolkit needed. The binary is `~/.local/bin/strata`, which isn't on `PATH`.
- The files are in `~/models/qwen4-strata/`: `Qwen4-35B-A3B-Ultra.strata` (experts 23.3 GiB), `Qwen4-35B-A3B-PLE-Q8_0.gguf` (the n-gram table) and `Qwen4-35B-A3B-MTP.strata`. Strata offers the table in Q4 or Q8_0 only; there is no BF16 option.
- With `--model-path`, Strata doesn't download the tokenizer. The four files (`tokenizer.json`, `tokenizer_config.json`, `chat_template.jinja`, `generation_config.json`) go in a `tokenizer/` folder beside the model. They come from the same Hugging Face repo, and were checked against the hashes in Strata's catalog.

```bash
export PATH=$HOME/.local/bin:$PATH
QWEN_KEY=$(cat ~/.config/hindsight/qwen.key) strata launch \
  --model-path ~/models/qwen4-strata/Qwen4-35B-A3B-Ultra.strata --model ultra --family qwen4-35b-a3b \
  --ple q8 --effort off --vision off --context 64k --gpu 0,1 \
  --access lan --port 8001 --api-key-env QWEN_KEY --no-tui --yes
strata launch --stop   # to stop it
```

**How it ran.**

- Ultra's experts are larger than the two cards' free VRAM. Strata keeps the most-used 54% of them in VRAM, split by layer over both GPUs, and reads the rest from RAM through the page cache.
- It serves **one request at a time**: its slot formula gives Ultra one slot on 12 GB cards, and the Balanced build too. MTP drafting is used only while a single request is active.
- Structured output worked: a strict JSON-schema request returned valid JSON with no reasoning text.

**Eval, thinking off:** pass 1 scored 94/104 (see [Results](#results)), against llama.cpp's 95/104 on its pass 1. One pass is too noisy to separate them on quality. Its failures were mostly the same cases llama.cpp failed; the one new failure was refresh pages `aggregation/du-enterprise-plan`. Each pass took about 40 minutes longer than llama.cpp's. Pass 2 had reached 37 passed and 1 failed when it was stopped. The pass 1 results are in `.hindsight/runs/internal-qwen4-35b-a3b-20261213T032452Z/junit-0.xml`.

### 3. BF16 n-gram table

- `--ple <file>` loads it. llama.cpp's loader replaces the model's own IQ4_NL table with a file that holds only the table, and refuses to start on a duplicate. The table stays in RAM, so VRAM use doesn't change.
- Speed didn't change either: 2,081 tok/s prompt, 62.6 tok/s generation.
- One eval pass scored **95/104, the same as the first layout's pass 1**, in 1 h 20 min. The table costs only RAM, so it stays.
- The script is kept as `~/build02/run-qwen4-llamacpp-bf16.sh`.

### 4. MTP

**MTP** (multi-token prediction) is a small extra layer that drafts the next 2–3 tokens. The main model checks the drafts in one pass and throws away any wrong ones, so the output is the same as without it; only the speed changes. It needs `-md <mtp file> --spec-type draft-mtp --spec-draft-n-max 2`. Two MTP files were tried: unsloth's Q8_0 (2.0 GB, in `~/models/qwen4-unsloth/MTP/`) and ggml-org's Q4_0 (1.09 GB).

Finding a placement, with the speed test and the BF16 table:

| Setup | Prompt | Generation | Wall time | Draft tokens accepted |
|---|---|---|---|---|
| No MTP | 2,081 tok/s | 62.6 tok/s | 14.2 s / 5.2 s | — |
| Q8_0 MTP on GPU1 | — | — | out of VRAM (needs 1,388 MiB) | — |
| Q8_0 MTP on the CPU (`-devd none`) | 739 tok/s | 53.4 tok/s | 24.2 s / 6.7 s | 99.8% |
| 4 layers' experts on the CPU (`--n-cpu-moe 4`), no MTP | 1,151 tok/s | 56.7 tok/s | 18.9 s / 5.9 s | — |
| Q8_0 MTP on GPU0, `--n-cpu-moe 4` | 1,021 tok/s | 91.8 tok/s | 15.9 s / 4.0 s | 99% |
| Q4_0 MTP on GPU0, `--n-cpu-moe 2` | 1,177 tok/s | 103.6 tok/s | 13.9 s / 3.5 s | 99% |
| **Q4_0 MTP on GPU1, `-ts 21,19`, every expert on a GPU** | **1,762 tok/s** | **112.3 tok/s** | **10.8 s / 3.1 s** | 98–99% |

- **The MTP layer must be on a GPU.** It reads every prompt token too, so on the CPU it slows prompt reading to about a third.
- **Putting any experts on the CPU costs prompt speed, not MTP.** Moving 4 layers' experts there halved prompt reading even without MTP.
- **The fix is to make room on a GPU without moving experts.** The Q4_0 head missed fitting on GPU1 by only 32 MiB with the default split. `-ts 21,19` moves one layer to GPU0, and then it fits.
- **Result:** generation is 79% faster and prompt reading 15% slower; overall, the first request was 24% faster.

**On the real workload** (one eval pass):

- The pass took **1 h 09 min, against 1 h 20 min without MTP**, so it was 13% faster. The eval's own grader calls are part of that time, so the model's share sped up by more.
- 87.2% of draft tokens were accepted, averaged over 540 requests. That is lower than the speed test's 98–99%, as expected for long JSON output, and still well worth it.
- It scored **94/104**. MTP can't change what the model outputs, so the one-case difference from the BF16 run is run-to-run noise.

### 5. Reasoning effort

Qwen4's chat template has four effort levels: `off`, `low`, `high` and `xhigh`. llama.cpp passes `chat_template_kwargs` through to it, and returns the thinking in a separate `reasoning_content` field, so Hindsight sees only the answer. The eval sets it in `evals.json`:

```json
"qwen4-35b-a3b": {"LLM_EXTRA_BODY": "{\"chat_template_kwargs\": {\"reasoning_effort\": \"low\"}}"}
```

One pass on the final layout, run 2026-12-13: 96/104 (all-ops 91.4) in 1 h 52 min, against 94/104 (87.8) in 1 h 09 min with thinking off. Refresh pages gained 3 cases and consolidation 1; retain lost 2. The net gain is 2 cases on one pass, close to the run-to-run noise, and the pass took 62% longer.

Failed: retain `coreference-roles`, `in-text-correction`; consolidation `cascade-to-group`, `assistant-daily-chats`; reflect `sp-approvals`, `sp-friday-deploy`; refresh pages `du-rerecorded-history-0`, `du-incident-table-0`.

**Chosen: `low`** (2026-12-13) for retain, reflect and refresh. The quality gain is worth the extra time, since retain and refresh run in the background.

**Consolidation went back to thinking off** the same day, after it ran live. In about 90 calls on `low`, the answer was always short (300 to 500 tokens), but some calls thought for 5,000 to 11,000 tokens first, and three never finished thinking: two filled the 32k slot (about 24,000 tokens, 5.5 minutes each) and one hit the 12,000 cap below. Each failure marks that fact failed, and a runaway holds one of the two slots while retains wait. The eval gives consolidation no reason to think: 22/25 with thinking off, 23/25 on low, 20/25 on high. With thinking off, the first 93 calls had a median of 462 tokens (7 s), the longest was 3,797, and none failed. `HINDSIGHT_API_CONSOLIDATION_MAX_COMPLETION_TOKENS=12000` in `docker-compose.yml` stays as a backstop.

**Low vs high, a quick check.** Before spending a full pass on `high`, six retain-sized extraction requests were sent at both levels. They used the benchmark's own extraction prompt on three ~3k and three ~5k LoCoMo chunks (4.3k to 6.6k prompt tokens), one at a time. The script is `~/build02/effort_check.py` and the log is `effort_check.log`.

| | Total time | Completion tokens | Thinking (chars) | Largest completion |
|---|---|---|---|---|
| `low` | 119 s | 10,568 | 9,031 | 3,082 |
| `high` | 123 s (+3%) | 11,338 (+7%) | 13,218 (+46%) | 2,535 |

- **High thinks about half as much again, but the thinking is short at either level.** Most of each completion is the answer, so the whole call grows only a few percent.
- **No call came near the 16,000-token retain limit.** The largest was 3,082 tokens, and every call ended normally.
- **This covers extraction only.** Consolidation, reflect and refresh use other prompts, and reflect runs a tool loop.

**High, one eval pass** (2026-12-13): 94/104 (all-ops 89.2) in 2 h 13 min, against low's 96/104 (91.4) in 1 h 52 min. Retain and reflect gained a case each; consolidation lost 3 and refresh pages 1. Its failures: retain `in-text-correction`; consolidation `cascade-to-group`, `noise-beside-a-routine`, `coding-agent-sessions`, `assistant-daily-chats`, `repetitive-service-catalogue`; reflect `sp-approvals`; refresh pages `du-launch-risk-0`, `du-rerecorded-history-0`, `du-incident-table-0`.

High is 19% slower and no better, so `low` stays.

## Switching Hindsight over

**Already done** (2026-12-12):

1. Everything that writes to the live Hindsight was stopped and its queue drained to 225 completed and 2 old failures. That covered the Claude Code plugin (`"disabled": true` in `~/.hindsight/coding-agent.json` on the PC, backup `coding-agent.json.pre-build02`) and the LiteLLM `hindsight_personal` tools.
2. The three build 01 services were stopped:

   ```bash
   sudo systemctl stop hindsight-qwen hindsight-gemma hindsight-decision
   ```

**Still to do**, in order.

**1. Make the new server a service.**

> **Until this step is done, the AI box must not reboot.** The three build 01 services are still enabled at boot, so after a reboot the old Qwen would take port 8001, and the new server, started by hand, would not come back.

Stop the hand-started server, then create `/etc/systemd/system/hindsight-qwen4.service`:

```bash
pkill -f '[l]lama.cpp-qwen4/build/bin/llama-server'
```

```ini
[Unit]
Description=Hindsight LLM: Qwen4-35B-A3B + BF16 n-gram table + MTP (llama.cpp, port 8001)
After=network-online.target
Wants=network-online.target

[Service]
User=<user>
ExecStart=/home/<user>/llama.cpp-qwen4/build/bin/llama-server \
  -m /home/<user>/models/qwen4-35b-a3b/Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf \
  --alias qwen4-35b-a3b \
  --host 0.0.0.0 --port 8001 --api-key-file /home/<user>/.config/hindsight/qwen.key \
  -ngl 99 -sm layer --fit on -fitt 512 -ts 21,19 \
  -c 65536 -np 2 \
  -lzm off --cache-ram 32768 \
  --ple /home/<user>/models/qwen4-unsloth/engram/Qwen4-35B-A3B-engram-BF16.gguf_file \
  -md /home/<user>/models/qwen4-35b-a3b/mtp/mtp-Qwen4-35B-A3B-Q4_0.gguf \
  --spec-type draft-mtp --spec-draft-n-max 2 -devd CUDA1 \
  -t 20 --metrics
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
```

Then retire the old services and start the new one:

```bash
sudo systemctl disable hindsight-qwen hindsight-gemma hindsight-decision
sudo systemctl daemon-reload
sudo systemctl enable --now hindsight-qwen4
until curl -sf http://127.0.0.1:8001/health >/dev/null; do sleep 5; done; echo up
nvidia-smi --query-gpu=index,memory.used,memory.free --format=csv
```

GPU memory should match the [memory budget](#memory-budget): about 11.8 and 11.5 GB used.

**2. Change the Hindsight settings in OpenBao** (`secret/infra`):

| Variable | Build 01 | Build 02 |
|---|---|---|
| `HINDSIGHT_LLM_PROVIDER` | `openai` | unchanged |
| `HINDSIGHT_LLM_BASE_URL` | `http://<AI_SERVER_HOST>:8001/v1` | unchanged |
| `HINDSIGHT_LLM_MODEL` | `qwen3.6-35b-a3b` | **`qwen4-35b-a3b`** |
| `HINDSIGHT_LLM_API_KEY` | `<QWEN_KEY>` | unchanged |
| `HINDSIGHT_LLM_EXTRA_BODY` | `{"chat_template_kwargs":{"enable_thinking":false}}` | `{"chat_template_kwargs":{"reasoning_effort":"low"}}` (see [Reasoning effort](#5-reasoning-effort)) |
| `HINDSIGHT_CONSOLIDATION_LLM_PROVIDER` | `openai` | unchanged |
| `HINDSIGHT_CONSOLIDATION_LLM_BASE_URL` | `http://<AI_SERVER_HOST>:8002/v1` | **`http://<AI_SERVER_HOST>:8001/v1`** |
| `HINDSIGHT_CONSOLIDATION_LLM_MODEL` | `gemma-4-26b-a4b` | **`qwen4-35b-a3b`** |
| `HINDSIGHT_CONSOLIDATION_LLM_API_KEY` | `<GEMMA_KEY>` | **`<QWEN_KEY>`** |
| `HINDSIGHT_CONSOLIDATION_LLM_EXTRA_BODY` | thinking off | **unchanged**: `{"chat_template_kwargs":{"enable_thinking":false}}` (see [Reasoning effort](#5-reasoning-effort)) |
| `HINDSIGHT_API_DECISION_MODEL_*` (4 variables) | set | **deleted**, not left empty: the decision model is off only when they are unset |

**3. Redeploy Hindsight.** OpenBao changes reach the container only on a deploy. The deploy workflow runs on a push that changes the compose file, or by hand:

```bash
gh workflow run deploy-infra-hindsight.yml
```

The compose file needs no change to go live. Its concurrency limits (`LLM_MAX_CONCURRENT=2`, retain and consolidation at 1) and `CONSOLIDATION_LLM_BATCH_SIZE=1` still fit: each slot has the 32k context those limits were sized for. Raising them is a separate, later test.

**4. Check it end to end.** Hindsight tests its models when it starts, so check its log for errors first. Then run the nine-note load test from [build 01](hindsight-server-build-01.md#measured) against the live server and compare it with build 01 (retain 524 s, consolidation done 121 s after the last note).

Done 2026-12-13. Hindsight started with both models on `qwen4-35b-a3b` at `:8001`, `reasoning_effort` low and no decision model, and its connection check passed. Build 01's notes weren't kept, so the test used nine new notes of the same kind (a made-up colleague over five months, with a manager change, a move and a correction) in a throwaway bank, deleted afterwards. The comparison is close, not exact.

| | Retain, 9 notes | Per note | Consolidation done after the last note | Lowest free VRAM |
|---|---|---|---|---|
| Build 01 | 524 s | 46 to 75 s | 121 s | 484 / 913 MiB |
| Build 02 | **84 s** | 3.7 to 19.7 s | 158 s | 30 / 389 MiB |

- **Retain was about 6× faster.** That's the 112 tokens/s generation and the GPU-resident prompt reading.
- **Consolidation finished 37 s later than build 01's.** It now runs on Qwen4 with reasoning low and no decision model, where build 01 used Gemma with a separate decision model.
- **No errors or timeouts were logged.** The bank ended with 24 facts and 27 observations, and a reflect question gave the right answers. It applied the late correction to the remote days, and it named the new manager.
- **GPU0 got down to 30 MiB free.** That's tight, but llama.cpp allocates its buffers at startup, and nothing ran out.

**5. Turn the clients back on.** Set `"disabled": false` in `~/.hindsight/coding-agent.json` on the PC, re-enable the LiteLLM `hindsight_personal` tools, and check one retain end to end.

**6. Check a reboot** (optional, any later time). Reboot the AI box and confirm that `hindsight-qwen4` comes up on its own and is the only thing on port 8001.

## Through LiteLLM

On 2026-12-23 Hindsight's model calls moved from the GPU box to the [LiteLLM hub](../litellm/README.md#models), which forwards them to the same llama-server. Hindsight now holds a LiteLLM key that can use only `qwen4-35b-a3b` and no MCP tools, instead of the GPU box's key. Its compose file joins the `litellm-clients` network to reach the hub.

| Variable | Before | Now |
|---|---|---|
| `HINDSIGHT_LLM_BASE_URL` | `http://<AI_SERVER_HOST>:8001/v1` | **`http://litellm:4000/v1`** |
| `HINDSIGHT_LLM_API_KEY` | `<QWEN_KEY>` | **Hindsight's LiteLLM key** |
| `HINDSIGHT_CONSOLIDATION_LLM_BASE_URL` | `http://<AI_SERVER_HOST>:8001/v1` | **`http://litellm:4000/v1`** |
| `HINDSIGHT_CONSOLIDATION_LLM_API_KEY` | `<QWEN_KEY>` | **Hindsight's LiteLLM key** |

The model name and both `EXTRA_BODY` values are unchanged: the hub passes `chat_template_kwargs` through as it is. Checked through the hub with Hindsight's key: `reasoning_effort` low gave a short reasoning, `enable_thinking` false gave none, and a memory saved and searched through Hindsight worked, with its model calls in the hub's log.

Going back to the direct path means setting the four values back to the left column and redeploying. `<QWEN_KEY>` is `qwen.key` on the GPU box.

## Rolling back to build 01

Build 01's models and llama.cpp build were removed on 2026-12-13. Going back means setting it up again from [build 01](hindsight-server-build-01.md), then restoring its OpenBao values and redeploying.

## Next

- **hs-decide on the third GPU.** Rerun with `--decision internal:hs-decide-1-flash` and compare with the leaderboard's 90.3. The leaderboard's biggest gain from it was in consolidation (82 → 92).
- **Recall test with embedder and reranker swaps.** The all-operations score leaves recall out, and it always runs with the default embedder (bge-small-en-v1.5) and reranker (ms-marco-MiniLM-L6-v2), so it can't show what a better one would add. Run the runner's `recall` operation once per setup, changing one thing at a time:

  | Run | Flags | What it shows |
  |---|---|---|
  | Baseline | none (defaults) | where today's setup stands |
  | Decision model | `--decision internal:hs-decide-1-flash` | the biggest expected gain: on LoCoMo, Hindsight's card puts the right memory in the top 10 48% of the time without it and 95% with it |
  | Reranker | `--reranker internal:hs-rerank-1` | moderate expected gain (MemBench nDCG@10 74.6 → 77.1) |
  | Embedder | `--embedder internal:hs-embed-1` | small expected gain (BEAM 44.1 → 46.5, LMEB 49.5 → 52.3) |

  The swaps call the models over HTTP (OpenAI-style `/embeddings`, Cohere-style `/rerank`), so each must be served first, e.g. with TEI on the third GPU. Keep a change only if it beats the baseline on recall without lowering the all-operations score. All three models could fit on a 6 GB GTX 1660 Super (hs-decide used about 1.9 GB under load on build 01; the other two are about 110M parameters each), but the 1660 Super has no bfloat16 support, so serve them in float16. Switching the live embedder means re-embedding every stored memory.
- **More Strata testing.** Run a full two-pass eval, then compare its speed with llama.cpp on the same `speedtest.py` prompt. The Balanced build is also worth a run: it is smaller, and probably faster, but still one slot.
- **Build 00/01 workarounds.** With 32k per slot, try a larger `CONSOLIDATION_LLM_BATCH_SIZE`, retain concurrency 2, and page refresh after consolidation instead of daily.
