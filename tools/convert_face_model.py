"""Convert an InsightFace ArcFace ONNX recogniser to a Core ML .mlpackage (runs on the Neural Engine).
Input: 112x112 RGB image (aligned face). Output: 512-d embedding (not normalised).
usage: convert_face_model.py <model.onnx> <out.mlpackage>"""
import sys, numpy as np, torch, onnx, onnxruntime as ort, coremltools as ct
from onnx2torch import convert
from PIL import Image

src, dst = sys.argv[1], sys.argv[2]
model = convert(onnx.load(src)).eval()
example = torch.rand(1, 3, 112, 112) * 2 - 1
traced = torch.jit.trace(model, example)
ml = ct.convert(traced,
                inputs=[ct.ImageType(name="face", shape=(1, 3, 112, 112), scale=1 / 127.5, bias=[-1, -1, -1],
                                     color_layout=ct.colorlayout.RGB)],
                outputs=[ct.TensorType(name="embedding")],
                minimum_deployment_target=ct.target.macOS14, compute_precision=ct.precision.FLOAT16)
ml.short_description = "ArcFace face embedding (InsightFace, non-commercial licence)"
ml.save(dst)

# Check Core ML against onnxruntime on the same image.
rgb = (np.random.rand(112, 112, 3) * 255).astype(np.uint8)
x = ((rgb.astype(np.float32) - 127.5) / 127.5).transpose(2, 0, 1)[None]
sess = ort.InferenceSession(src)
ref = sess.run(None, {sess.get_inputs()[0].name: x})[0][0]
out = ct.models.MLModel(dst).predict({"face": Image.fromarray(rgb)})["embedding"].reshape(-1)
cos = float(np.dot(ref, out) / np.linalg.norm(ref) / np.linalg.norm(out))
print(f"{dst}: dims {out.size}, cosine vs onnxruntime {cos:.5f}")
