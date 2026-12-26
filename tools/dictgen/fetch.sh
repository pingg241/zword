#!/bin/sh
# Downloads the upstream data that dictgen merges. All sources are MIT licensed,
# see data/SOURCES.md. Checksums pin the exact files data/zword.dict.txt.xz was
# generated from; update them together with the dictionary.
set -eu
out=${1:-build/upstream}
mkdir -p "$out"
fetch() {
    url=$1 file=$2 sum=$3
    curl -sSfL -o "$out/$file" "$url"
    echo "$sum  $out/$file" | sha256sum -c -
}
fetch https://raw.githubusercontent.com/fxsjy/jieba/master/jieba/dict.txt jieba_dict.txt 7197c3211ddd98962b036cdf40324d1ea2bfaa12bd028e68faa70111a88e12a8
fetch https://raw.githubusercontent.com/mozillazg/pinyin-data/master/pinyin.txt pinyin_data.txt 5242bb4fb1efe352a9eeda8276c00cb6a503560f2c4a579382e9e2691e9846dc
fetch https://raw.githubusercontent.com/mozillazg/phrase-pinyin-data/master/pinyin.txt phrase_pinyin.txt 8dc18f4d07772759d8a96ca3a0882d5aa8b5db012fe654c71ed5e48a6a457aa8
fetch https://raw.githubusercontent.com/mozillazg/phrase-pinyin-data/master/large_pinyin.txt phrase_large_pinyin.txt 6d88cd05ad11fcd4f855eea2a5a9c639a3c2edc3ea754d2ab402ba128dbe3d2b
