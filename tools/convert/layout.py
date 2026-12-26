"""Where each of Cohere's weights goes in a bundle, in both directions.

Most bundle tensors stack the rows of one to three weights, which `stacked` lists. The rest change on the way, exactly
up to fp32 rounding: the batch norm goes into the depthwise convolution before it, the projection between encoder and
decoder into the cross-attention keys and values, and the last subsampling matrix is reordered to read channels last.
"""

from collections.abc import Iterator
from operator import attrgetter

import torch
from torch import Tensor, nn
from torch.nn.utils import parametrize

from convert.bundle import Plain, Stored

ENCODER = ("sub.", "enc.")
DECODER = ("dec.",)
BINS, CHANNELS = 16, 256  # mel bins and channels that reach the last subsampling matrix


def stacked(encoder_layers: int, decoder_layers: int) -> dict[str, list[str]]:
    """Bundle tensor -> the model's weights whose rows it holds, in order."""
    place = {
        "sub.out.b": ["model.encoder.subsampler.linear.bias"],
        "enc.out_norm": ["model.encoder.out_norm.weight"],
        "dec.norm": ["model.decoder.norm.weight"],
        "dec.embed": ["model.decoder.embed_tokens.weight"],
        "dec.head.w": ["proj_out.weight"],
    }
    kinds = (("w", "weight"), ("b", "bias"))
    for name, index in (("conv0", 0), ("dw1", 2), ("pw1", 3), ("dw2", 5), ("pw2", 6)):
        for short, kind in kinds:
            place[f"sub.{name}.{short}"] = [f"model.encoder.subsampler.layers.{index}.{kind}"]
    for i in range(encoder_layers):
        to, of = f"enc.{i}.", f"model.encoder.layers.{i}."
        for short, kind in kinds:
            for ff in "12":
                place[f"{to}ff{ff}.gu.{short}"] = [f"{of}feed_forward{ff}.{x}_proj.{kind}" for x in ("gate", "up")]
                place[f"{to}ff{ff}.down.{short}"] = [f"{of}feed_forward{ff}.down_proj.{kind}"]
                place[f"{to}conv.pw{ff}.{short}"] = [f"{of}conv.pointwise_conv{ff}.{kind}"]
            place[f"{to}attn.o.{short}"] = [f"{of}self_attn.o_proj.{kind}"]
        place[to + "attn.qkv.w"] = [f"{of}self_attn.{x}_proj.weight" for x in "qkv"]
        for x in "qk":
            place[f"{to}attn.{x}n"] = [f"{of}self_attn.{x}_norm.weight"]
        for norm in ("norm_feed_forward1", "norm_self_att", "norm_conv", "norm_feed_forward2"):
            place[to + norm] = [f"{of}{norm}.weight"]
    for i in range(decoder_layers):
        to, of = f"dec.{i}.", f"model.decoder.layers.{i}."
        place[to + "self.qkv.w"] = [f"{of}self_attn.{x}_proj.weight" for x in "qkv"]
        place[to + "cross.q.w"] = [f"{of}encoder_attn.q_proj.weight"]
        for short, long in (("self", "self_attn"), ("cross", "encoder_attn")):
            place[f"{to}{short}.o.w"] = [f"{of}{long}.o_proj.weight"]
            for x in "qk":
                place[f"{to}{short}.{x}n"] = [f"{of}{long}.{x}_norm.weight"]
        place[to + "mlp.gu.w"] = [f"{of}mlp.{x}_proj.weight" for x in ("gate", "up")]
        place[to + "mlp.down.w"] = [f"{of}mlp.down_proj.weight"]
        for norm in ("input_layernorm", "post_attention_layernorm", "final_layernorm"):
            place[to + norm] = [f"{of}{norm}.weight"]
    return place


def places(model) -> dict[str, list[str]]:
    return stacked(len(model.model.encoder.layers), len(model.model.decoder.layers))


class Held(nn.Module):
    """Stands in for a module's matrix: keeps it as stored and gives its fp32 values whenever the module runs."""

    def __init__(self, stored: Stored, shape: torch.Size):
        super().__init__()
        self.stored, self.shape = stored, shape

    def forward(self, _: Tensor) -> Tensor:
        return self.stored.values().view(self.shape)


