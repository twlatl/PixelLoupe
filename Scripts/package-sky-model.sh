#!/bin/zsh
# Packages Sky masks' Core ML model (RAW-318): Apple's Core ML conversion of DETR-ResNet50 semantic segmentation
# (Facebook Research's DETR, Apache-2.0), from huggingface.co/apple/coreml-detr-semantic-segmentation at a fixed
# revision, checked against the files' SHA-256s there.
#
# The app downloads the result from the `models-detr-sky-v1` release (`Sky-DETR-ResNet50-v1.zip`, checked against
# `PLSkyModelSHA256` in Config/Info.plist). To make it again:
#
#     Scripts/package-sky-model.sh out
#
# It writes out/Sky-DETR-ResNet50-v1.zip (Sky.mlpackage and DETR's license) and prints its SHA-256.
set -euo pipefail
out=${1:?usage: package-sky-model.sh output-directory}
revision=7c771f8867a479d1441ac5fb0a8de31feea76bb6
base="https://huggingface.co/apple/coreml-detr-semantic-segmentation/resolve/$revision/DETRResnet50SemanticSegmentationF16.mlpackage"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
package="$work/Sky.mlpackage"
typeset -A sums=(
  Data/com.apple.CoreML/model.mlmodel 61e05678150bcae26deac589b998dffe13c2977a9ba6f802938a9f3a60bfdcce
  Data/com.apple.CoreML/weights/weight.bin 2f4de3dfed1aeced35ad7096d7c8721fcfb59571110a9e9138d73a7e56480408
)
for file in Data/com.apple.CoreML/model.mlmodel Data/com.apple.CoreML/weights/weight.bin Manifest.json; do
  mkdir -p "$package/${file:h}"
  curl -fsSL -o "$package/$file" "$base/$file"
  if [[ -n ${sums[$file]:-} ]]; then
    actual=$(shasum -a 256 "$package/$file" | cut -d' ' -f1)
    [[ $actual == ${sums[$file]} ]] || { echo "$file: SHA-256 $actual, expected ${sums[$file]}" >&2; exit 1; }
  fi
done
curl -fsSL -o "$work/LICENSE-DETR" https://raw.githubusercontent.com/facebookresearch/detr/main/LICENSE
mkdir -p "$out"
zip="$out/Sky-DETR-ResNet50-v1.zip"
rm -f "$zip"
(cd "$work" && /usr/bin/zip -qrX "${zip:A}" Sky.mlpackage LICENSE-DETR)
shasum -a 256 "$zip"
