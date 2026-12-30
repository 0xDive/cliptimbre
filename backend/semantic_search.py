"""Local multilingual sentence similarity. Only fixed public model files can be downloaded."""
import os
from pathlib import Path
import platform

MODEL = "sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2"
REVISION = "e8f8c211226b894fcb81acc59f3b34ba3efd5f42"


def model_file(filename, model=MODEL, revision=REVISION):
    from huggingface_hub import hf_hub_download
    from huggingface_hub.errors import LocalEntryNotFoundError

    root = Path(os.environ.get("STREAMER_VOICE_DATA_DIR") or Path.home() / ".streamer_voice")
    args = dict(repo_id=model, revision=revision, filename=filename, token=False,
                cache_dir=root / "models" / "huggingface" / "hub")
    try:
        return hf_hub_download(**args, local_files_only=True)
    except LocalEntryNotFoundError:
        return hf_hub_download(**args)


def _sentence_encoder(model, revision):
    import numpy as np
    import onnxruntime as rt
    from tokenizers import Tokenizer

    tokenizer = Tokenizer.from_file(model_file("tokenizer.json", model, revision))
    tokenizer.enable_truncation(max_length=128)
    pad = "<pad>" if tokenizer.token_to_id("<pad>") is not None else "[PAD]"
    tokenizer.enable_padding(pad_id=tokenizer.token_to_id(pad), pad_token=pad)
    arm = platform.machine().lower() in ("arm64", "aarch64")
    filename = "onnx/model_qint8_arm64.onnx" if arm else "onnx/model_quint8_avx2.onnx"
    options = rt.SessionOptions()
    options.intra_op_num_threads = 3
    session = rt.InferenceSession(model_file(filename, model, revision), options, providers=["CPUExecutionProvider"])
    input_names = {item.name for item in session.get_inputs()}

    def encode(batch):
        ids = tokenizer.encode_batch(batch)
        mask = np.array([s.attention_mask for s in ids], dtype=np.int64)
        inputs = {"input_ids": np.array([s.ids for s in ids], dtype=np.int64),
                  "attention_mask": mask, "token_type_ids": np.zeros_like(mask)}
        hidden, = session.run(None, {k: v for k,v in inputs.items() if k in input_names})
        # Masked mean followed by unit normalization cancels the token count.
        vectors = (hidden * mask[:, :, None].astype(np.float32)).sum(axis=1)
        return vectors / np.maximum(1e-8, np.linalg.norm(vectors, axis=1, keepdims=True))

    return encode


def image_query(query):
    """Project a multilingual description into the CLIP image embedding space."""
    import numpy as np
    from safetensors.numpy import load_file

    model = "sentence-transformers/clip-ViT-B-32-multilingual-v1"
    revision = "58edf8cada9e398793dca955574a48cbb7f18be2"
    weights = load_file(model_file("2_Dense/model.safetensors", model, revision))
    vector = _sentence_encoder(model, revision)([query])[0] @ weights["linear.weight"].T
    return vector / max(1e-8, np.linalg.norm(vector))


def similarities(query, texts):
    import numpy as np

    if not texts:
        return []
    encode = _sentence_encoder(MODEL, REVISION)
    target = encode([query])[0]
    scores = np.empty(len(texts), dtype=np.float32)
    order = sorted(range(len(texts)), key=lambda i: len(texts[i]))
    for i in range(0, len(order), 16):
        batch = order[i:i+16]
        scores[batch] = encode([texts[j] for j in batch]) @ target
    return scores.tolist()