def hold(part: nn.Module) -> None:
    """Keeps the matrices inside a part of the model as they are now, such as in the bf16 of Cohere's file."""
    for module in list(part.modules()):
        if isinstance(module, nn.Linear) or (isinstance(module, nn.Conv1d) and module.groups == 1):
            held = Held(Plain(module.weight.detach().flatten(1)), module.weight.shape)
            module.weight = nn.Parameter(torch.empty(0), requires_grad=False)
            parametrize.register_parametrization(module, "weight", held, unsafe=True)  # unsafe: it changes the shape


def stored_at(model, target: str) -> Stored:
    owner, _, kind = target.rpartition(".")
    module = model.get_submodule(owner)
    if parametrize.is_parametrized(module, kind):
        return module.parametrizations[kind][0].stored
    weight = getattr(module, kind).detach()
    return Plain(weight.flatten(1) if weight.ndim > 1 else weight)


def put(model, target: str, stored: Stored) -> None:
    """Replaces one of the model's weights, in the same form if it is held and in fp32 if not."""
    owner, _, kind = target.rpartition(".")
    module, device = model.get_submodule(owner), next(model.parameters()).device
    if parametrize.is_parametrized(module, kind):
        module.parametrizations[kind][0].stored = stored.each(lambda tensor: tensor.to(device))
    else:
        shape = getattr(module, kind).shape
        setattr(module, kind, nn.Parameter(stored.values().to(device).view(shape), requires_grad=False))


def put_rows(model, targets: list[str], stored: Stored) -> None:
    """Replaces the weights whose rows a bundle tensor stacks."""
    start = 0
    for target in targets:
        end = start + len(attrgetter(target)(model))
        put(model, target, stored.each(lambda tensor, start=start, end=end: tensor[start:end]))
        start = end


@torch.no_grad()
def from_model(model) -> Iterator[tuple[str, Stored]]:
    """Every bundle tensor except the mel tables, one at a time: held matrices as they are stored, the rest in fp32."""
    for name, sources in places(model).items():
        parts = [stored_at(model, source) for source in sources]
        yield name, type(parts[0]).stack(parts)
    last = model.model.encoder.subsampler.linear.weight
    yield "sub.out.w", Plain(last.reshape(-1, CHANNELS, BINS).transpose(1, 2).flatten(1))
    for i, layer in enumerate(model.model.encoder.layers):
        conv, norm = layer.conv.depthwise_conv, layer.conv.norm
        gain = norm.weight / torch.sqrt(norm.running_var + norm.eps)
        yield f"enc.{i}.conv.dw.w", Plain(conv.weight[:, 0] * gain[:, None])
        yield f"enc.{i}.conv.dw.b", Plain((conv.bias - norm.running_mean) * gain + norm.bias)
    bridge = model.model.multi_modal_projector.linear.weight
    for i, layer in enumerate(model.model.decoder.layers):
        attention = layer.encoder_attn
        yield (
            f"dec.{i}.cross.kv.w",
            Plain(torch.cat([attention.k_proj.weight @ bridge, attention.v_proj.weight @ bridge])),
        )


@torch.no_grad()
def into_model(model, tensors: dict[str, Stored]) -> None:
    """Replaces the weights of the encoder, the decoder or both, whichever `tensors` holds."""
    tensors = dict(tensors)
    halves = [half for half in (ENCODER, DECODER) if any(name.startswith(half) for name in tensors)]
    for name, targets in places(model).items():
        if any(name.startswith(half) for half in halves):
            put_rows(model, targets, tensors.pop(name))
    if ENCODER in halves:
        last = tensors.pop("sub.out.w").values().reshape(-1, BINS, CHANNELS).transpose(1, 2).flatten(1)
        put(model, "model.encoder.subsampler.linear.weight", Plain(last))
        for i, layer in enumerate(model.model.encoder.layers):
            conv = f"model.encoder.layers.{i}.conv.depthwise_conv"
            put(model, f"{conv}.weight", tensors.pop(f"enc.{i}.conv.dw.w"))
            put(model, f"{conv}.bias", tensors.pop(f"enc.{i}.conv.dw.b"))
            layer.conv.norm = nn.Identity()
    if DECODER in halves:
        model.model.multi_modal_projector = nn.Identity()
        for i, layer in enumerate(model.model.decoder.layers):
            for x, part in zip("kv", tensors.pop(f"dec.{i}.cross.kv.w").values().chunk(2), strict=True):
                projection = nn.Linear(part.shape[1], part.shape[0], bias=False, device="meta")
                projection.weight = nn.Parameter(part, requires_grad=False)
                layer.encoder_attn.register_module(f"{x}_proj", projection)
    if tensors:
        raise ValueError(f"tensors the model has no place for: {sorted(tensors)}")
