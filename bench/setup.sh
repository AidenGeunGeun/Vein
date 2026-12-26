#!/bin/zsh
# setup.sh [-n] WORK ENGINE|audio
#   Makes everything one engine of engines.py needs, under WORK: its source at the revision measured, its build and
#   driver, its weights. What is already there stays. `audio` makes the clips, and in SPEECH (WORK/speech unless set)
#   the test sets they come from. After `venv`, a step of `needs` below also works by itself. -n only names the steps.
#   docs/metal-kernels.md has the commands for a whole comparison.
# Builds and PyTorch use CORES, or 2 of them. The engines are kept to 6, the share of the CPU this work
# has: by their own option in engines.py, or by a patch.
# Needs Xcode, cmake, ffmpeg, uv, and blood on the PATH.
set -euo pipefail
here=${0:A:h}
if [[ $1 == -n ]]; then dry=1; shift; else dry=; mkdir -p $1/{engines,models,bin,results,texts}; fi
work=${1:A}
engines=$work/engines models=$work/models bin=$work/bin
threads=${CORES:-2} jobs=(-j $threads)
export OMP_NUM_THREADS=$threads VECLIB_MAXIMUM_THREADS=$threads
apple=(-framework Accelerate -framework Metal -framework MetalKit -framework Foundation -lc++)

checkout() { # OWNER/REPOSITORY REVISION [FOLDER PATCH]
  local folder=$engines/${3:-${1:t}}
  git -C $folder rev-parse -q --verify HEAD > /dev/null 2>&1 && return
  git init -q $folder
  git -C $folder fetch -q --depth 1 https://github.com/$1 $2
  git -C $folder checkout -q FETCH_HEAD
  git -C $folder submodule update -q --init --depth 1
  [[ -z ${4:-} ]] || git -C $folder apply $here/patches/$4
}

metal_driver() { # the checkout to link
  COHERE_METAL=$engines/$1 swift build -c release $jobs --package-path $here/drivers/cohere_metal --scratch-path $work/build/$1
  cp $work/build/$1/release/driver $bin/$1
  cp -R $work/build/$1/release/cohere-metal_CohereMetal.bundle $bin/
}

cohere-metal() {
  checkout BradleyFarquharson/cohere-metal 6a63cfa0d53b4153ec0430e861e3fc058f007e48
  swift build -c release $jobs --package-path $engines/cohere-metal
  metal_driver cohere-metal
}

cohere-metal-tuned() { # the patch: tiles for the 2B model, tilesweep, which chose them, and an export in less memory
  checkout BradleyFarquharson/cohere-metal 6a63cfa0d53b4153ec0430e861e3fc058f007e48 cohere-metal-tuned cohere-metal-2b-tiles.patch
  swift build -c release $jobs --package-path $engines/cohere-metal-tuned
  metal_driver cohere-metal-tuned
}

cohere-asr.c() {
  checkout antirez/cohere-asr.c 41d2e04e75ed663a369b477e06eda7d29012f14f cohere-asr.c cohere-asr.c-six-threads.patch
  make -C $engines/cohere-asr.c $jobs metal
}

venv() { # for the scripts in this folder and the engines in Python
  uv venv -q --allow-existing --python 3.13 $work/venv
  uv pip install -q -p $work/venv mlx==0.33.0 mlx-audio==0.6.13 numpy==2.5.5 tokenizers==0.23.3 transformers==5.27.1 soundfile==0.14.0 psutil==7.2.2
}

mlx() {
  checkout illusion77/cohere-transcribe-mlx 4a6bd65f8e682a091294e9f6cff089b1c0c51e43
  local turbo=MrKingLollipop/cohere-transcribe-2.0-oQ4e-MLX/resolve/c290ac58492d04dac646b9afef3abb4850f9eff5
  curl -sSfL --create-dirs -o $engines/mlx-turbo/cohere_transcribe_turbo_mlx.py \
    https://huggingface.co/$turbo/cohere_transcribe_turbo_mlx.py
}

