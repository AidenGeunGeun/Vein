"""Builds and compiles the encoder's first layers for the Neural Engine, as Core ML models of 9 layers each with 8-bit
weights: DIR/model0 and on. Each has two functions sharing the same weights. For the timing experiment, name
DIR `short` and use `vein transcribe --neural DIR --layers 36` to run the 15 s function instead of the 35 s one.

    convert.py CHECKPOINT DIR [--fp16-inputs]

CHECKPOINT is the folder of Cohere's original, which tools/pack/model-page.md downloads.
Neural Engines from the M4 on multiply int8 by int8 faster, so half of the matrices take int8 inputs. Older ones do not, and
--fp16-inputs leaves that step out. The files of weights are the same bytes in both forms.
peaks.npz holds the largest input that every channel of the matrices with int8 inputs had over 25 minutes of Korean and
English speech from the training sets. `python -m eval.activations` in `tools` writes such a file.
"""

import argparse
import shutil
import subprocess
from pathlib import Path

import coremltools as ct
import numpy as np
from coremltools.converters.mil.mil import Function, Program, types
from coremltools.converters.mil.mil.passes.pass_registry import PASS_REGISTRY

from checkpoint import Checkpoint
from graph import MEL_BINS, SUBSAMPLING, WIDTH, Graph, mb

SECTIONS, SECTION = 5, 9
# 35 s and 15 s of mel, rounded up so the GPU takes over whole groups of 8 encoder frames.
WINDOWS = {"main": 3520, "r192": 1536}


def section(graph: Graph, index: int) -> Function:
    """The first section starts from mel. What goes in and out otherwise is the residual stream, in ports named for the
    layer it enters."""
    first, last = index * SECTION, (index + 1) * SECTION
    if first == 0:
        given = {"mel": mb.TensorSpec(shape=(1, graph.rows * SUBSAMPLING, MEL_BINS), dtype=types.fp32)}
    else:
        given = {f"stage_{first}": mb.TensorSpec(shape=(1, WIDTH, 1, graph.rows), dtype=types.fp16)}
    given["valid_m"] = mb.TensorSpec(shape=(1,), dtype=types.int32)
    with Function(given, opset_version=ct.target.iOS18) as function:
        x, valid_m = function.inputs.values()
        end = graph.end(valid_m)
        x = graph.layers(graph.stem(x, end) if first == 0 else x, first, last, graph.heard(end))
        function.set_outputs([mb.identity(x=x, name=f"stage_{last}")])
    return function


def compiled(program: Program, out: Path) -> Path:
    """Writes the compiled model `out`, a folder. The package it is compiled from is as large and is not kept."""
    package, model = (out.with_name(out.name + end) for end in (".mlpackage", ".mlmodelc"))
    ct.convert(
        program,
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS18,
        compute_precision=None,
        compute_units=ct.ComputeUnit.CPU_AND_NE,
        skip_model_load=True,
        package_dir=str(package),
    )
    subprocess.run(["xcrun", "coremlcompiler", "compile", package, out.parent], check=True, stdout=subprocess.DEVNULL)
    shutil.rmtree(package)
    return model.rename(out)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--fp16-inputs", action="store_true", help="for an M1, M2 or M3")
    args = parser.parse_args()

    peaks = np.load(Path(__file__).with_name("peaks.npz"))
    checkpoint = Checkpoint(args.checkpoint)
    args.out.mkdir(parents=True, exist_ok=True)
    for index in range(SECTIONS):
        program = Program()
        program.export_as_multifunction = True
        for name, window in WINDOWS.items():
            graph = Graph(checkpoint, peaks, window // SUBSAMPLING, int8_inputs=not args.fp16_inputs)
            program.add_function(name, section(graph, index))
        # Without this pass Core ML stores a complete second set of weights.
        PASS_REGISTRY["common::const_deduplication"]._deduplicate_const_across_functions(program)
        print(compiled(program, args.out / f"model{index}"))


if __name__ == "__main__":
    main()
