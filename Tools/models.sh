#!/bin/bash
set -euo pipefail
root="$PWD"
mkdir -p models
out="$PWD/models"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
python3 -m venv env
env/bin/pip install -q torch==2.7.0 coremltools==9.0 onnx==1.18.0 einops==0.8.2 numpy==1.26.4
fetch() {
    curl --retry 4 --retry-all-errors -fsSL "$2" -o "$1"
    echo "$3  $1" | shasum -a 256 -c -
}
doc=https://raw.githubusercontent.com/ZZZHANG-jx/DocRes/d3e3a18c7c7ad10e4615ca2eb6a10f83128d8560
fetch restormer_arch.py "$doc/models/restormer_arch.py" 4a6f50552cf21c016f3c38f0302ff9c9cea07a38111c219ef9e67279e60d6915
fetch f.zip https://codeload.github.com/fabio-sim/DocShadow-ONNX-TensorRT/zip/ec926bf36b4ac0778f836a2d34e27021447df27c b3fea31fecef6d140b64883d8673faf3c0d21c3aed5704fc23adf5c2ea13cb86
unzip -q f.zip '*/DocShadow/models/*.py' '*/LICENSE'
mv DocShadow-*/DocShadow .
cp DocShadow-*/LICENSE "$out/FSENet-LICENSE.txt"
curl --retry 4 -fsSL "$doc/LICENSE" -o "$out/DocRes-LICENSE.txt"
fetch fs.onnx https://huggingface.co/Mtothexmax/docshadow/resolve/402234ce6f0fae791eaa76cda48573629279e142/onnx/docshadow_sd7k.onnx 8c09b9320a0fb3c53806cdf9cb8410b3706c77caed81f4ec1cb0bf2cbd14b049
fetch docres.pkl https://huggingface.co/presencesw/DocRes/resolve/main/docres.pkl 1d6a89d754fe1e58ffd1865eab0ef3f03344798d39197b2d9a77ce4fbc8c02fd
cp "$root/Tools/convert.py" .
for name in FSENet DocRes; do
    env/bin/python convert.py "$name"
    mv "$name.mlpackage" "$out/"
done