transcribe.cpp() {
  checkout handy-computer/transcribe.cpp fcdf11ce393741db1bf7a84c9d3b6d74c6684866 transcribe.cpp transcribe.cpp-six-threads.patch
  local src=$engines/transcribe.cpp build=$engines/transcribe.cpp/build
  cmake -S $src -B $build -DCMAKE_BUILD_TYPE=Release
  cmake --build $build $jobs --target transcribe-cli
  cc -O2 -I$src/include -I$src/ggml/include $here/drivers/transcribe_cpp.c $build/src/libtranscribe.a \
    $build/ggml/src/{libggml,libggml-cpu,ggml-metal/libggml-metal,libggml-base}.a $apple -o $bin/transcribe_cpp
}

CrispASR() {
  checkout CrispStrobe/CrispASR eda0e65bd2cf773c2fbf4b84590a2760a504088c CrispASR CrispASR-six-threads.patch
  local src=$engines/CrispASR libs=$engines/CrispASR/build/ggml/src
  cmake -S $src -B $src/build -DCMAKE_BUILD_TYPE=Release
  cmake --build $src/build $jobs --target crispasr-cli
  cc -O2 -I$src/src -I$src/include -I$src/ggml/include $here/drivers/crispasr.c \
    $src/build/src/lib{cohere_v2,crispasr-core,ctc-align}.a -L$libs -lggml -lggml-base -lggml-cpu $apple \
    -Wl,-rpath,$libs,-rpath,$libs/ggml-metal,-rpath,$libs/ggml-blas -o $bin/crispasr
}

transcribe2kr.cpp() {
  checkout jayl930/transcribe2kr.cpp dbf4f5feb7cf3da2f759db897ce4d0af03f4d64a
  local src=$engines/transcribe2kr.cpp build=$engines/transcribe2kr.cpp/build
  cmake -S $src -B $build -DCMAKE_BUILD_TYPE=Release -DT2_BUILD_TESTS=OFF
  cmake --build $build $jobs
  cc -O2 -I$src/include -I$src/ggml/include $here/drivers/transcribe2kr.c $build/libtranscribe2.a \
    $build/ggml/src/{libggml,libggml-cpu,ggml-metal/libggml-metal,ggml-blas/libggml-blas,libggml-base}.a \
    $apple -framework CoreML -lz -o $bin/transcribe2kr
}

audio() {
  local speech=${${SPEECH:-$work/speech}:A}
  [[ -e $speech/fleurs-ko-test/manifest.jsonl && -e $speech/fleurs-en-test/manifest.jsonl ]] ||
    (cd $here/../tools && uv run python -m eval.speech $speech fleurs-ko-test fleurs-en-test)
  $work/venv/bin/python $here/clips.py $work $speech
}

transcribe2kr-encoder() { # 1.8 GB; the zip file takes as much until it is unpacked
  [[ -e $models/coreml-encoder ]] && return
  pack $transcribe2kr cohere-transcribe-2.0-encoder-coreml.zip
  rm -rf $work/unpacked
  unzip -q $models/cohere-transcribe-2.0-encoder-coreml.zip -d $work/unpacked
  mv $work/unpacked/coreml-encoder $models/
  rm -r $work/unpacked $models/cohere-transcribe-2.0-encoder-coreml.zip
}

cached() { # OWNER/REPOSITORY REVISION NAME: a link in models to the files in the Hugging Face cache, downloaded if need be
  [[ -e $models/$3 ]] && return
  local folder
  folder=$($work/venv/bin/hf download $1 --revision $2 --quiet)
  ln -sfn $folder $models/$3
}

original() { cached CohereLabs/cohere-transcribe-2.0 e7a14c47621a0b2f905fe22e42f601ac0e218201 original }             # 4.32 GB
metal-q8q4() { cached Muesli-HQ/cohere-transcribe-2.0-metal-q8q4 28653b354d35fb964ddb6d894d9990d6422f0dc0 metal-q8q4 } # 2.19 GB

