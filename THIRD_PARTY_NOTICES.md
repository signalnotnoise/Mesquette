# Third-party notices

Mesquette is MIT licensed (see [LICENSE](LICENSE)). It builds on the
following third-party work; model weights are not stored in this repository
and are redistributed under their original licenses.

## FLiTo (Mac research configuration)

[FLiToRuntime](https://github.com/signalnotnoise/flito-mlx-swift) is MIT licensed, copyright (c) 2026 Ismael Alex Otero. The MLX conversion at [signalNotNoise/flito-mlx](https://huggingface.co/signalNotNoise/flito-mlx/tree/dc4841fca79dfea4784e8bdd593f6136f004be81) of [Apple FLiTo](https://huggingface.co/apple/FLiTo) includes repacked generator, conditioning and decoder tensors. The weights are excluded from source control and distribution builds.

Apple Machine Learning Research Model is licensed under the Apple Machine Learning Research Model License Agreement.

The downloaded conversion includes the Apple license, NOTICE, DINOv2 Apache 2.0 terms and TRELLIS MIT terms. See the conversion README and accompanying license files in the Hugging Face repository.

## Shap-E (model architecture and weights)

Copyright (c) 2023 OpenAI. MIT License.
<https://github.com/openai/shap-e>

Mesquette runs Shap-E `text300m` / `image300m` weights converted for MLX,
published at [signalNotNoise/shap-e-mlx](https://huggingface.co/signalNotNoise/shap-e-mlx)
v0.1.0 (revision `d71f70a09b9c03535188d006a719edda5c19a6eb`). The
conversion is performed by scripts in the companion
[apple-mlx-foundations](https://github.com/signalnotnoise/apple-mlx-foundations)
repository; converted tensors remain OpenAI's weights under the MIT terms
above.

## TripoSR (optional image-to-3D backend)

Copyright (c) 2024 Stability AI and TripoSR contributors. MIT License.
<https://github.com/VAST-AI-Research/TripoSR>

TripoSR weights converted for MLX/Swift are published at
[signalNotNoise/triposr-mlx](https://huggingface.co/signalNotNoise/triposr-mlx)
(revision `17a0c5286e2b2bb6fc9e3654ca31cfc9dc4b2041`); the loaded file is
`triposr_swift_ready.safetensors`. The Swift port lives in the
`signalnotnoise/TripoSR` and published as the standalone
[triposr-mlx-swift](https://github.com/signalnotnoise/triposr-mlx-swift)
package; Mesquette consumes it through
[mlx-3d-runtime-swift](https://github.com/signalnotnoise/mlx-3d-runtime-swift).

## CLIP ViT-L/14 (text/image embeddings)

Copyright (c) 2021 OpenAI. MIT License.
<https://github.com/openai/CLIP>

## MLX and mlx-swift

Copyright © 2023-2024 Apple Inc. MIT License.
<https://github.com/ml-explore/mlx-swift>

## swift-numerics

Copyright © 2019-2020 Apple Inc. Apache License 2.0.
<https://github.com/apple/swift-numerics>

## ShapERuntime (companion package)

The Swift/MLX Shap-E inference runtime is the standalone
[shap-e-mlx-swift](https://github.com/signalnotnoise/shap-e-mlx-swift)
package (MIT, signalnotnoise), consumed here together with
[mlx-3d-runtime-swift](https://github.com/signalnotnoise/mlx-3d-runtime-swift),
the unified generation session over it and TripoSR. It is a port of OpenAI's
reference implementation (see Shap-E above).
