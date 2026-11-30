#!/usr/bin/env python3
"""Builds AI Denoise's Core ML model (RAW-316) from NAFNet's SIDD weights.

The app downloads the result from the `models-nafnet-sidd-32-v1` release (`Denoise-NAFNet-SIDD-32-v1.zip`, checked
against `PLDenoiseModelSHA256` in Config/Info.plist). To make it again:

    git clone https://github.com/megvii-research/NAFNet.git     # MIT; built from 2b4af71
    # NAFNet-SIDD-width32.pth from the README's Google Drive link (SHA-256 89c70e80...26f4)
    uv venv -p 3.12 venv && uv pip install -p venv/bin/python torch==2.7.0 coremltools numpy
    venv/bin/python Scripts/convert-denoise-model.py NAFNet NAFNet-SIDD-width32.pth out

It writes out/Denoise.mlpackage, compiles it to out/Denoise.mlmodelc, zips that with NAFNet's license, and prints the
zip's SHA-256. Python 3.14 doesn't work: coremltools has no native build for it yet.
"""
import hashlib
import shutil
import subprocess
import sys
from pathlib import Path

import numpy as np
import torch
import coremltools as ct

TILE = 512


def load_nafnet(repo: Path, weights: Path):
    archs = repo / "basicsr" / "models" / "archs"
    # Import the architecture without basicsr's package (which pulls in OpenCV and more).
    work = Path(sys.argv[3]) / "arch"
    work.mkdir(parents=True, exist_ok=True)
    shutil.copy(archs / "local_arch.py", work)
    (work / "arch_util.py").write_text(
        (archs / "arch_util.py").read_text().replace("from basicsr.utils import get_root_logger", "get_root_logger = None"))
    (work / "NAFNet_arch.py").write_text(
        (archs / "NAFNet_arch.py").read_text()
        .replace("from basicsr.models.archs.arch_util", "from arch_util")
        .replace("from basicsr.models.archs.local_arch", "from local_arch"))
    sys.path.insert(0, str(work))
    import arch_util
    from NAFNet_arch import NAFNet

    def layer_norm(self, x):
        # The same channel LayerNorm as NAFNet's LayerNormFunction, in plain ops so it traces.
        mu = x.mean(1, keepdim=True)
        var = (x - mu).pow(2).mean(1, keepdim=True)
        y = (x - mu) / (var + self.eps).sqrt()
        return self.weight.view(1, -1, 1, 1) * y + self.bias.view(1, -1, 1, 1)

    def forward(self, inp):
        # NAFNet.forward without its padding and final crop (tiles are a multiple of 16), which don't trace.
        x = self.intro(inp)
        encs = []
        for encoder, down in zip(self.encoders, self.downs):
            x = encoder(x)
            encs.append(x)
            x = down(x)
        x = self.middle_blks(x)
        for decoder, up, skip in zip(self.decoders, self.ups, encs[::-1]):
            x = decoder(up(x) + skip)
        return self.ending(x) + inp

    arch_util.LayerNorm2d.forward = layer_norm
    NAFNet.forward = forward
    net = NAFNet(img_channel=3, width=32, middle_blk_num=12, enc_blk_nums=[2, 2, 4, 8], dec_blk_nums=[2, 2, 2, 2])
    state = torch.load(weights, map_location="cpu")
    net.load_state_dict(state.get("params", state), strict=True)
    return net.eval()


def main():
    repo, weights, out = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
    out.mkdir(parents=True, exist_ok=True)
    net = load_nafnet(repo, weights)
    example = torch.rand(1, 3, TILE, TILE)
    model = ct.convert(torch.jit.trace(net, example), inputs=[ct.TensorType(name="input", shape=example.shape)],
                       outputs=[ct.TensorType(name="output")], minimum_deployment_target=ct.target.macOS15,
                       compute_precision=ct.precision.FLOAT16, convert_to="mlprogram")
    model.author = "Converted for PixelLoupe from megvii-research/NAFNet (NAFNet-SIDD-width32)"
    model.license = "MIT (NAFNet, Copyright (c) 2022 megvii-model)"
    model.short_description = "Blind sRGB image denoiser trained on SIDD. input/output: [1,3,H,W] sRGB-encoded RGB in 0...1."
    package = out / "Denoise.mlpackage"
    shutil.rmtree(package, ignore_errors=True)
    model.save(str(package))

    # Check it against PyTorch on a noisy gradient, on the compute units the app uses.
    rng = np.random.default_rng(1)
    clean = np.tile(np.linspace(0.1, 0.9, TILE, dtype=np.float32), (1, 3, TILE, 1))
    noisy = np.clip(clean + rng.normal(0, 0.05, clean.shape).astype(np.float32), 0, 1)
    with torch.no_grad():
        reference = net(torch.from_numpy(noisy)).numpy()
    result = ct.models.MLModel(str(package), compute_units=ct.ComputeUnit.CPU_AND_GPU).predict({"input": noisy})["output"]
    print(f"max |Core ML - PyTorch| {np.abs(result - reference).max():.5f}; noise {(noisy - clean).std():.4f} -> {(result - clean).std():.4f}")

    compiled = out / "Denoise.mlmodelc"
    shutil.rmtree(compiled, ignore_errors=True)
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(package), str(out)], check=True, stdout=subprocess.DEVNULL)
    shutil.copy(repo / "LICENSE", out / "NAFNet-LICENSE.txt")
    archive = out / "Denoise-NAFNet-SIDD-32-v1.zip"
    archive.unlink(missing_ok=True)
    subprocess.run(["ditto", "-c", "-k", "--keepParent", str(compiled), str(archive)], check=True)
    subprocess.run(["zip", "-q", "-j", str(archive), str(out / "NAFNet-LICENSE.txt")], check=True)
    print(archive, hashlib.sha256(archive.read_bytes()).hexdigest())


if __name__ == "__main__":
    main()
