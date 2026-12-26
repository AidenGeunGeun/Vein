"""Builds and compiles the encoder's first layers for the Neural Engine, as Core ML models of 9 layers each with 8-bit
weights: DIR/model0 and on. Takes 30 s and 4 GB of memory.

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

from checkpoint import Checkpoint
from graph import MEL_BINS, SUBSAMPLING, WIDTH, Graph, mb

SECTIONS, SECTION = 5, 9
# Mel frames a model is built for: a part of a recording has up to 3,500, and the GPU takes over whole groups of 8 encoder
# frames, in which it must find real numbers.
WINDOW = 3520


def section(graph: Graph, index: int) -> Program:
    """The first section starts from mel. What goes in and out otherwise is the residual stream, in ports named for the
    layer it enters."""
    first, last = index * SECTION, (index + 1) * SECTION
    if first == 0:
        given = {"mel": mb.TensorSpec(shape=(1, WINDOW, MEL_BINS), dtype=types.fp32)}
    else:
        given = {f"stage_{first}": mb.TensorSpec(shape=(1, WIDTH, 1, graph.rows), dtype=types.fp16)}
    given["valid_m"] = mb.TensorSpec(shape=(1,), dtype=types.int32)
    with Function(given, opset_version=ct.target.iOS18) as function:
        x, valid_m = function.inputs.values()
        end = graph.end(valid_m)
        x = graph.layers(graph.stem(x, end) if first == 0 else x, first, last, graph.heard(end))
        function.set_outputs([mb.identity(x=x, name=f"stage_{last}")])
    program = Program()
    program.add_function("main", function)
    return program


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
    graph = Graph(Checkpoint(args.checkpoint), peaks, WINDOW // SUBSAMPLING, int8_inputs=not args.fp16_inputs)
    args.out.mkdir(parents=True, exist_ok=True)
    for index in range(SECTIONS):
        print(compiled(section(graph, index), args.out / f"model{index}"))


if __name__ == "__main__":
    main()
