"""Convert the published BERT encoder and compare Core ML against the original readout."""
import sys
from pathlib import Path
import numpy as np
import torch
import coremltools as ct
from safetensors.torch import load_file
from transformers import BertConfig, BertModel

src, dst = map(Path, sys.argv[1:])
state = load_file(str(src / "model.safetensors"))
config = BertConfig.from_json_file(src / "config.json")
config._attn_implementation = "eager"
encoder = BertModel(config, add_pooling_layer=False)
encoder.load_state_dict({k.removeprefix("bert."): v for k, v in state.items()})
encoder.eval()

class Stickers(torch.nn.Module):
    def __init__(self, bert):
        super().__init__()
        self.bert = bert

    def forward(self, ids, mask):
        return self.bert(input_ids=ids, attention_mask=mask).last_hidden_state[:, 0, :33]

inputs = (torch.arange(512, dtype=torch.int32).reshape(1, -1), torch.ones((1,512), dtype=torch.int32))
model = Stickers(encoder).eval()
# A float32 minimum becomes -inf in Core ML's FP16 graph. Multiplying a
# visible token's zero mask by -inf can turn every attention score into NaN.
def finite_mask(attention_mask, input_shape, *args, **kwargs):
    return (1.0 - attention_mask[:, None, None, :].to(encoder.dtype)) * -10000.0

with torch.inference_mode():
    lengths = torch.tensor([3, 9, 33, 100, 254, 337, 510, 512])
    masks = (torch.arange(512)[None, :] < lengths[:, None]).int()
    probes = ((torch.arange(512)[None, :] + 101) * masks).int(), masks
    reference = model(*probes)
    encoder.get_extended_attention_mask = finite_mask
    torch.testing.assert_close(model(*probes), reference)
    traced = torch.jit.trace(model, inputs)
    expected = model(*inputs).numpy()
ml = ct.convert(traced, inputs=[ct.TensorType(name=n, shape=x.shape, dtype=np.int32) for n,x in zip(["ids","mask"],inputs)],
                outputs=[ct.TensorType(name="logits", dtype=np.float32)], minimum_deployment_target=ct.target.iOS17)
ml.save(str(dst))
actual = ml.predict({n:x.numpy() for n,x in zip(["ids","mask"],inputs)})["logits"]
assert np.argmax(actual) == np.argmax(expected) and np.max(abs(actual-expected)) < 0.15
print("Verified Core ML logits; max absolute error", np.max(abs(actual-expected)))
