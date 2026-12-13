#!/usr/bin/env python3
"""Builds Super Resolution's Core ML model (RAW-317).

    # One of the official weights:
    #   RealESRGAN_x2plus.pth                         github.com/xinntao/Real-ESRGAN releases v0.2.1 (BSD-3)
    #   001_classicalSR_DF2K_s64w8_SwinIR-M_x2.pth    github.com/JingyunLiang/SwinIR releases v0.0 (Apache 2.0)
    #   002_lightweightSR_DIV2K_s64w8_SwinIR-S_x2.pth
    # and, for SwinIR, models/network_swinir.py from its repository.
    uv venv -p 3.12 venv && uv pip install -p venv/bin/python torch==2.7.0 coremltools numpy
    venv/bin/python Scripts/convert-superresolution-model.py WEIGHTS OUT [network_swinir.py | Real-ESRGAN's LICENSE]

It writes OUT/SuperResolution.mlpackage, compiles it to OUT/SuperResolution.mlmodelc, checks it against PyTorch, zips
it (with the license, when given), and prints the zip's SHA-256. The app downloads it from the
`models-realesrgan-x2-v1` release (`SuperResolution-RealESRGAN-x2-v1.zip`, checked against
`PLSuperResolutionModelSHA256` in Config/Info.plist). Python 3.14 doesn't work: coremltools has no native build for it yet.
"""
import hashlib
import importlib.util
import shutil
import subprocess
import sys
import types
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
import coremltools as ct

TILE = 256


# RRDBNet, the network of Real-ESRGAN (BSD-3-Clause, Xintao Wang), with its weights' names.
class Dense(nn.Module):
    def __init__(self, features=64, growth=32):
        super().__init__()
        for i in range(1, 6):
            setattr(self, f"conv{i}", nn.Conv2d(features + (i - 1) * growth, growth if i < 5 else features, 3, 1, 1))

    def forward(self, x):
        kept = [x]
        for i in range(1, 5):
            kept.append(F.leaky_relu(getattr(self, f"conv{i}")(torch.cat(kept, 1)), 0.2))
        return self.conv5(torch.cat(kept, 1)) * 0.2 + x


class RRDB(nn.Module):
    def __init__(self):
        super().__init__()
        self.rdb1, self.rdb2, self.rdb3 = Dense(), Dense(), Dense()

    def forward(self, x):
        return self.rdb3(self.rdb2(self.rdb1(x))) * 0.2 + x


class RRDBNet(nn.Module):
    """The 2x network: the input's 2x2 blocks become channels, and it's upscaled 4x."""

    def __init__(self):
        super().__init__()
        self.conv_first = nn.Conv2d(12, 64, 3, 1, 1)
        self.body = nn.Sequential(*[RRDB() for _ in range(23)])
        self.conv_body = nn.Conv2d(64, 64, 3, 1, 1)
        self.conv_up1 = nn.Conv2d(64, 64, 3, 1, 1)
        self.conv_up2 = nn.Conv2d(64, 64, 3, 1, 1)
        self.conv_hr = nn.Conv2d(64, 64, 3, 1, 1)
        self.conv_last = nn.Conv2d(64, 3, 3, 1, 1)

    def forward(self, x):
        features = self.conv_first(F.pixel_unshuffle(x, 2))
        features = features + self.conv_body(self.body(features))
        for conv in (self.conv_up1, self.conv_up2):
            features = F.leaky_relu(conv(F.interpolate(features, scale_factor=2.0, mode="nearest")), 0.2)
        return self.conv_last(F.leaky_relu(self.conv_hr(features), 0.2))


def fix_int_casts():
    """coremltools fails on SwinIR's `int()` of a one-element shape array; read the element instead."""
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.frontend.torch import ops

    def cast(context, node, dtype, dtype_name):
        x = ops._get_inputs(context, node, expected=1)[0]
        if x.can_be_folded_to_const():
            value = x.val.item() if hasattr(x.val, "item") else x.val
            context.add(mb.const(val=dtype(value), name=node.name), node.name)
        else:
            context.add(mb.cast(x=x, dtype=dtype_name, name=node.name), node.name)

    ops._cast = cast


def swinir(network: Path, lightweight: bool):
    fix_int_casts()
    # The three things it takes from timm, without installing timm.
    layers = types.ModuleType("timm.models.layers")
    layers.DropPath = lambda *_: nn.Identity()
    layers.to_2tuple = lambda x: x if isinstance(x, tuple) else (x, x)
    layers.trunc_normal_ = nn.init.trunc_normal_
    for name in ("timm", "timm.models"):
        sys.modules[name] = types.ModuleType(name)
    sys.modules["timm.models.layers"] = layers
    spec = importlib.util.spec_from_file_location("network_swinir", network)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.SwinIR(
        upscale=2, in_chans=3, img_size=64, window_size=8, img_range=1.0, mlp_ratio=2, resi_connection="1conv",
        depths=[6] * (4 if lightweight else 6), embed_dim=60 if lightweight else 180,
        num_heads=[6] * (4 if lightweight else 6), upsampler="pixelshuffledirect" if lightweight else "pixelshuffle")


class Clamped(nn.Module):
    def __init__(self, model):
        super().__init__()
        self.model = model

    def forward(self, x):
        return torch.clamp(self.model(x), 0, 1)


def main():
    weights, out = Path(sys.argv[1]), Path(sys.argv[2])
    name = weights.name
    model = RRDBNet() if "RealESRGAN" in name else swinir(Path(sys.argv[3]), "lightweight" in name)
    state = torch.load(weights, map_location="cpu", weights_only=True)
    state = state.get("params_ema", state.get("params", state))
    model.load_state_dict(state, strict=True)
    model = Clamped(model).eval()

    example = torch.rand(1, 3, TILE, TILE)
    with torch.no_grad():
        traced = torch.jit.trace(model, example, check_trace=False)
        expected = model(example).numpy()
    converted = ct.convert(
        traced, inputs=[ct.TensorType(name="input", shape=example.shape, dtype=np.float32)],
        outputs=[ct.TensorType(name="output", dtype=np.float32)], convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16, compute_units=ct.ComputeUnit.CPU_AND_GPU,
        minimum_deployment_target=ct.target.macOS15)
    out.mkdir(parents=True, exist_ok=True)
    package = out / "SuperResolution.mlpackage"
    converted.save(str(package))
    got = converted.predict({"input": example.numpy()})["output"]
    print("largest difference from PyTorch:", float(np.abs(got - expected).max()), "mean:", float(np.abs(got - expected).mean()))

    compiled = out / "SuperResolution.mlmodelc"
    shutil.rmtree(compiled, ignore_errors=True)
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(package), str(out)], check=True, stdout=subprocess.DEVNULL)
    archive = out / "SuperResolution.zip"
    archive.unlink(missing_ok=True)
    contents = [compiled.name]
    if "RealESRGAN" in name and len(sys.argv) > 3:
        shutil.copy(sys.argv[3], out / "LICENSE")
        contents.append("LICENSE")
    subprocess.run(["zip", "-qr", archive.name, *contents], cwd=out, check=True)
    print("SHA-256:", hashlib.sha256(archive.read_bytes()).hexdigest())


if __name__ == "__main__":
    main()
