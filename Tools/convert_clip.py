"""Export the CLIP image encoder to Core ML and precompute nest-name text embeddings.

Outputs (written next to the app sources):
  Models/clip_vision.mlpackage          image -> 512-d unit-length embedding (8-bit weights)
  PhotoClassifier/NestVocabulary.json   candidate nest names
  PhotoClassifier/NestVocabulary.bin    Float32 [count x 512] unit-length text embeddings

Differences from the original export:
  * CLIP mean/std normalisation is baked into the model (it was missing before).
  * The visual projection is applied, so image and text embeddings share a space.
    That is what makes automatic naming possible.
  * Output is L2-normalised, and weights are palettised to 8 bits (half the size).

Run with:  python Tools/convert_clip.py                     (torch 2.2, transformers 4.44, coremltools 8)
           python Tools/convert_clip.py --vocabulary-only   after editing nest_vocabulary.py
"""

import json
import os
import struct
import sys

import numpy as np
import torch
import coremltools as ct
import coremltools.optimize.coreml as cto
from transformers import CLIPModel, CLIPTokenizer

from nest_vocabulary import VOCABULARY, TEMPLATES

MODEL_ID = "openai/clip-vit-base-patch32"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MODEL_OUT = os.path.join(ROOT, "Models", "clip_vision.mlpackage")
VOCAB_JSON = os.path.join(ROOT, "PhotoClassifier", "NestVocabulary.json")
VOCAB_BIN = os.path.join(ROOT, "PhotoClassifier", "NestVocabulary.bin")

MEAN = [0.48145466, 0.4578275, 0.40821073]
STD = [0.26862954, 0.26130258, 0.27577711]


class ImageEncoder(torch.nn.Module):
    """Pixels in [0, 1] -> unit-length CLIP image embedding."""

    def __init__(self, clip):
        super().__init__()
        self.vision = clip.vision_model
        self.projection = clip.visual_projection
        self.register_buffer("mean", torch.tensor(MEAN).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor(STD).view(1, 3, 1, 1))

    def forward(self, x):
        x = (x - self.mean) / self.std
        pooled = self.vision(pixel_values=x).pooler_output
        emb = self.projection(pooled)
        return emb / emb.norm(dim=-1, keepdim=True)


def export_image_encoder(clip):
    encoder = ImageEncoder(clip).eval()
    example = torch.rand(1, 3, 224, 224)
    traced = torch.jit.trace(encoder, example)
    mlmodel = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=example.shape, scale=1 / 255.0,
                             color_layout=ct.colorlayout.RGB)],
        outputs=[ct.TensorType(name="embedding")],
        convert_to="mlprogram",
        # FLOAT32 on purpose. A FLOAT16 build is what Core ML makes by default and it can use
        # the Neural Engine, but the iOS simulator on Intel Macs computes it incorrectly
        # (embeddings come out unrelated to the image). FLOAT32 is right everywhere. If you
        # switch to FLOAT16 for speed, verify nests on a real device first.
        compute_precision=ct.precision.FLOAT32,
        minimum_deployment_target=ct.target.iOS17,
    )
    # 8-bit palettisation halves the download (168 MB -> 84 MB). Measured on 1,185 test
    # photos: mean cosine 0.9992 against the uncompressed model, identical clustering.
    # This step takes roughly ten minutes on a laptop.
    mlmodel = cto.palettize_weights(mlmodel, cto.OptimizationConfig(
        global_config=cto.OpPalettizerConfig(mode="kmeans", nbits=8, weight_threshold=2048)))
    mlmodel.short_description = "CLIP ViT-B/32 image encoder (projected, L2-normalised, 8-bit palettised)"
    mlmodel.license = "MIT (OpenAI CLIP)"
    mlmodel.version = "2"
    if os.path.exists(MODEL_OUT):
        import shutil
        shutil.rmtree(MODEL_OUT)
    mlmodel.save(MODEL_OUT)
    return encoder, mlmodel


def export_vocabulary(clip, tokenizer):
    names, vectors = [], []
    with torch.no_grad():
        for entry in VOCABULARY:
            prompts = [t.format(p) for p in entry["prompts"] for t in TEMPLATES]
            tokens = tokenizer(prompts, padding=True, return_tensors="pt")
            emb = clip.get_text_features(**tokens)
            emb = emb / emb.norm(dim=-1, keepdim=True)
            mean = emb.mean(dim=0)
            mean = mean / mean.norm()
            names.append(entry["name"])
            vectors.append(mean.numpy().astype(np.float32))
    matrix = np.stack(vectors)
    with open(VOCAB_JSON, "w") as f:
        json.dump({"version": 2, "dimension": int(matrix.shape[1]), "names": names}, f, indent=1)
    with open(VOCAB_BIN, "wb") as f:
        f.write(matrix.tobytes())
    return names, matrix


def main():
    clip = CLIPModel.from_pretrained(MODEL_ID).eval()
    tokenizer = CLIPTokenizer.from_pretrained(MODEL_ID)
    if "--vocabulary-only" in sys.argv:
        # Names changed but the model did not: seconds instead of minutes.
        names, matrix = export_vocabulary(clip, tokenizer)
        print(f"labels -> {len(names)} names, matrix {matrix.shape}")
        return
    encoder, mlmodel = export_image_encoder(clip)
    names, matrix = export_vocabulary(clip, tokenizer)
    print(f"model  -> {MODEL_OUT}")
    print(f"labels -> {len(names)} names, matrix {matrix.shape}")

    # Parity check: Core ML output vs. PyTorch on random inputs.
    from PIL import Image
    rng = np.random.default_rng(0)
    worst = 1.0
    for _ in range(4):
        pixels = rng.integers(0, 256, size=(224, 224, 3), dtype=np.uint8)
        with torch.no_grad():
            ref = encoder(torch.from_numpy(pixels).permute(2, 0, 1)[None].float() / 255.0)[0].numpy()
        out = mlmodel.predict({"image": Image.fromarray(pixels)})["embedding"][0]
        worst = min(worst, float(np.dot(ref, out) / (np.linalg.norm(ref) * np.linalg.norm(out))))
    print(f"parity -> worst cosine vs PyTorch: {worst:.5f}")
    if worst < 0.97:
        sys.exit("Core ML output drifted from PyTorch")


if __name__ == "__main__":
    main()
