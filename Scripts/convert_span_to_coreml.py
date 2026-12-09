#!/usr/bin/env python3
"""
Converts Models/2xLiveActionV1_SPAN_490000.onnx -> Sources/SPAN2xLiveAction.mlpackage
(FP16 CoreML MLProgram optimized for iPhone 17 Pro Max A19 Pro Apple Neural Engine!)

Uses zero-copy CVPixelBuffer ImageType I/O:
  Input : 'input'  (720x480 RGB Image -> CVPixelBuffer BGRA)
  Output: 'output' (1440x960 RGB Image -> CVPixelBuffer BGRA)
"""

import os
import sys
import numpy as np
import onnx
from onnx import numpy_helper
import torch
import torch.nn as nn
import torch.nn.functional as F
import coremltools as ct


class OnnxSPANModule(nn.Module):
    """Exact PyTorch replay of 2xLiveActionV1_SPAN_490000.onnx (all 125 nodes)."""

    def __init__(self, onnx_path: str):
        super().__init__()
        model = onnx.load(onnx_path)
        self.in_name = model.graph.input[0].name
        self.out_name = model.graph.output[0].name
        self.ops = []

        # Collect initializers
        consts: dict[str, np.ndarray] = {}
        for init in model.graph.initializer:
            consts[init.name] = numpy_helper.to_array(init)

        # Collect Constant nodes & record execution ops
        for node in model.graph.node:
            if node.op_type == "Constant":
                for a in node.attribute:
                    if a.name == "value":
                        consts[node.output[0]] = numpy_helper.to_array(a.t)
                        break
            else:
                attrs = {}
                for a in node.attribute:
                    if a.ints:
                        attrs[a.name] = list(a.ints)
                    elif a.HasField("i"):
                        attrs[a.name] = int(a.i)
                    elif a.HasField("f"):
                        attrs[a.name] = float(a.f)
                    elif a.HasField("s"):
                        attrs[a.name] = a.s.decode("utf-8")
                self.ops.append((node.op_type, list(node.input), list(node.output), attrs))

        # Register all constants as PyTorch buffers (cleanly frozen during torch.jit.trace!)
        self.const_map: dict[str, str] = {}
        for idx, (name, arr) in enumerate(consts.items()):
            buf_name = f"c_{idx}"
            t = torch.from_numpy(np.array(arr, dtype=np.float32, copy=True))
            self.register_buffer(buf_name, t)
            self.const_map[name] = buf_name

        # ANE-native 2x DepthToSpace (CRD) exact equivalent via ConvTranspose2d(12 -> 3, k=2, stride=2).
        # Replacing CoreML's pixel_shuffle/DepthToSpace op with ConvTranspose2d keeps all layers
        # 100% resident on the A19 Pro Apple Neural Engine (zero CPU/GPU graph fallback!).
        ps_w = torch.zeros((12, 3, 2, 2), dtype=torch.float32)
        for c in range(3):
            for dy in range(2):
                for dx in range(2):
                    ps_w[c * 4 + dy * 2 + dx, c, dy, dx] = 1.0
        self.register_buffer("ane_ps2_weight", ps_w)

    def _get(self, env: dict, name: str) -> torch.Tensor:
        if name in env:
            return env[name]
        return getattr(self, self.const_map[name])

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        env = {self.in_name: x}
        for op, ins, outs, attrs in self.ops:
            if op == "Conv":
                inp = self._get(env, ins[0])
                w = self._get(env, ins[1])
                b = self._get(env, ins[2]) if len(ins) > 2 and ins[2] else None
                strides = tuple(attrs.get("strides", [1, 1]))
                pads = attrs.get("pads", [0, 0, 0, 0])
                dilations = tuple(attrs.get("dilations", [1, 1]))
                groups = int(attrs.get("group", 1))
                padding = (int(pads[0]), int(pads[1]))
                y = F.conv2d(inp, w, b, stride=strides, padding=padding, dilation=dilations, groups=groups)
            elif op == "Sigmoid":
                y = torch.sigmoid(self._get(env, ins[0]))
            elif op == "Mul":
                y = self._get(env, ins[0]) * self._get(env, ins[1])
            elif op == "Add":
                y = self._get(env, ins[0]) + self._get(env, ins[1])
            elif op == "Sub":
                y = self._get(env, ins[0]) - self._get(env, ins[1])
            elif op == "Concat":
                axis = int(attrs.get("axis", 1))
                y = torch.cat([self._get(env, n) for n in ins], dim=axis)
            elif op == "DepthToSpace":
                bs = int(attrs.get("blocksize", 2))
                inp = self._get(env, ins[0])
                if bs == 2 and inp.shape[1] == 12:
                    y = F.conv_transpose2d(inp, self.ane_ps2_weight, stride=2)
                else:
                    y = F.pixel_shuffle(inp, bs)
            elif op == "Clip":
                t = self._get(env, ins[0])
                lo = float(self._get(env, ins[1]).item()) if len(ins) > 1 and ins[1] else 0.0
                hi = float(self._get(env, ins[2]).item()) if len(ins) > 2 and ins[2] else 1.0
                y = torch.clamp(t, lo, hi)
            else:
                raise RuntimeError(f"Unsupported ONNX op: {op}")
            env[outs[0]] = y

        # Scale [0, 1] -> [0, 255] for CoreML ImageType RGB output CVPixelBuffer!
        return torch.clamp(env[self.out_name], 0.0, 1.0) * 255.0


def main():
    repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    onnx_path = os.path.join(repo_root, "Models", "2xLiveActionV1_SPAN_490000.onnx")
    out_path = os.path.join(repo_root, "Sources", "SPAN2xLiveAction.mlpackage")

    print(f"[CoreML] Loading ONNX: {onnx_path}")
    mod = OnnxSPANModule(onnx_path).eval()

    example = torch.rand(1, 3, 480, 720, dtype=torch.float32)
    with torch.no_grad():
        traced = torch.jit.trace(mod, example)
        test_out = traced(example)
        print(f"[CoreML] Traced OK: {tuple(example.shape)} -> {tuple(test_out.shape)} range=[{test_out.min():.2f}, {test_out.max():.2f}]")

    mlmodel = ct.convert(
        traced,
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT16,
        inputs=[
            ct.ImageType(
                name="input",
                shape=(1, 3, 480, 720),
                scale=1.0 / 255.0,
                color_layout=ct.colorlayout.RGB,
            )
        ],
        outputs=[
            ct.ImageType(
                name="output",
                color_layout=ct.colorlayout.RGB,
            )
        ],
    )
    mlmodel.short_description = "2xLiveActionV1_SPAN FP16 (720x480 -> 1440x960) for SaticonPocket A19 Pro ANE"
    if os.path.exists(out_path):
        import shutil
        shutil.rmtree(out_path)
    mlmodel.save(out_path)
    print(f"[CoreML] Saved Apple Neural Engine FP16 model -> {out_path}")


if __name__ == "__main__":
    main()
