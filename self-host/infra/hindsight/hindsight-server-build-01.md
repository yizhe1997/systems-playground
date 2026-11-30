# Hindsight server build 01

This is build 01 of my Hindsight server. It is almost identical to [build 00](hindsight-server-build-00.md): the same hardware, driver, models, services, firewall and Hindsight settings. One thing changed: Qwen is pinned to GPU1, and Gemma's split moved from 53/47 to 62/38. That raised the free memory on GPU1 under full load from about 235 MiB to about 913 MiB, at no cost in speed. Everything not listed here is as in build 00. Written 2026-11-30; the numbers were measured on this build.

## Contents

- [What changed](#what-changed)
- [Why Qwen is pinned to GPU1](#why-qwen-is-pinned-to-gpu1)
- [Applying the change](#applying-the-change)
- [Memory budget](#memory-budget)
- [Measured](#measured)
- [Rolling back to build 00](#rolling-back-to-build-00)
- [Possible improvements](#possible-improvements)

![Hindsight server build 01](hindsight-server-build-01.svg)

## What changed

| | Build 00 | Build 01 |
|---|---|---|
| Qwen | Spread over both GPUs by llama.cpp's default (1,436 + 1,660 MiB, later 1,542 + 1,482 MiB) | **GPU1 only**, 2,850 MiB |
| Gemma | `-ts 53,47`: 9,758 MiB on GPU0, 7,848 MiB on GPU1 | **`-ts 62,38`**: 11,378 MiB on GPU0, 6,228 MiB on GPU1 |
| Decision model | GPU1 | GPU1 (unchanged) |
| Lowest free VRAM under full load | GPU0 about 587 MiB, GPU1 about 235 MiB | GPU0 about 484 MiB, **GPU1 about 913 MiB** |
| Qwen speed | 32.4 tokens/s generation, about 280 tokens/s prompt | The same |

## Why Qwen is pinned to GPU1

By default llama.cpp splits a model by whole layers across every visible GPU, in proportion to the free VRAM at the moment it loads. Each layer's attention, norms, shared experts and KV cache follow that layer onto its GPU. `--n-cpu-moe` only moves the routed-expert tensors to RAM; it does not change which GPU a layer belongs to, so Qwen's roughly 3 GiB ended up spread over both cards, in a split that changed between boots. Its GPU part fits on one card, so it is now pinned to GPU1 with `CUDA_VISIBLE_DEVICES=1`. That saves one CUDA context (3,024 MiB before, 2,850 MiB after, about 175 MiB less), makes the placement the same on every boot, and leaves the speed unchanged, because Qwen's decoding is limited by RAM bandwidth, not by where its layers sit. Pinning put about 1.5 GiB more on GPU1, so Gemma's split was changed to keep room there for the decision model. This comes from reading llama.cpp's source at the installed build and from the measurements below.

## Applying the change

Two edits on the AI server, then a restart in order. Stop the decision model first, since GPU1 cannot hold it and Qwen's load together until Gemma has moved.

1. Add a drop-in for Qwen, `/etc/systemd/system/hindsight-qwen.service.d/pin-gpu1.conf`:

   ```ini
   [Service]
   Environment=CUDA_DEVICE_ORDER=PCI_BUS_ID
   Environment=CUDA_VISIBLE_DEVICES=1
   ```

2. In `/etc/systemd/system/hindsight-gemma.service`, change `-ts 53,47` to `-ts 62,38`.
3. Apply:

   ```bash
   sudo systemctl stop hindsight-decision
   sudo systemctl daemon-reload
   sudo systemctl restart hindsight-qwen
   sudo systemctl restart hindsight-gemma
   sudo systemctl start hindsight-decision
   ```

4. Check where everything sits. Qwen should appear under GPU1's bus id (`04:00.0`) only:

   ```bash
   nvidia-smi --query-compute-apps=gpu_bus_id,pid,process_name,used_memory --format=csv
   nvidia-smi --query-gpu=index,memory.used,memory.free --format=csv
   ```

Both changes are saved on disk and survive a reboot. Checked on 2026-11-30: all three services came up on their own, Qwen sat only on GPU1 at 2,826 MiB, Gemma at 11,378 and 6,228 MiB, and the free memory before any request was 514 MiB on GPU0 and 1,279 MiB on GPU1. The other service files are exactly as in build 00.

## Memory budget

| Process | GPU0 | GPU1 |
|---|---|---|
| Gemma (`-c 16384 -ts 62,38`) | 11,378 MiB | 6,228 MiB |
| Qwen (pinned to GPU1, experts in RAM) | none | 2,850 MiB |
| Decision model | none | about 1,560 MiB at idle, about 1,900 MiB under load |
| Free under full load | about 484 MiB | about 913 MiB |

Qwen still holds about 20 GiB of system RAM for its experts, and Gemma about 1.5 GiB. Gemma's memory is fixed when it starts, so GPU0's margin does not shrink during use; GPU1 is the card that moves, because the decision model grows as it handles longer inputs. One Gemma layer is about 540 MiB, so `62,38` is the right setting: moving a layer back to GPU1 would leave it with about 110 MiB.

## Measured

One run each, so read differences of a few percent as noise.

**Qwen's speed**, on a 1,834-token prompt with 256 tokens back, three runs each:

| | Prompt reading | Generation |
|---|---|---|
| Build 00 (both GPUs) | 279.6 / 281.6 / 281.5 tokens/s | 32.34 / 32.46 / 32.46 tokens/s |
| Build 01 (GPU1 only) | 278.4 / 283.3 / 283.3 tokens/s | 32.47 / 32.51 / 32.53 tokens/s |

**The load test** (nine dated notes about a made-up person, retained one after another, then consolidation): retain took 524 s (46 to 75 s per note) and consolidation finished 121 s after the last note. There were 33 decision-model calls with a median of 0.87 s and a largest input of 8,269 tokens, and no errors or timeouts in Hindsight's log. The lowest free VRAM during the run was 484 MiB on GPU0 and 913 MiB on GPU1. No decision-model call took longer than 4.7 s, including the first after a restart, so Triton's compiled kernels seem to be cached on disk.

## Rolling back to build 00

```bash
sudo rm /etc/systemd/system/hindsight-qwen.service.d/pin-gpu1.conf
sudo sed -i 's/-ts 62,38/-ts 53,47/' /etc/systemd/system/hindsight-gemma.service
sudo systemctl daemon-reload
sudo systemctl stop hindsight-decision hindsight-gemma hindsight-qwen
sudo systemctl start hindsight-qwen hindsight-gemma hindsight-decision
```

## Possible improvements

- **A GPU cache for Qwen's experts.** This build of llama.cpp has `--moe-cache-mib`, a cache in VRAM for the expert weights that live in RAM. It might speed up Qwen's decoding, but it would use the spare VRAM on GPU1 that the decision model needs for its margin. Not tried.
- **Peer access in llama.cpp.** Setting `GGML_CUDA_P2P=1` in the services would let them use the patched P2P driver. Nothing suggests a gain with the layer split, and llama.cpp's docs warn that peer access can be unstable with the IOMMU on, as it is here. Not tried.

The open items from build 00 (starting the real database fresh, and thinking-on at Hindsight's real retain budget) are unchanged.
