# Hindsight server build 03

> **Live since 2026-12-28.** It replaced [build 02](hindsight-server-build-02.md). The steps are under [Switching Hindsight over](#switching-hindsight-over).

Build 03 adds a third GPU to [build 02](hindsight-server-build-02.md), an RTX 5060 Ti 16 GB, and splits the work in two:

- **Qwen4-35B-A3B moves to the 5060 Ti and one RTX 3060.** It is the same model file, now faster and with 64k of context per request instead of 32k.
- **hs-decide-1-flash comes back, on the other 3060.** It now ranks search results too, which build 02 left to a small CPU model. Hindsight reaches it through the [LiteLLM hub](../litellm/README.md#models), like Qwen4.
- **hs-embed-1 replaces bge-small as the embedder**, still on the CPU inside Hindsight.

The n-gram table, the prompt cache and the rest of build 02 are unchanged unless this page says otherwise.

The first half of this page is the setup as tested. The second half, [How it got here](#how-it-got-here), is the test record that led to it.

## Contents

- [What changed](#what-changed)
- [The setup](#the-setup)
- [Results](#results)
- [Why this layout](#why-this-layout)
- [How it got here](#how-it-got-here)
- [Switching Hindsight over](#switching-hindsight-over)
- [Rolling back to build 02](#rolling-back-to-build-02)
- [Next](#next)

![Hindsight server build 03](hindsight-server-build-03.svg)

The diagram's source is [hindsight-server-build-03.architecture.json](hindsight-server-build-03.architecture.json). To re-render it, run Archify's `finalize architecture` command on that file, then its `export-svg.mjs` on the HTML. Its labels follow build 02's: each arrow names the operations it carries.

## What changed

| | Build 02 | Build 03 |
|---|---|---|
| GPUs | 2× RTX 3060 12 GB | **RTX 5060 Ti 16 GB** + 2× RTX 3060 12 GB |
| Qwen4-35B-A3B Q4_K_M | Split over both 3060s | **Split over the 5060 Ti and one 3060**. Same file |
| Context | 64k shared by 2 slots (32k each) | **128k shared by 2 slots (64k each)** |
| Decision model | none | **hs-decide-1-flash** on the second 3060, vLLM, port 8003, called through LiteLLM |
| Search ranking | hs-rerank-1, CPU (Hindsight 1.3.0's default) | **hs-decide**, with hs-rerank-1 as the backup |
| Embedder | bge-small-en-v1.5, CPU | **hs-embed-1**, CPU |
| RAM use | BF16 n-gram table (41 GB) plus up to 32 GiB of prompt cache | unchanged |
| Engine | llama.cpp build 12992, CUDA 12.4 | the same llama.cpp, **rebuilt with CUDA 12.9** for the 5060 Ti |
| Driver | 595 with the P2P patch | **620.73.04**, no patch |
| Prompt reading, same test | 1,697 tokens/s | **2,677 tokens/s** |
| Generation (JSON), same test | 105 tokens/s | **130 tokens/s** |
| Search cases passed | 6/19 | **18/19** |

## The setup

### Cards

| GPU | Card | Link | UUID |
|---|---|---|---|
| 0 | RTX 3060 (first) | Gen3 x16 | `GPU-789477a9-65b2-e3d2-446f-56d607fb71a0` |
| 1 | RTX 5060 Ti | Gen3 x8 | `GPU-8c275e7f-d301-1836-35dd-88c74a0153da` |
| 2 | RTX 3060 (second), on a riser in the third slot | Gen2 x4 | `GPU-b9871d75-a232-f738-9b8f-3de83a3a3b91` |

| Card | Runs |
|---|---|
| RTX 5060 Ti | Qwen4, the larger share (`CUDA0` to llama.cpp) |
| First 3060 | Qwen4, the rest, plus the MTP head (`CUDA1`) |
| Second 3060 | hs-decide-1-flash |

The services choose cards by UUID, because the numbers can change when a card is added. The order in `CUDA_VISIBLE_DEVICES` decides which one is `CUDA0`.

### Files

Build 02's [model files](hindsight-server-build-02.md#files) are all still used. New on the AI server:

| Path | What it is |
|---|---|
| `~/llama.cpp-qwen4/build-3gpu` | llama.cpp built for all three cards. Build 02's `build/` is untouched |
| `~/cuda-12.9` | The CUDA 12.9.1 toolkit that build needs, also when running |
| `~/models/hs-decide-1-flash` | The decision model, 1.7 GB |
| `~/venvs/decide-vllm` | vLLM 0.34.0 plus the `serving/` package that comes with hs-decide |

### Running it

Both models run as systemd services, `hindsight-qwen4` and `hindsight-decision`. The full service files are in [Switching Hindsight over](#switching-hindsight-over).

**Qwen4.** Every flag not listed here is [build 02's](hindsight-server-build-02.md#running-it):

| Setting | Build 02 | Build 03 | Why |
|---|---|---|---|
| Binary | `build/bin/llama-server` | `build-3gpu/bin/llama-server` | The old one can't use the 5060 Ti. |
| `CUDA_VISIBLE_DEVICES` | not set | the 5060 Ti, then the first 3060 | Keeps Qwen4 off hs-decide's card. |
| `LD_LIBRARY_PATH` | not set | `~/cuda-12.9/lib64` | Otherwise it loads Ubuntu's CUDA 12.4 libraries. |
| `-ts` | `21,19` | `24,16` | More layers on the bigger card. |
| `-c` | `65536` | `131072` | 64k for each of the 2 slots. |
| `-devd` | `CUDA1` | `CUDA1` | Unchanged, and still a 3060. On the 5060 Ti the head left no room for 64k. |

**hs-decide:**

| Flag | Why |
|---|---|
| `hindsight-decision serve --engine vllm` | The model's own server. Plain `vllm serve` has its own version of the same route, and Hindsight refuses its answers. |
| `--gpu-memory-utilization 0.4` | Stops vLLM reserving nearly the whole card. |
| `--max-model-len 32768 --max-num-batched-tokens 32768` | Its working memory grows with the batch, on top of what vLLM reserves. At 64k it ran out. |
| `--limit-mm-per-prompt '{"image": 0, "video": 0}'` | Turns image input off, which saves memory. |
| port 8003, `decision.key` | The same port and key file as build 00's, so the firewall rule already covers it. |

### Memory budget

Measured with everything loaded, after the full eval:

| | 5060 Ti | First 3060 | Second 3060 |
|---|---|---|---|
| Used | 14,732 MiB | 11,117 MiB | 9,787 MiB |
| Free | 1,179 MiB | 812 MiB | 2,144 MiB |

System RAM is as in [build 02](hindsight-server-build-02.md#memory-budget): plan on 75 to 80 GB of the 123 GiB.

## Results

**Speed.** Same `bench.py` on both, medians:

| | Build 02's binary, two 3060s | Build 03, 5060 Ti + 3060 |
|---|---|---|
| Context per request in this test | 24k | 64k |
| Read about 8,900 tokens | 1,697 tokens/s | **2,677 tokens/s** |
| Write JSON | 105 tokens/s | **130 tokens/s** |
| Write a story | 67 tokens/s | **85 tokens/s** |
| Two requests at once | 16.1 s | **11.1 s** |

**Search.** The [search test](#1-scoring-todays-search), one run per row unless noted:

| Ranker | Embedder | Cases passed | SciFact nDCG@10 |
|---|---|---|---|
| MiniLM (the default in the tested commit) | bge-small (build 02) | 6/19 | 0.887 |
| MiniLM | hs-embed-1 | 6/19 | 0.887 |
| None (`rrf`) | bge-small | 5/19 | 0.599 |
| hs-rerank-1 | bge-small | 7/19 | 0.912 |
| Nemotron Rerank 1B | bge-small | 10/19 | 0.933 |
| hs-decide, Transformers engine | bge-small | 17/19 | 0.908 |
| **hs-decide, vLLM engine** | bge-small | **17/19** | 0.912 |
| hs-decide, Transformers engine | Nemotron Embed 1B | 18/19 | 0.928 |
| hs-decide, vLLM, 32k cap | bge-small | 17/19 | 0.918 |
| hs-decide, vLLM, 32k cap | Nemotron Embed 1B | 18/19 | 0.929 |
| **hs-decide, vLLM, 32k cap** | **hs-embed-1** | **18/19**, twice | 0.936 and 0.928 |
| **The same on Hindsight 1.3.0** (the live version) | hs-embed-1 | **18/19** | 0.936 |
| **The same through LiteLLM**, 5,000-token requests, on 1.3.0 | hs-embed-1 | **18/19** | 0.946 |
| hs-decide unreachable, falling back to hs-rerank-1, on 1.3.0 | hs-embed-1 | 7/19 | 0.915 |

Except for the last two rows, these ran on the older commit the evals pin, not on 1.3.0.

- **hs-decide wins the ranking.** Its bge-small runs scored 17/19 three times. "last month" failed in every run with hs-decide.
- **hs-embed-1 is the embedder to use.** It matches Nemotron Embed on the cases, scores about the same on SciFact and needs no GPU. It only helps with hs-decide: with MiniLM it changed nothing.
- **Nemotron Embed is out.** It passed 18/19 each time, but it shares the riser card with hs-decide, and with it search would stop completely whenever the AI box is off.
- **A search takes about 2.5 s** with hs-decide on vLLM (median of the 19 cases).

**Full eval.** One pass each, thinking on low. The final setup adds hs-embed-1 and the 32k cap:

| | Build 02, 2026-12-13 | Build 03 with hs-decide, 2026-12-27 | Final setup, 2026-12-28 |
|---|---|---|---|
| Retain | 40/42 | 41/42 | 40/42 |
| Consolidation | 23/25 | 18/25 | 18/25 |
| Reflect | 15/17 | 16/17 | 15/17 |
| Refresh pages | 18/20 | 17/20 | 17/20 |
| Score | 91.3 | 87.2 | 85.1 |
| Time | 1 h 52 min | 1 h 19 min | 1 h 11 min |

**hs-decide outside search saves time, not mistakes.** On build 03:

| | With hs-decide | Without |
|---|---|---|
| Consolidation | 18, 21, 19, 18 of 25 | 20, 20 of 25 |
| Reflect | 16, 15 of 17 | 15 of 17 |
| Refresh pages | 17, 17 of 20 | 16 of 20 |
| Time for reflect | 9 to 10 min | 12 min |
| Time for refresh pages | 29 to 35 min | 51 min |

**Build 03 isn't worse at consolidation.** Build 02's binary, cards and embedder, run again on 2026-12-28, also scored **18/25** (one pass, with 24k per request instead of 32k). December's scores can't be compared with today's.

- **The grader probably changed.** In the two `recency` cases Qwen4 gave identical answers on 2026-12-13 and now, which passed then and fail now. The Hindsight code is the same, which leaves the grader (`gemini-3.1-flash-lite` through OpenRouter). The rest of the shift isn't explained.
- **Repeats are weaker evidence than they look.** Qwen4 runs at temperature 0 here, so some repeats return the same answer each time.
- **Compare setups on the same day only.**

## Why this layout

- **Two different cards can share one model.** llama.cpp gives each card whole layers, and `-ts` sets how many. The 5060 Ti adds about 4 GB for Qwen4, which went into the larger context.
- **The second 3060 can sit in the slowest slot.** hs-decide is small and stays on one card, so little crosses the PCIe link.
- **hs-decide ranks search because nothing else came close.** The best separate reranker passed 10/19. It stays on for consolidation, reflect and refresh too, where it saves time rather than mistakes.
- **hs-embed-1 over Nemotron Embed.** They score about the same with hs-decide. hs-embed-1 runs on the CPU inside Hindsight, so search still works, with hs-rerank-1 ranking, when the AI box is off.
- **Both models go through LiteLLM.** Hindsight holds one key, limited to these two models, and never sees the AI box's own keys. The hub adds about 0.02 s per request.
- **hs-rerank-1 is the backup.** It is the default reranker in Hindsight 1.3.0, the live version. The older commit used for most tests defaults to MiniLM instead. If hs-decide is down, search falls back to it and gets worse instead of failing.
- **Not Jev.** Hindsight publishes 19/19 for `systemone-jev-latest`, but that is TypeSafe's hosted model, so every search would send them memories.
- **Still Q4, not 3-bit.** An [independent test](https://stealthmodels.com/quantized/qwen4-35b-a3b) puts the best 3-bit file (IQ3_S) 3.9 points below full precision on general intelligence, and Unsloth's large Q4 0.6 below. It didn't test this Q4_K_M. A smaller file mainly helps when Q4 doesn't fit, and here it does.
- **Not NVFP4.** It is a 4-bit format that only RTX 50 cards run faster. Qwen4 in it is about 20 GB, too big for the 5060 Ti alone, and a 3060 would get no speedup. The community conversion in the same test lost 9.4 points.

## How it got here

The first search tests ran on 2026-12-25, before the new card arrived. The rest ran on 2026-12-27 and 28.

### 1. Scoring today's search

Build 02's 91.4 covers only Qwen4's work. Nothing had measured search, which is the embedder and the reranker. The tests are Hindsight's own, from `hindsight-system-evals/evals/recall` at the commit the build 02 eval uses:

| Test | What it checks |
|---|---|
| 19 search cases | Finds the right memory among about 300 similar ones: paraphrases, exact codes, "last month", newer over older, negation, other languages |
| 3 small pools | Facts that look alike all come back |
| BEIR SciFact | Ranking on a public dataset: 500 science abstracts, scored as nDCG@10 |

They need no Qwen4, no API key and no grader. Hindsight's guide publishes these results for the 19 cases:

| Ranker | Passed |
|---|---|
| Default reranker (ms-marco-MiniLM-L-6-v2) | 6/19 |
| No reranker | 10/19 |
| Decision model (`systemone-jev-latest`: TypeSafe's hosted Jev, not hs-decide) | **19/19** |

They run on the AI box, about 10 minutes per setup. Each run starts its own throwaway Hindsight and database, so the live server isn't touched:

```bash
cat > ~/build02/recall-test.sh <<'EOF'
#!/usr/bin/env bash
# Usage: recall-test.sh <name> [HINDSIGHT_EVAL_SET_...=value ...]
set -u
name=$1; shift
out=~/build02/recall; mkdir -p "$out"
export PATH="$HOME/venvs/uv/bin:$PATH" UV_PYTHON=3.12 CUDA_VISIBLE_DEVICES=""
cd ~/build02/hindsight-benchmarks/benchmark-runner/.hindsight/7b46a07c82f997903230f0fb33deafe9dfd2e22b/hindsight-system-evals || exit 1
env HINDSIGHT_EVAL_LLM_PROVIDER=none HINDSIGHT_EVAL_LLM_MODEL=none "$@" \
  uv run pytest evals/recall --full -k "not test_recall_duplicates" \
  --junitxml "$out/$name.xml" --retrieval-output "$out/$name.json" > "$out/$name.log" 2>&1
echo "== $name"
python3 -c 'import json,sys; print("SciFact nDCG@10:", round(json.load(open(sys.argv[1]))["ndcg"]["10"], 3))' "$out/$name.json"
tail -n 1 "$out/$name.log"
EOF
chmod +x ~/build02/recall-test.sh

~/build02/recall-test.sh baseline
~/build02/recall-test.sh hs-rerank-1 HINDSIGHT_EVAL_SET_RERANKER_LOCAL_MODEL=hindsight-ai/hs-rerank-1
~/build02/recall-test.sh hs-embed-1 HINDSIGHT_EVAL_SET_EMBEDDINGS_LOCAL_MODEL=hindsight-ai/hs-embed-1
```

- **Failures are expected.** pytest's last line is the score, for example "13 failed, 10 passed". The baseline should fail many of the 19.
- **The second and third runs download a model each** from Hugging Face, both about 110M parameters.
- **`test_recall_duplicates` is left out** because it needs a language model and a grader.
- **Don't use `run-evals.sh --operations recall` for this.** The runner skips SciFact and includes the duplicates case.
- **Small SciFact differences mean nothing.** The defaults score 0.874 or 0.887 from run to run, so ignore a gap under about 0.02.

**What it showed:** the baseline matches Hindsight's published 6/19. hs-rerank-1 gained one case (7/19), and hs-embed-1 changed nothing. All three failed the same 11 cases, among them "last month", "yesterday" and the ones that need two facts joined.

### 2. Rebuilding llama.cpp

The 5060 Ti is a newer generation (Blackwell, CUDA architecture `120`) than the 3060s (`86`). Build 02's llama.cpp was compiled for `86` only, with CUDA 12.4, and Blackwell needs 12.8 or newer. CUDA 13.1 was avoided because of a [report of it crashing on Blackwell](https://zenn.dev/toki_mwc/articles/rtx5090-blackwell-cuda-toolkit-trap-llama-cpp?locale=en).

The same llama.cpp commit was built into a new folder by `~/build03/build-llama.sh`, for both architectures (`-DCMAKE_CUDA_ARCHITECTURES="86;120"`).

- **CUDA 12.9.1 is in `~/cuda-12.9`**, unpacked by hand (`sh <installer> --noexec --keep --target <folder>`, then the parts copied together). NVIDIA's installer needs `libxml2.so.2`, which Ubuntu 26.04 no longer has.
- **Six lines of its `crt/math_functions.h` were changed**: `noexcept(true)` added to `rsqrt`, `sinpi`, `cospi` and their `f` versions, which clash with glibc 2.43. The original is beside it as `.orig`.
- **The service needs `Environment=LD_LIBRARY_PATH=/home/<user>/cuda-12.9/lib64`.** Without it the new build loads Ubuntu's CUDA 12.4 libraries.

### 3. Fitting the card

By their rated power, the three cards can draw about 520 W (170 + 170 + 180), before the CPU.

**The riser.** At first the second 3060 was missing from both `nvidia-smi` and `lspci`. Reseating the riser fixed it, so check the riser first if a card disappears again.

**The P2P driver breaks CUDA with mixed cards.** Tested 2026-12-28 with `llama-server --list-devices`:

| Cards visible | CUDA starts |
|---|---|
| Any one card | yes |
| Both 3060s | yes |
| 5060 Ti + 3060, or all three | **no**: `failed to initialize CUDA: initialization error` |

The [patch's notes](https://github.com/aikitoria/open-gpu-kernel-modules) say cards of different generations also need a patched `libcuda`, which this box doesn't have. Nothing here uses P2P, so the patch goes, and with it the package holds that kept the driver and kernel on old versions. Ubuntu's recommended driver for these cards is 620.73.04 (done 2026-12-28; CUDA now starts with all three cards):

```bash
sudo systemctl stop hindsight-qwen4
sudo mkdir -p /root/nvidia-p2p-modules
sudo mv /lib/modules/7.0.0-44-generic/updates/nvidia*.ko /root/nvidia-p2p-modules/
sudo depmod -a
sudo apt-mark unhold $(apt-mark showhold)
sudo apt update
sudo apt install nvidia-driver-620-open linux-modules-nvidia-620-open-generic linux-generic
sudo reboot
```

This also moves the kernel from 7.0.0-44 to 7.0.0-56. If 620 misbehaves, `sudo apt install nvidia-driver-595-open linux-modules-nvidia-595-open-generic linux-generic` goes back to the 595 series, without the patch.

### 4. Moving Qwen4

Fresh text each time with `~/build03/bench.py`; medians in tokens/s:

| Setup | Read about 8,900 tokens | Write JSON | Write a story | Lowest free VRAM (3060 / 5060 Ti) |
|---|---|---|---|---|
| MTP, 32k per slot, `-ts 24,16` | 2,534 | 135 | 88 | 2,970 / 1,151 MiB |
| MTP, 64k, `-ts 24,16` | out of memory on the 5060 Ti | | | |
| MTP, 64k, `-ts 23,17` | 2,465 | 134 | 89 | 1,708 / about 437 MiB |
| MTP, 64k, `-ts 22,18` | 2,411 | 132 | 87 | 910 / about 1,237 MiB |
| **MTP on the 3060 (`-devd CUDA1`), 64k, `-ts 24,16`** | **2,677** | 130 | 85 | 812 / 1,179 MiB |
| DFlash2, 64k, draft 3 | 2,796 | 107 | 68 | 1,580 / 359 MiB |
| DFlash2, 64k, draft 5 | 2,781 | 116 | 58 | 1,578 / 355 MiB |
| DFlash2, 64k, draft 7 | 2,782 | 110 | 54 | 1,588 / 357 MiB |

- **Chosen: 64k per slot with the MTP head on the 3060.** Two 55,000-token prompts at once both returned a hidden fact correctly, with at least 812 MiB free on each card.
- **DFlash2 is out.** It reads about 4% faster than that but writes 11 to 36% slower. On stories, only 21% of its guesses were accepted at draft 3.
- **On build 02's own `speedtest.py`**, the 32k layout wrote at 134 tokens/s against 112.3.

### 5. The decision model

- **It first ran on the Transformers engine** and passed 17/19. That server's limit was 12,000 tokens, so Hindsight's 300-candidate searches had to be split.
- **vLLM scored the same** and takes the larger requests. All 2,600 or so calls in the first full eval succeeded.
- **The 32k cap came from a crash.** At 64k, sharing the card with Nemotron Embed, hs-decide ran out of memory and the server died. With the cap, both survived a 45-second overload (`~/build03/stress-riser.py`).

To score it on the search test, with the server on port 8003:

```bash
~/build02/recall-test.sh hs-decide-1-flash \
  HINDSIGHT_EVAL_SET_DECISION_MODEL_PROVIDER=hindsight \
  HINDSIGHT_EVAL_SET_DECISION_MODEL_BASE_URL=http://127.0.0.1:8003 \
  HINDSIGHT_EVAL_SET_DECISION_MODEL_MODEL=hs-decide-1-flash \
  HINDSIGHT_EVAL_SET_DECISION_MODEL_API_KEY="$(cat ~/.config/hindsight/decision.key)" \
  HINDSIGHT_EVAL_SET_RECALL_DECISION_MODEL_PROVIDER=hindsight
```

**The last line matters.** Without it, Hindsight keeps using the reranker for search and the run just repeats the baseline.

**Through LiteLLM.** hs-decide speaks its own format (`/v1/systemone`), not chat. LiteLLM 1.106.0 supports it as a normal model, so no pass-through endpoint is needed. Tested on 2026-12-28 with throwaway hubs of that version:

| Request size | Direct | Through the hub |
|---|---|---|
| 5 documents, 1 KB | 0.05 s | 0.06 s |
| 100 documents, 18 KB | 0.47 s | 0.49 s |
| 250 documents, 46 KB | 1.31 s | 1.33 s |

The answers matched in all 12 requests. A key without the model got a 403, the same key worked once the model was added, and no key got a 401.

**LiteLLM takes at most 128 questions per request.** Hindsight asks one question per search candidate, so at 26,000 tokens per request its large searches went over. In the first full search test through the hub, LiteLLM rejected 55 requests with a 400 and hs-rerank-1 ranked those searches instead. Searches still returned results, so only the log showed it.

`HINDSIGHT_API_DECISION_MODEL_MAX_REQUEST_TOKENS=5000` fixes it. A question takes about 40 tokens even for an empty memory, so at most about 121 fit in one request. With that limit, all through the hub on 2026-12-28:

| Test | Through the hub, 5,000 | Direct, 26,000 |
|---|---|---|
| Search cases | 18/19 | 18/19 |
| Consolidation | 19/25 | 18/25 |
| Reflect | 16/17 | 15/17 |
| Page refresh | 17/20 | 17/20 |

LiteLLM accepted all 2,895 requests from these tests, and no search fell back to hs-rerank-1. The one-case differences are too small to mean anything.

LiteLLM's pass-through routes don't have the 128 limit, but neither fits. `/vllm` doesn't send hs-decide its key, and letting a normal key use a custom pass-through needs a LiteLLM Enterprise licence.

### 6. The search models

Ranking was tested first, because the ranker decides the final order: with MiniLM, swapping the embedder changed nothing. The scores are under [Results](#results). Both Nemotron models ran on the second 3060 with vLLM 0.32.0 and transformers 5.19.0, one at a time (`~/build03/run-nemo.sh`).

**Nemotron Rerank 1B:**

```bash
CUDA_VISIBLE_DEVICES=GPU-b9871d75-a232-f738-9b8f-3de83a3a3b91 ~/venvs/nemotron/bin/vllm serve nvidia/Nemotron-3.5-Rerank-1B-BF16 \
  --runner pooling --dtype bfloat16 --max-model-len 8192 --gpu-memory-utilization 0.4 \
  --pooler-config '{"seq_pooling_type":"MEAN"}' \
  --chat-template <model folder>/chat_template.jinja --chat-template-content-format openai \
  --host 127.0.0.1 --port 8004
```

```bash
~/build02/recall-test.sh nemotron-rerank \
  HINDSIGHT_EVAL_SET_RERANKER_PROVIDER=cohere \
  HINDSIGHT_EVAL_SET_RERANKER_COHERE_BASE_URL=http://127.0.0.1:8004/v1/rerank \
  HINDSIGHT_EVAL_SET_RERANKER_COHERE_MODEL=nvidia/Nemotron-3.5-Rerank-1B-BF16 \
  HINDSIGHT_EVAL_SET_RERANKER_COHERE_API_KEY=unused
```

The model card also turns off `use_activation`, which returns raw scores that can be negative. That is left out here, because Hindsight expects scores from 0 to 1.

**Nemotron Embed 1B**, together with hs-decide's settings from above:

```bash
CUDA_VISIBLE_DEVICES=GPU-b9871d75-a232-f738-9b8f-3de83a3a3b91 ~/venvs/nemotron/bin/vllm serve nvidia/Nemotron-3.5-Embed-1B-BF16 \
  --runner pooling --dtype bfloat16 --max-model-len 8192 --gpu-memory-utilization 0.4 \
  --hf-overrides '{"is_matryoshka": true}' \
  --host 127.0.0.1 --port 8005
```

```bash
~/build02/recall-test.sh nemotron-embed \
  HINDSIGHT_EVAL_SET_EMBEDDINGS_PROVIDER=openai \
  HINDSIGHT_EVAL_SET_EMBEDDINGS_OPENAI_BASE_URL=http://127.0.0.1:8005/v1 \
  HINDSIGHT_EVAL_SET_EMBEDDINGS_OPENAI_MODEL=nvidia/Nemotron-3.5-Embed-1B-BF16 \
  HINDSIGHT_EVAL_SET_EMBEDDINGS_OPENAI_API_KEY=unused \
  HINDSIGHT_EVAL_SET_EMBEDDINGS_OPENAI_DIMENSIONS=1536 \
  HINDSIGHT_EVAL_SET_EMBEDDINGS_QUERY_PREFIX="query: " \
  HINDSIGHT_EVAL_SET_EMBEDDINGS_PASSAGE_PREFIX="passage: "
```

These settings are the ones Hindsight used for its own Nemotron score. The vectors are cut from 2048 to 1536 numbers because the database's index stops at 2000.

Hindsight's own test of the embedders, on one long LoCoMo conversation with the default reranker, also found only a small gain:

| Embedder | Right memory first | In the top 5 |
|---|---|---|
| bge-small-en-v1.5 (build 02) | 77.9% | 92.4% |
| Nemotron 3.5 Embed 1B | 77.6% | **94.8%** |

### 7. The full eval

The runner's `internal` provider has a single address for every model, and here that is Qwen4's port. So hs-decide got its own entry under `providers` in `evals.json`:

```json
"decider": {
  "hindsight_provider": "openai",
  "base_url": "",
  "decision_base_url": "http://127.0.0.1:8003",
  "api_key_env": "DECISION_API_KEY"
}
```

```bash
cd ~/build02
export DECISION_API_KEY="$(cat ~/.config/hindsight/decision.key)"
./run-evals.sh --operations retain,consolidation,reflect,refresh_pages --decision decider:hs-decide-1-flash
```

The scores are under [Results](#results).

## Switching Hindsight over

**Done on 2026-12-28**, in this order. Both service files were started on the AI box on 2026-12-28 as temporary user services, on localhost, and worked. `<user>` is the account on the AI box.

**1. Update the Qwen4 service** (AI box, needs sudo). This drop-in replaces build 02's command and keeps `vision.conf`:

```bash
sudo tee /etc/systemd/system/hindsight-qwen4.service.d/build03.conf >/dev/null <<'EOT'
[Service]
Environment=LD_LIBRARY_PATH=/home/<user>/cuda-12.9/lib64
Environment=CUDA_VISIBLE_DEVICES=GPU-8c275e7f-d301-1836-35dd-88c74a0153da,GPU-789477a9-65b2-e3d2-446f-56d607fb71a0
ExecStart=
ExecStart=/home/<user>/llama.cpp-qwen4/build-3gpu/bin/llama-server \
  -m /home/<user>/models/qwen4-35b-a3b/Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf \
  --alias qwen4-35b-a3b \
  --host 0.0.0.0 --port 8001 --api-key-file /home/<user>/.config/hindsight/qwen.key \
  -ngl 99 -sm layer --fit on -fitt 512 -ts 24,16 \
  -c 131072 -np 2 \
  -lzm off --cache-ram 32768 \
  --ple /home/<user>/models/qwen4-unsloth/engram/Qwen4-35B-A3B-engram-BF16.gguf_file \
  -md /home/<user>/models/qwen4-35b-a3b/mtp/mtp-Qwen4-35B-A3B-Q4_0.gguf \
  --spec-type draft-mtp --spec-draft-n-max 2 -devd CUDA1 \
  -t 20 --metrics
EOT
```

**2. Replace the hs-decide service** (AI box, needs sudo). The old `hindsight-decision.service` is build 00's. The key stays in `decision.key`, read when the service starts:

```bash
sudo cp /etc/systemd/system/hindsight-decision.service ~/hindsight-decision.service.build00
sudo tee /etc/systemd/system/hindsight-decision.service >/dev/null <<'EOT'
[Unit]
Description=Hindsight decision model: hs-decide-1-flash (vLLM, port 8003)
After=network-online.target
Wants=network-online.target

[Service]
User=<user>
Environment=CUDA_VISIBLE_DEVICES=GPU-b9871d75-a232-f738-9b8f-3de83a3a3b91
Environment=VLLM_NO_USAGE_STATS=1
Environment=PATH=/home/<user>/venvs/decide-vllm/bin:/usr/bin:/bin
ExecStart=/bin/sh -c 'VLLM_API_KEY="$(cat /home/<user>/.config/hindsight/decision.key)" exec hindsight-decision serve /home/<user>/models/hs-decide-1-flash --engine vllm --host 0.0.0.0 --port 8003 --gpu-memory-utilization 0.4 --max-model-len 32768 --max-num-batched-tokens 32768 --limit-mm-per-prompt \'{"image": 0, "video": 0}\''
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOT
# Put your own username in place of <user> in both files
sudo sed -i "s/<user>/$USER/g" /etc/systemd/system/hindsight-decision.service \
  /etc/systemd/system/hindsight-qwen4.service.d/build03.conf
sudo systemctl daemon-reload
sudo systemctl enable --now hindsight-qwen4 hindsight-decision
```

Check that a request without the key gets a 401 before going on. It did in the test.

**3. Add hs-decide to LiteLLM**, in its admin UI:

1. *Models → Add Model*:

   | Field | Value |
   |---|---|
   | Provider | Hosted vLLM |
   | Model name | `hs-decide-1-flash` |
   | API base | `http://<AI_SERVER_HOST>:8003`, **without** `/v1` |
   | API key | the contents of `decision.key` on the AI box |
   | Mode | `Evaluation - /v1/decisions` |

2. *Virtual Keys → Hindsight's key → Edit*: add `hs-decide-1-flash` to its models, next to `qwen4-35b-a3b`. Leave MCP blocked.

**4. Back up the database.** With Hindsight's database up, start the nightly infra backup by hand (WSL host):

```bash
sudo systemctl start systems-playground-infra-backup.service
ls -l ~/infra/backups/*/pg_hindsight_db.dump | tail -1
```

The last line should show a `pg_hindsight_db.dump` from just now.

**5. Re-embed the memories** with the new model, while Hindsight still runs on the old one. Both models use 384 numbers per vector. It works in place and continues where it stopped if interrupted:

```bash
docker exec -e HINDSIGHT_API_EMBEDDINGS_LOCAL_MODEL=hindsight-ai/hs-embed-1 hindsight-hindsight-1 \
  hindsight-admin reembed --all-schemas
```

(`docker compose exec` fails there: the deploy keeps the secrets out of that folder, and Compose stops without them.)

When it ends, Hindsight refuses to save memories until it restarts on the new model, so do the next step straight away.

**6. Change the settings and redeploy.** In `docker-compose.yml`:

```yaml
      - HINDSIGHT_API_EMBEDDINGS_LOCAL_MODEL=hindsight-ai/hs-embed-1
      - HINDSIGHT_API_DECISION_MODEL_MAX_REQUEST_TOKENS=5000   # was 10000; LiteLLM takes at most 128 questions per request
      - HINDSIGHT_API_RECALL_DECISION_MODEL_PROVIDER=${HINDSIGHT_API_DECISION_MODEL_PROVIDER:-none}
      - HINDSIGHT_API_RECALL_DECISION_MODEL_FALLBACK=true
      - HINDSIGHT_API_DECISION_MODEL_TIMEOUT=10   # default 60
```

In OpenBao (`secret/infra`), if they aren't set already:

| Variable | Value |
|---|---|
| `HINDSIGHT_API_DECISION_MODEL_PROVIDER` | `hindsight` |
| `HINDSIGHT_API_DECISION_MODEL_BASE_URL` | `http://litellm:4000`, **without** `/v1`: Hindsight adds `/v1/systemone` itself |
| `HINDSIGHT_API_DECISION_MODEL_MODEL` | `hs-decide-1-flash` |
| `HINDSIGHT_API_DECISION_MODEL_API_KEY` | Hindsight's LiteLLM key, the same one as `HINDSIGHT_LLM_API_KEY` |

**The timeout matters when the AI box is off.** Tested on 1.3.0 with an address that never answers: a search took 60 s to fall back with the default timeout, because Hindsight tries three times. Through LiteLLM with `10` it took 21 s, or 16 s when the AI box refused the connection. `10` leaves room for a busy hs-decide: nothing timed out with three tests running at once. The same limit applies to consolidation and reflect.

**The fallback setting matters.** Without it, every search fails while hs-decide is down. It exists in 1.3.0, the live version, but not in the older commit the evals use.

**7. Finish the re-embed** once Hindsight is running on the new model:

```bash
docker exec hindsight-hindsight-1 hindsight-admin reembed --all-schemas --finish
```

**8. Check it end to end.** Hindsight tests its models when it starts, so check its log for errors first. Then turn the clients back on, check one save and one search, and check that LiteLLM's log shows calls to `hs-decide-1-flash` answered with 200. Hindsight's log should have no `ranking with the fallback reranker` lines: a search that fell back still looks normal.

On 2026-12-28 the re-embed of 17,893 memories took about 4 minutes. One save and two searches on the live bank then worked: LiteLLM's log showed 28 hs-decide calls, all 200, and there were no fallbacks.

## Rolling back to build 02

- **Qwen4:** delete `build03.conf`, which brings back build 02's binary and flags, and set `CUDA_VISIBLE_DEVICES` to the two 3060s' UUIDs. The old binary is untouched in `build/`. **Build 02's exact flags ran out of memory on driver 620** (2026-12-28); it ran with `-c 49152`, 24k per request, with 160 MiB free on the tighter card. Stop hs-decide first, since Qwen4 needs both 3060s to itself.
- **Search ranking:** remove the two `RECALL_DECISION_MODEL` lines and redeploy. hs-rerank-1 takes over again.
- **Decision model:** also delete the four OpenBao variables. Empty values don't turn it off. The model can stay in LiteLLM.
- **Embedder:** restore the database backup, or re-embed with the old model.

## Next

- **Raise the reflect limit.** `HINDSIGHT_API_REFLECT_MAX_CONTEXT_TOKENS` (17000) in `docker-compose.yml` and the context size on the model's entry in LiteLLM were set for 32k per request. Qwen4 now has 64k. Change them one at a time, after build 03 has settled.
- **Unsloth's UD-Q4_K_XL** is the larger Q4 file that held up in the independent test. It needs 24.3 GB at 128k with a 4-bit KV cache, before the MTP head, so it would be tight. It hasn't been compared with this Q4_K_M, so it is an experiment, not an upgrade.
- **Check the temperatures and the power supply.** Neither the temperatures with three cards under load nor the supply's wattage has been recorded.
- **Consolidation scores** moved between 2026-12-13 and 2026-12-28 on the same setup. Two cases are explained by the grader; the rest isn't.
