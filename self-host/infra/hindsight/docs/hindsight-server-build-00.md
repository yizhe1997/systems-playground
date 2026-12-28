# Hindsight server build 00

This is how I'm building my Hindsight server: Hindsight and its database on an Ubuntu server, the language models on a separate two-GPU machine. Written 2026-11-29; the numbers below were all measured on this build. Keys and addresses are placeholders (`<QWEN_KEY>`, `<AI_SERVER_HOST>`, ...): the real values live in Infisical and on the servers, never in this repo. The service's deploy variables and secrets are in the [service README](../README.md).

## Contents

- [The AI server](#the-ai-server)
- [The models](#the-models)
- [Driver and P2P](#driver-and-p2p)
- [llama.cpp](#llamacpp)
- [The three servers](#the-three-servers)
- [Firewall](#firewall)
- [Memory budget](#memory-budget)
- [Hindsight settings](#hindsight-settings)
- [Bank settings](#bank-settings)
- [Connecting a client](#connecting-a-client)
- [Measured](#measured)
- [Possible improvements](#possible-improvements)
- [Not done yet](#not-done-yet)
- [Troubleshooting](#troubleshooting)

![Hindsight server build 00](hindsight-server-build-00.svg)

## The AI server

| Part | What |
|---|---|
| CPU | Intel Xeon E5-2698 v4, 20 cores / 40 threads, 40 PCIe 3.0 lanes |
| Board | MACHINIST X99 MR9A PRO MAX |
| RAM | 2 x 32 GB DDR4-2400, probably dual-channel |
| GPUs | 2 x RTX 3060 12 GB, each on a PCIe 3.0 x16 slot wired to the CPU |
| OS | Ubuntu 26.04, kernel 7.0.0-44 |
| Network | Fixed address on the LAN (`<AI_SERVER_HOST>` in this document) |
| Driver | NVIDIA 595.99.02, open kernel modules, patched for GPU-to-GPU access (P2P) |
| Inference | llama.cpp build 12840 for Qwen and Gemma; `hindsight-decision` for the decision model |

## The models

All three come from Hindsight's own [leaderboard](https://benchmarks.hindsight.vectorize.io/leaderboards/all-operations); nothing outside it was considered.

| Job | Model | Port | Where it sits |
|---|---|---|---|
| Retain, reflect, page refresh | Qwen3.6-35B-A3B Q4_K_M (20.8 GiB) | 8001 | About 3.0 GiB of VRAM over both GPUs; the expert weights (about 20 GiB) stay in system RAM |
| Consolidation | Gemma 4 26B-A4B Q4_K_M (15.9 GiB) | 8002 | About 17.2 GiB of VRAM split 53/47 over both GPUs, 16k context; about 1.5 GiB of RAM |
| Triage in consolidation and reflect | hs-decide-1-flash (0.9B, bf16) | 8003 | About 2 GiB of VRAM, GPU1 only |

VRAM is the memory on the two GPUs (12 GB each); RAM is the server's 64 GB of main memory. The same numbers are on the boxes in the diagram above.

**What is running.** Nothing here is a custom build except the driver patch (see [Driver and P2P](#driver-and-p2p)).
- **Qwen and Gemma** are the original Hugging Face models, [Qwen/Qwen3.6-35B-A3B](https://huggingface.co/Qwen/Qwen3.6-35B-A3B) and [google/gemma-4-26B-A4B-it](https://huggingface.co/google/gemma-4-26B-A4B-it), in the Q4_K_M files published by bartowski, a Hugging Face user who converts models to GGUF: [Qwen_Qwen3.6-35B-A3B-GGUF](https://huggingface.co/bartowski/Qwen_Qwen3.6-35B-A3B-GGUF) and [google_gemma-4-26B-A4B-it-GGUF](https://huggingface.co/bartowski/google_gemma-4-26B-A4B-it-GGUF). The files work out to about 5 bits per weight, roughly a third of the size of the originals, which usually costs a little quality.
- **The engine for both** is stock [llama.cpp](https://github.com/ggml-org/llama.cpp), built from source at [commit `115deee8e`](https://github.com/ggml-org/llama.cpp/commit/115deee8e) (build 12840). No patches to it are recorded.
- **The decision model** is Hindsight's own [hindsight-ai/hs-decide-1-flash](https://huggingface.co/hindsight-ai/hs-decide-1-flash), served by Hindsight's `hindsight-decision` tool with its `transformers` engine.

**Why the VRAM goes to Gemma.** The two models together are 36.6 GiB against 23.3 GiB of VRAM (two cards at about 11.9 GiB usable each), so one of them had to keep most of its weights in RAM.

| | Weights file | On the GPUs | In RAM |
|---|---|---|---|
| Qwen3.6-35B-A3B | 20.8 GiB | about 3.0 GiB (attention, KV cache and the rest) | about 20 GiB (the experts) |
| Gemma 4 26B-A4B | 15.9 GiB | about 17.2 GiB (the whole model plus the 16k-token context) | about 1.5 GiB |
| hs-decide-1-flash | 0.9B, bf16 | about 2 GiB | none |

Every request has two phases. Reading the prompt takes in many tokens at once and is limited by arithmetic, where a GPU is far faster than a CPU. Writing the answer produces one token at a time and is limited by how fast the weights can be fetched from memory; [Sarathi-Serve](https://arxiv.org/abs/2403.02310) describes this split. Qwen's weights are mostly experts, and only about 3B of its 35B parameters are used per token, so fetching them from RAM is slow but workable: generation held at about 30 tokens/s. Reading the prompt is the part that suffers, dropping about 8x with the experts in RAM. Consolidation sends the big prompts, so Gemma is the model kept fully on the GPUs.

**What was measured.** `llama-bench` on each model with a growing number of layers' experts moved to RAM (`--n-cpu-moe`), layer split, `-ngl 99 -t 20`, a 512-token prompt and 128 generated tokens, one request at a time on an empty context. Gemma has about 30 layers, so its 30 and 40 rows are the same.

| Experts in RAM | Qwen prompt / generation (tokens/s) | Gemma prompt / generation (tokens/s) |
|---|---|---|
| none (all in VRAM) | 2,280 / 101 | 2,165 / 84 |
| 10 layers | 701 / 65 | 650 / 46 |
| 20 layers | 457 / 51 | 432 / 33 |
| 30 layers | 338 / 41 | 313 / 26 |
| all | 272 / 30 | 312 / 26 |

With all experts in RAM, Qwen's prompt reading is about 8x slower and its generation about 3x slower. Gemma loses about 7x and 3x. Two placements were compared on paper, using the leaderboard's tokens per case and these speeds:

| Placement | Retain, per case | Consolidation, per case | Total per case |
|---|---|---|---|
| Gemma fully in VRAM, Qwen's experts all in RAM (**the one built**) | about 3 min | about 1 min | **about 4 min** |
| Qwen with 10 layers of experts in RAM, Gemma's experts all in RAM | about 1.4 min | about 4.4 min | about 5.8 min |

![Estimated minutes per case for the two placements](hindsight-server-build-00-placements.svg)

The built placement makes retain slower on purpose. What decided it is that the two jobs add up to less time per case (about 4 min against about 5.8), because consolidation's prompts are the large ones and prompt reading is where RAM hurts most. This assumes one retain and one consolidation per case; a workload that retains much more than it consolidates could favour the other placement.

These are rough estimates that ignore two models running at once. The reverse placement was never run in Hindsight, the middle placements were benchmarked but not compared, and the VRAM used at each setting was not measured. Only the built placement was tested end to end (see [Measured](#measured)). There is also little room to tune it: the three models use about 22.2 of the 23.3 GiB of VRAM, and one more layer of Qwen's experts in VRAM would cost roughly 0.5 GiB (about 20 GiB over 40 layers, an estimate).

**Reading the model names.** In `Qwen3.6-35B-A3B` and `Gemma 4 26B-A4B`, the first number is the total parameter count and sets the memory needed: roughly 0.6 GiB per billion parameters at Q4_K_M (35B is 20.8 GiB, 26B is 15.9 GiB). The `A` number is the parameters used per token and sets the speed. The context (KV cache) and per-card overhead come on top of the file size.

**Why Qwen is on both GPUs when its GPU part would fit on one.** llama.cpp splits a model by whole layers across every visible GPU, in proportion to the free VRAM at the moment it loads. Each layer's attention, norms, shared experts and KV cache follow that layer onto its GPU. `--n-cpu-moe` only moves the routed-expert tensors to RAM; it does not change which GPU a layer belongs to, so Qwen's roughly 3 GiB still ends up spread over both cards. The Qwen service has no `-ts`, so its split follows whatever is free when it loads: it is stable at boot (Qwen starts first), but would come out differently if Qwen were restarted alone while Gemma is loaded. The cost of using both cards is one extra CUDA context on the second one (an estimated 0.2 to 0.5 GiB). Speed is not affected, since Qwen's decoding is limited by RAM bandwidth (about 30 tokens/s), not by where its layers sit. This comes from reading llama.cpp's source at the installed build; the sizes are estimates. See [Possible improvements](#possible-improvements).

## Driver and P2P

GeForce cards report peer-to-peer access between GPUs as unsupported (`CNS`). Fixed by building NVIDIA's open kernel modules with the P2P patch from the [aikitoria fork](https://github.com/aikitoria/open-gpu-kernel-modules), ported onto the exact installed driver.

**Why it is there, and what it does for this build.** P2P lets the two GPUs exchange data directly instead of through system memory. It was set up first, before the serving software was chosen, because tensor-parallel engines (for example vLLM with `--tensor-parallel-size 2`) gain the most from it. The build then ended up on llama.cpp's layer split, which only passes a tiny activation between the cards, and the decision model runs on one card, so **no benefit from P2P has been measured for this build**, and the model servers probably do not use it at all (see the note under the benchmark below). Its only measured gain is the standalone benchmark. It is therefore optional here. It has a cost: the patched modules have to be rebuilt after every kernel update, and the driver and kernel packages are held back from updates. If tensor parallelism is not planned, the stock driver would do; the rollback is at the end of this section.

In plain terms: llama.cpp's layer split is an assembly line, where one card does the first half of the layers and hands a small note to the other card for the rest, so the link between them hardly matters. Tensor parallelism has both cards working on every step and swapping results constantly, and that is where a fast direct link pays off.

**Where P2P could help in a different build** (none of this is measured here):

- A larger dense model served with vLLM tensor parallelism, with both cards busy at once instead of one idling while the other works. The gain would depend on the link, which is about 10 GB/s one way on these PCIe 3.0 slots, and vLLM needs extra VRAM that is tight on 12 GB cards.
- llama.cpp's experimental `-sm tensor` mode, if it ever supports the models in use.
- More GPUs added later, since the more cards there are, the more the link between them matters.
- Fine-tuning or training across both cards.

- Stock source: NVIDIA's `open-gpu-kernel-modules` at tag 595.99.02, in `~/nv-59599`.
- Patch: the core P2P commit from the fork's `595.71.05-p2p` branch (`git diff 51edebe 97fdda0`), saved as `~/p2p.patch`. It applied cleanly to 595.99.02. Left out: the fork's README and its experimental `cudaHostRegister` commit.
- The patched modules go to `/lib/modules/$(uname -r)/updates/`, which overrides Ubuntu's prebuilt ones.
- Kernel command line: `intel_iommu=on iommu=pt`. Resizable BAR is on (BAR1 is 16 GiB per card, Above 4G Decoding enabled).
- The driver and kernel packages are on `apt-mark hold` so the patch keeps matching.

```bash
modinfo -n nvidia                   # a path under .../updates/
nvidia-smi topo -p2p r              # OK between GPU0 and GPU1
```

Measured with `p2pBandwidthLatencyTest` (cuda-samples v12.4.1):

| | P2P off | P2P on |
|---|---|---|
| One direction | 5.96 GB/s | 10.27 GB/s |
| Both directions | 8.82 GB/s | 19.33 GB/s |
| GPU to GPU latency | 12.45 us | 0.97 us |

These are benchmark numbers. llama.cpp itself only uses peer access when `GGML_CUDA_P2P` is set in its environment, and none of the three services sets it, so the model servers probably do not use the patched P2P at all (read from llama.cpp's source, not tested; its docs also warn that peer access can be unstable with the IOMMU on, as it is here). With the default layer split only a tiny activation crosses between the cards, so little is lost.

After a kernel update the modules must be rebuilt, otherwise P2P goes back to `CNS`:

```bash
sudo apt install linux-headers-$(uname -r)
cd ~/nv-59599
make clean && make modules -j$(nproc)
sudo make modules_install INSTALL_MOD_DIR=updates
sudo depmod -a && sudo update-initramfs -u
sudo reboot
```

To go back to the stock modules, delete what `modinfo -n nvidia` pointed to under `updates/`, run `sudo depmod -a && sudo update-initramfs -u` and reboot. If the driver version changes, apply the same patch to NVIDIA's matching tag; it may not apply cleanly.

## llama.cpp

Built from source (build 12840, commit `115deee8e`) with CUDA for architecture 86 (the RTX 3060). The CUDA 12.4 compiler from Ubuntu's `nvidia-cuda-toolkit` can reject the default gcc 15, so `g++-13` is used as the CUDA host compiler. The exact `cmake` line was not recorded; those three settings are what mattered.

## The three servers

Each server is a systemd service on the AI server, enabled at boot and running as the normal user. They start in order: Qwen, then Gemma once Qwen's `/health` answers, then the decision model once Gemma's does. The order matters because GPU1 has only about 235 MiB of slack once all three are loaded. Each service restarts itself if it fails. After a reboot (checked 2026-11-30) all three came up on their own and the firewall stayed on. Hindsight, on the other machine, tests each model when it starts, so these services need to be up first.

### Keys

Each server has its own key, kept in a file only the service user can read:

```bash
install -d -m 700 ~/.config/hindsight
for n in qwen gemma decision; do (umask 077; openssl rand -hex 32 > ~/.config/hindsight/$n.key); done
```

The same values go into Infisical (see [Hindsight settings](#hindsight-settings)). llama-server reads its key from the file (`--api-key-file`), so it never appears in the process list. The decision server is started with `--api-key`, so its service reads the file inside a small shell wrapper, and that key is visible in the process list to anyone logged in to the machine.

### The service files

**Qwen3.6 on port 8001** (`/etc/systemd/system/hindsight-qwen.service`): the experts stay in RAM, the rest goes to the GPUs.

```ini
[Unit]
Description=Hindsight main LLM: Qwen3.6-35B-A3B (llama.cpp, port 8001)
After=network-online.target
Wants=network-online.target

[Service]
User=yizhe
ExecStart=/home/yizhe/llama.cpp/build/bin/llama-server \
  -m /home/yizhe/models/qwen3.6-35b-a3b/Qwen_Qwen3.6-35B-A3B-Q4_K_M.gguf \
  --host 0.0.0.0 --port 8001 -ngl 99 --n-cpu-moe 40 -fit off \
  -c 32768 -t 20 -np 1 --alias qwen3.6-35b-a3b \
  --api-key-file /home/yizhe/.config/hindsight/qwen.key
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
```

**Gemma 4 on port 8002** (`hindsight-gemma.service`): all in VRAM, split 53/47 across the two cards, 16k context. It waits for Qwen.

```ini
[Unit]
Description=Hindsight consolidation LLM: Gemma 4 26B-A4B (llama.cpp, port 8002)
After=network-online.target hindsight-qwen.service
Wants=network-online.target hindsight-qwen.service

[Service]
User=yizhe
TimeoutStartSec=900
ExecStartPre=/bin/sh -c 'until curl -sf http://127.0.0.1:8001/health >/dev/null; do sleep 5; done'
ExecStart=/home/yizhe/llama.cpp/build/bin/llama-server \
  -m /home/yizhe/models/gemma-4-26b-a4b/google_gemma-4-26B-A4B-it-Q4_K_M.gguf \
  --host 0.0.0.0 --port 8002 -ngl 99 -fit off \
  -c 16384 -np 1 -ts 53,47 --alias gemma-4-26b-a4b \
  --api-key-file /home/yizhe/.config/hindsight/gemma.key
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
```

**Decision model on port 8003** (`hindsight-decision.service`): GPU1 only, in its own Python environment. It waits for Gemma. The environment, with Triton's compiler dependency, is set up once:

```bash
python3 -m venv ~/venvs/decide-gpu && source ~/venvs/decide-gpu/bin/activate
# install torch from the CUDA 13.2 index of download.pytorch.org first, then:
pip install hindsight-decision flash-linear-attention
sudo apt install python3.14-dev      # Triton compiles a small helper and needs Python.h
```

```ini
[Unit]
Description=Hindsight decision model: hs-decide-1-flash (port 8003, GPU1)
After=network-online.target hindsight-gemma.service
Wants=network-online.target hindsight-gemma.service

[Service]
User=yizhe
TimeoutStartSec=900
Environment=PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True
Environment=CUDA_DEVICE_ORDER=PCI_BUS_ID
Environment=CUDA_VISIBLE_DEVICES=1
ExecStartPre=/bin/sh -c 'until curl -sf http://127.0.0.1:8002/health >/dev/null; do sleep 5; done'
ExecStart=/bin/sh -c 'exec /home/yizhe/venvs/decide-gpu/bin/hindsight-decision serve /home/yizhe/models/hs-decide-1-flash --engine transformers --host 0.0.0.0 --port 8003 --max-request-tokens 12000 --api-key "$$(cat /home/yizhe/.config/hindsight/decision.key)"'
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
```

Enable and check:

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now hindsight-qwen hindsight-gemma hindsight-decision
systemctl is-active hindsight-qwen hindsight-gemma hindsight-decision
```

Logs are in `journalctl -u hindsight-gemma -f` (and likewise for the others). To restart all three in order:

```bash
sudo systemctl stop hindsight-decision hindsight-gemma hindsight-qwen
sudo systemctl start hindsight-qwen hindsight-gemma hindsight-decision
```

| Flag | What it does here |
|---|---|
| `-ngl 99` | Put every layer on the GPUs |
| `--n-cpu-moe 40` | Keep the expert weights of all 40 layers in system RAM (Qwen only) |
| `-fit off` | Turn off llama.cpp's automatic memory fitting, so the placement is exactly what is requested |
| `-c` | Context size. Gemma was cut from 32768 to 16384 to free VRAM for the decision model |
| `-np 1` | One request at a time |
| `-t 20` | 20 CPU threads, for the experts that run on the CPU |
| `-ts 53,47` | Split Gemma's layers 53/47 between GPU0 and GPU1 |
| `--alias`, `--api-key-file` | The model name Hindsight asks for, and the file holding the key it must send |

`CUDA_VISIBLE_DEVICES=1` with `CUDA_DEVICE_ORDER=PCI_BUS_ID` is the only way to choose the GPU for the decision model; the server has no flag for it. Without `python3.14-dev` it prints `Python.h: No such file or directory` and the speed-up library is not actually used. The first request after a restart took about 55 seconds the one time it was measured, while Triton compiled its kernels. `--max-request-tokens 12000` is above the largest request seen (about 8,300 tokens); a larger one is refused and Hindsight sends that fact to the consolidation model instead.

Both llama.cpp models "think" by default and use a whole token budget before answering, so Hindsight is told to switch thinking off through an extra request body (see [Hindsight settings](#hindsight-settings)).

## Firewall

`ufw` allows SSH and the three model ports from the LAN only. The SSH rule goes in before the firewall is switched on:

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from <LAN_SUBNET> to any port 22 proto tcp
sudo ufw allow from <LAN_SUBNET> to any port 8001:8003 proto tcp
sudo ufw enable
sudo ufw status numbered
```

## Memory budget

Each 3060 shows about 11,913 MiB usable, not 12,288, because the driver keeps about 375 MiB.

| Process | GPU0 | GPU1 |
|---|---|---|
| Gemma (`-c 16384 -ts 53,47`) | 9,758 MiB | 7,848 MiB |
| Qwen (attention and the rest, experts in RAM) | 1,436 MiB | 1,660 MiB |
| Decision model | none | the remainder |
| Free under full load | about 662 MiB | about 235 MiB |

Qwen also holds about 20 GiB of system RAM for its experts (memory-mapped), and Gemma about 1.5 GiB. GPU1's margin is thin: it held through a full ten-note run with no out-of-memory error, but a longer prompt has no slack.

```bash
curl http://<AI_SERVER_HOST>:8001/health          # {"status":"ok"}, no key needed
curl http://<AI_SERVER_HOST>:8001/v1/models       # shows the served model name
```

## Hindsight settings

The values that point Hindsight at these three servers. They are Infisical values (or `.env` for a local run); the [compose file](../docker-compose.yml) fixes none of them. `<AI_SERVER_HOST>` is the AI server's address, and each key is the one that server was started with.

| Variable | Value |
|---|---|
| `HINDSIGHT_LLM_PROVIDER` | `openai` |
| `HINDSIGHT_LLM_BASE_URL` | `http://<AI_SERVER_HOST>:8001/v1` |
| `HINDSIGHT_LLM_MODEL` | `qwen3.6-35b-a3b` |
| `HINDSIGHT_LLM_API_KEY` | `<QWEN_KEY>` |
| `HINDSIGHT_LLM_EXTRA_BODY` | `{"chat_template_kwargs":{"enable_thinking":false}}` |
| `HINDSIGHT_CONSOLIDATION_LLM_PROVIDER` | `openai` |
| `HINDSIGHT_CONSOLIDATION_LLM_BASE_URL` | `http://<AI_SERVER_HOST>:8002/v1` |
| `HINDSIGHT_CONSOLIDATION_LLM_MODEL` | `gemma-4-26b-a4b` |
| `HINDSIGHT_CONSOLIDATION_LLM_API_KEY` | `<GEMMA_KEY>` |
| `HINDSIGHT_CONSOLIDATION_LLM_EXTRA_BODY` | `{"chat_template_kwargs":{"enable_thinking":false}}` |
| `HINDSIGHT_API_DECISION_MODEL_PROVIDER` (optional) | `hindsight` |
| `HINDSIGHT_API_DECISION_MODEL_BASE_URL` (optional) | `http://<AI_SERVER_HOST>:8003` |
| `HINDSIGHT_API_DECISION_MODEL_MODEL` (optional) | `hs-decide-1-flash` |
| `HINDSIGHT_API_DECISION_MODEL_API_KEY` (optional) | `<DECISION_KEY>` |

The model names are the `--alias` values the servers were started with. The decision model is on only when all four of its variables are set. The concurrency limits (`HINDSIGHT_API_LLM_MAX_CONCURRENT` and friends) are tuning for these slow local models and stay in the compose file.

## Bank settings

How the two banks are configured, set with `PATCH /v1/default/banks/{id}/config` (body `{"updates": {...}}`). Most of these choices keep work off Qwen, the slow model on this build. Which bank is which, and how a client picks one, is in the [service README](../README.md#banks).

### Missions

`retain_mission`, `personal`:

> This bank is the owner's own long-term memory, written to by any AI agent they use. Keep what will matter later: decisions and the reasons for them, preferences and ways of working, how their projects, servers and tools are set up, problems and how they were fixed, plans, and where each piece of work stands.
>
> Keep identifiers verbatim, because they are how this bank is searched: commit hashes, ticket and log IDs, URLs, file paths, exact commands, config keys, version numbers and dates. One claim per fact.
>
> Mark how sure each fact is: decided by the owner or only suggested by an agent; done, committed, deployed or verified, or only planned. Never turn a suggestion or a plan into a decision, and never assume the owner agreed. When a later decision replaces an earlier one, record the new one and what it replaced.
>
> For a problem that was solved, keep what triggered it, the symptom, the cause if known, what did not work, the fix, and how it was checked. Scope it to the project, machine, tool or version; do not turn a local quirk into a general rule.
>
> Never store personal data or secrets as values: no passwords, API keys, tokens, account or card numbers, ID numbers, email addresses, phone numbers, home addresses, health or money details. Never store facts about other people (colleagues, clients, candidates, family); mention them only by role when a decision needs it. When such a thing matters, store only a reference to where it lives (a file path, URL, ticket or log ID, or the name of the secret in the secret manager), never the value itself. Never store pasted code, logs or command output: store the conclusion and a pointer to the source (commit, file, log ID).

`retain_mission`, `<work-bank>`: the same, except for two parts. Its first paragraph reads "This bank is the owner's memory of their job at <employer>, written to by any AI agent they use for that work. Keep what will matter later: how their work systems, projects and processes are set up, decisions and the reasons for them, conventions, problems and how they were fixed, their tasks and where each stands." Before the last paragraph it adds "Never store company-confidential content itself (customer or candidate records, contracts, prices, internal figures): store a reference to it."

`reflect_mission`, `personal`: "You are the owner's long-term personal memory, answering the owner or one of their agents. Ground every answer in stored memories; when one decision replaced another, give the newest and say it replaced the old one. Say plainly when memory does not know or when memories conflict. Give references (IDs, URLs, file paths) instead of reconstructing personal data or secrets." The `<work-bank>` mission is the same, but it opens with "You are the owner's work memory for their job at <employer>" and its references are "ticket IDs, URLs, document links".

Why the missions read this way:

- **References, not values.** There is always a way to point to sensitive data (an ID, a URL, a secret's name), so the value itself never needs to be stored.
- **Decided versus only suggested.** Many agents write to these banks. Without this, one agent's idea comes back later as the owner's decision.
- **No "work does not belong here" line in `personal`.** The URL already routes work to `<work-bank>`. That line could only make the extractor drop things that are the owner's own.

### Settings

| Setting | Value | Why |
|---|---|---|
| `disposition_skepticism` / `_literalism` / `_empathy` | 4 / 4 / 2 | Agents sometimes store guesses, so reflect leans towards checked facts and exact decided values. These only affect reflect. |
| `retain_extraction_mode` | `concise` | Fewest facts, so the least Qwen time. |
| `retain_custom_instructions` | unset | It only works in `custom` mode, which replaces the built-in extraction rules. |
| `retain_chunk_size` | `6000` (default `3000`) | Half as many Qwen calls on a long transcript. Each call also carries a fixed extraction prompt of a few thousand tokens. |
| `retain_strategies` / `retain_default_strategy` | `{"general": {"retain_extraction_mode": "concise"}}` / `general` | The coding-agents plugin sets a default strategy only when the bank lacks one. Without this, the plugin's `git` strategy, with its commit-message mission, would become the default for every writer, including non-Claude agents. |
| `entity_labels` | `personal`: an `area` group (`multi-values`, `tag: true`) with the values coding, self-hosting, ai-tools, trading, finance, health, learning and life-admin. `<work-bank>`: none yet. | Lets recall filter by area, and lets a bank be split by tag later. |
| `observations_mission` | unset | Setting it replaces the built-in consolidation rules completely. |
| `enable_observations` / `enable_auto_consolidation` | on / on | They run on Gemma, which is fast. Pages are built from observations. |
| `page_default_trigger` | `{"refresh_after_consolidation": false, "refresh_cron": "17 20 * * *"}`; for `<work-bank>`, `"47 20 * * *"` | Pages refresh once a day at 04:17 and 04:47 Singapore time, not after every consolidation. See below. |
| `mental_model_min_refresh_interval_seconds` | `21600` (default `0`) | A burst of automatic triggers folds into one refresh every 6 hours at most. |
| `memory_defense` | `{"enabled": true, "default_action": "allow", "rules": [{"on": "sensitive_data", "action": "redact"}]}` | 45 regexes, no LLM cost. Any secret or ID that slips past the mission is stored as `[REDACTED:type]`. |
| `default_timezone` | `Asia/Singapore` | Memory dates are written in local time. |
| `mission`, `background`, `disposition` on the bank | empty | Deprecated in 1.3.0. `reflect_mission` and the `disposition_*` config fields replace them. |

**Why pages refresh once a day.** With page refresh after every consolidation, the refreshes looped. Each one ran reflect on Qwen, hit `HINDSIGHT_API_REFLECT_WALL_TIMEOUT` (300 s, which also bounds a refresh) and was retried, and Qwen did nothing else in the meantime. A failed refresh is retried, then the page's automatic triggers pause until a refresh succeeds. The minimum interval counts from the last *successful* refresh, so it does not slow the retries. What helps is refreshing less often, which the daily cron does, and refreshes that finish in time. The Claude Code plugin's own page schedule is set to match; see the [service README](../README.md#claude-code-memory-automatic).

## Connecting a client

The MCP test used Hindsight's plain HTTP route, one bank per URL, against a throwaway stack (loopback only, no authentication). A project `.mcp.json` in the working folder, equivalent to `claude mcp add --transport http hindsight <url>`:

```json
{
  "mcpServers": {
    "hindsight": { "type": "http", "url": "http://localhost:8888/mcp/<bank>/" }
  }
}
```

Hindsight 1.3.0 offered 36 tools through it. For the real service, use its HTTPS address and bearer-key header from the [service README](../README.md#connecting-a-client). The hooks-based Claude Code memory package described there was not part of this test.

## Measured

One run each, so read differences of a few percent as noise. Test data was ten dated notes about a made-up person.

**Single stream, everything in VRAM** (`llama-bench`):

| Model | Prompt, 4,096 tokens | Generate |
|---|---:|---:|
| Qwen3.6-35B-A3B | 3,719 t/s | 101 t/s |
| Gemma 4 26B-A4B | 2,942 t/s | 84 t/s |

With Qwen's experts in RAM, Qwen generates about 30 t/s, and running both models at once costs each about 10 to 15%.

**The ten notes, with the decision model on the CPU, off, and on GPU1:**

| | On CPU | Off | On GPU1 |
|---|---|---|---|
| Retain, 10 notes | 589 s | 642 s | 759 s |
| Consolidation done, after start | 1,482 s | 705 s | 845 s (86 s after the last note) |
| Time in the decision model | 881 s (about 24 s per call) | none | 67 s (about 1.45 s per call) |

`flash-linear-attention` took a GPU call from 1.3 to 1.6 s down to about 0.75 s. Through MCP (retain, recall, reflect from Claude Code against a fresh bank) every answer was right, including a fact that had changed; recall took about 1.2 s and reflect 44 s.

**Quality did not clearly change.** With the decision model on the CPU, off, and on the GPU, the same problems remained: stale headlines (an observation still led with "uses DuckDB" after the move to Postgres), a few unrelated facts glued together, and some facts saying "the user" instead of the person's name. No benefit from the decision model is established on these notes; Hindsight's leaderboard reports a gain (66% to 82% on consolidation) that a ten-note test neither confirms nor refutes.

## Possible improvements

**Pin Qwen to one GPU** (done, with measured results, in [build 01](hindsight-server-build-01.md)). Qwen's GPU part (about 3 GiB) fits on a single card. Pinning it would save one CUDA context (an estimated 0.2 to 0.5 GiB) and make its placement independent of start order. It would not change speed. The memory has to be rebalanced, because Gemma's split is fixed: Qwen goes to GPU1, together with the decision model (the only consumer that grows at run time), and Gemma's `-ts` moves from `53,47` to about `62,38`. That should leave roughly 450 MiB free on GPU0 and 700 MiB on GPU1, instead of 587 and 235. All of these sizes are estimates until measured. One change at a time:

1. Stop the decision model, then add a drop-in for Qwen with `sudo systemctl edit hindsight-qwen`:

   ```ini
   [Service]
   Environment=CUDA_DEVICE_ORDER=PCI_BUS_ID
   Environment=CUDA_VISIBLE_DEVICES=1
   ```

2. Restart Qwen and read its memory with `nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv`. Continue only if it is at least 150 MiB below 3,096 MiB.
3. Change Gemma's `-ts` to about `62,38` and restart it, start the decision model, then repeat the ten-note load while sampling `nvidia-smi`. Keep the change only if GPU1's lowest free memory is clearly above 235 MiB.

To roll back: `sudo systemctl revert hindsight-qwen`, restore Gemma's `-ts 53,47`, and restart both.

**Run page refreshes on Gemma.** `HINDSIGHT_API_MENTAL_MODEL_REFRESH_LLM_*` (server env, falls back to `REFLECT_LLM_*`) could move refreshes off Qwen. No benchmark here covers it, and Gemma's 16k context may be too small for a large page.

## Not done yet

- The real deployment starts from a fresh database. Hindsight 1.3.0 started on a volume that holds 1.0.0 data would migrate it in place, which was never tried: this build was tested on a throwaway 1.3.0 database.
- Thinking-on was only tried at a 6,000-token cap, never at Hindsight's real 16,000-token retain budget.

## Troubleshooting

### Hindsight cannot reach the AI server

**Symptom.** Retain, reflect or consolidation fail with `ConnectionTimeoutError: Connection timeout to host http://<AI_SERVER_HOST>:800x/...`, and `curl` from the Hindsight host fails too, with no HTTP status (`000`, or `Couldn't connect to server`).

**Likely causes**, from most to least common:

- The AI server is off or still booting, or one of the three model services is down.
- The AI server's address changed (DHCP), so `<AI_SERVER_HOST>` in the Hindsight settings is stale.
- The firewall on the AI server does not allow the Hindsight host's subnet (see [Firewall](#firewall)).
- A Docker network on the Hindsight host uses the same address range as the LAN. Each Compose stack gets its own private network, and Docker hands out `172.` ranges first. Once those run out, after many stacks have been started, it moves on to `192.168.x.0/20` ranges, which can cover the LAN. The host then sends traffic for `<AI_SERVER_HOST>` into that Docker network instead of out to the LAN.

**How to tell which.** On the Hindsight host:

```bash
curl -sS -m 5 http://<AI_SERVER_HOST>:8001/health   # {"status":"ok"} when all is well
ip route get <AI_SERVER_HOST>                         # should name the LAN interface (eth0 under WSL2)
```

If `ip route get` names a `br-<id>` interface, it is the Docker clash; `docker network ls --no-trunc | grep <id>` names the stack that owns it. If the route is fine, check the AI server itself: `systemctl status hindsight-qwen hindsight-gemma hindsight-decision` and `curl http://127.0.0.1:8001/health` there.

### 2026-12-06: Tradecraft's Docker network covered the LAN

Every model call failed although the AI server was up and reachable over SSH from another machine. On the Hindsight host (Docker Engine inside the WSL2 Ubuntu), `ip neigh` showed the AI server's address on `br-0007ed2eac62`, which `docker network inspect` named as `tradecraft_default` with a `192.168.0.0/20` range. Tradecraft's compose files set only ports; Docker chose the range because its `172.` ranges had run out.

The fix, on the Hindsight host:

```bash
# 1. Make Docker use only 172. ranges (merge into daemon.json if it already holds settings)
echo '{ "default-address-pools": [ { "base": "172.17.0.0/12", "size": 24 } ] }' | sudo tee /etc/docker/daemon.json
sudo systemctl restart docker

# 2. Remove Tradecraft and its network; no -v, so its database volume stays
docker compose -p tradecraft down
```

Then Tradecraft was redeployed with Actions, "Deploy App - Tradecraft", Run workflow, which supplies its secrets and gives it a new `172.` range. A bare `docker compose up -d` in the repo folder would fail on the required secrets or start the dev override. Hindsight retries by itself and needed no restart.