metal-fp16() { # 4.27 GB, made from the original weights
  [[ -e $models/metal-fp16/index.json ]] || uv run --project $here/../tools python $engines/cohere-metal-tuned/tools/export.py \
    --model-dir $models/original --out $models/metal-fp16
}

vein-model() { # 2.28 GB, made from the original weights; run.py builds the engine itself
  local convert=(env PYTHONPATH=$here/../tools uv run --project $here/../tools python -m)
  if [[ ! -e $models/vein/index.json ]]; then
    make -C $here/.. $jobs
    $convert convert.quantize $work/vein-unpacked
    (cd $here/.. && blood build vein_pack.main -o build/vein-pack && build/vein-pack $work/vein-unpacked $models/vein)
    rm -r $work/vein-unpacked
  fi
  [[ -e $models/vein/alignment.json ]] || $convert convert.alignment $models/vein
}

app-encoder() {
  local folders=("$HOME/Library/Application Support/Vein"/encoder*(N/))
  (( $#folders )) && return
  print -u2 "The Neural Engine's models are not here yet. Open Vein, which downloads them after the model, and come back."
  return 1
}

pack() { $work/venv/bin/python $here/fetch.py $1 $2 $models/$3 ${4:-} }

transcribe2kr=(Jayl930/cohere-transcribe-2.0-transcribe2kr-GGUF 206b2df951214d2a94f35412ad7477baafed5263 .)
typeset -A packs=( # sizes in GB
  mlx-8bit            'mlx-community/cohere-transcribe-2.0-8bit 062c60e1cbad7fdb2591235b569fb8ba6b709f8b mlx-8bit'          # 2.57
  mlx-4bit            'orangepark/cohere-transcribe-2.0-mlx-4bit cbf60fbab8e535e59adde56754a8700853b2679a mlx-4bit'         # 1.66
  mlx-turbo-4bit      'MrKingLollipop/cohere-transcribe-2.0-oQ4e-MLX c290ac58492d04dac646b9afef3abb4850f9eff5 mlx-turbo-4bit' # 1.36
  transcribe.cpp-q4   'handy-computer/cohere-transcribe-2.0-gguf c5ee570b152bafdede71a08da15a10526d889209 . *Q4_K_M.gguf'   # 1.40
  crispasr-q4         'cstr/cohere-transcribe-2.0-GGUF 22225efed010d41d55c7b6e188111088fab07be4 . *2-q4_k.gguf'             # 1.25
  transcribe2kr-head  "$transcribe2kr *2.0-q8_0-no-encoder.gguf"                                                            # 0.19
)
typeset -A needs=( # steps for each name in engines.py, which are functions above or packs
  'audio'                    'venv audio'
  'Vein GPU'                 'venv original vein-model'
  'Vein both units'          'app-encoder venv original vein-model'
  'cohere-metal'             'venv metal-q8q4 cohere-metal'
  'cohere-metal tuned'       'venv metal-q8q4 cohere-metal-tuned'
  'cohere-metal fp16 tuned'  'venv original cohere-metal-tuned metal-fp16'
  'cohere-asr.c'             'venv original cohere-asr.c'
  'cohere-transcribe-mlx'    'venv mlx mlx-8bit'
  'mlx-audio 4-bit'          'venv mlx mlx-4bit'
  'MLX Turbo 4-bit'          'venv mlx mlx-turbo-4bit'
  'transcribe.cpp Q4_K_M'    'venv transcribe.cpp transcribe.cpp-q4'
  'CrispASR Q4_K'            'venv CrispASR crispasr-q4'
  'transcribe2kr.cpp'        'venv transcribe2kr.cpp transcribe2kr-head transcribe2kr-encoder'
)
for step in ${=needs[$2]:-$2}; do
  print -u2 "$2: $step ${packs[$step]:-}"
  [[ -z $dry ]] || continue
  if (( ${+packs[$step]} )); then pack ${=packs[$step]}; else $step; fi
done
