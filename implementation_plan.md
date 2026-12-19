# ShapERuntime lazy loading — as-built record (supersedes the original plan)

Validated 2026-11-25 against `ShapERuntime` at apple-mlx-foundations
`3de8228` and Mesquette callers at `3be879a`. The original plan in this file
(lazy computed getters with `fatalError`, locked pipeline switching with
retained component tuples) was **never implemented and is rejected** — do
not revive it. This document records what shipped instead and why.

## Problem (unchanged from the original plan)

Eagerly loading both pipelines at init costs ~4.8 GB and risks MLX
allocation failure during launch, especially on iOS/visionOS.

## What shipped

- **Throwing init, text pipeline only.** Tokenizer, CLIP text embedder,
  transformer, denoiser, projector, and renderer are `public let`s built
  with `try` in `init` (~2.5 GB resident). Errors propagate; the caller
  (`ShapERuntimeStore`) clears its epoch-guarded load task so retry works.
- **Lazy image pipeline, load-once.** `clip_vision` + `image300m` (~2.3 GB)
  load on first `generate(image:)` via throwing `ensureImagePipeline()`
  under an `NSLock`; components are immutable after load.
- **No unloading.** After first image generation both pipelines stay
  resident (~4.8 GB peak). Deferred loading is achieved; dynamic
  unloading is not.

## Rejected designs (do not reintroduce)

- **Lazy getters that `fatalError` on load failure** — missing/corrupt
  weights would terminate the app and bypass error reporting and retry.
- **Locked prepare + retained component tuples** — retaining tuples across
  a generate keeps the outgoing pipeline resident through overlapping
  `@concurrent` calls and lets `Memory.clearCache()` fight in-flight
  tensors. Serialization belongs to the caller/store layer (Mesquette
  single-flights generation), not component hand-off.

## If true unloading is ever needed

Do it at the store layer: drop and recreate the runtime between
generations, accepting reload latency, with the memory gate measured on
the tightest target (iOS) first. Do not add per-component lifetime
management inside `ShapERuntime`.

## Verification references

- Package suite at the pinned revision: 36 executed, 3 skipped, 0 failures.
- Mesquette-side error/retry behavior is exercised via
  `ShapERuntimeStore` (failed load clears, next Generate retries).
