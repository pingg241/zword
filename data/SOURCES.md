# 词库来源与许可

`zword.dict.txt.xz` 由 `tools/dictgen`（Rust）从下面三个开源数据合并生成，三者都是 MIT 许可。
生成时使用的文件和 SHA-256 记录在 `tools/dictgen/fetch.sh` 里。

| 数据 | 用途 | 许可 | 版权 |
| --- | --- | --- | --- |
| [fxsjy/jieba](https://github.com/fxsjy/jieba) `jieba/dict.txt` | 词条和词频 | MIT | Copyright (c) 2013 Sun Junyi |
| [mozillazg/pinyin-data](https://github.com/mozillazg/pinyin-data) `pinyin.txt` | 单字读音 | MIT | Copyright (c) 2016 mozillazg |
| [mozillazg/phrase-pinyin-data](https://github.com/mozillazg/phrase-pinyin-data) `pinyin.txt`、`large_pinyin.txt` | 词语读音 | MIT | Copyright (c) 2017 mozillazg |

MIT 许可要求分发时保留上述版权声明和许可文本。

## 合并规则

- 词频来自 jieba；词语读音优先用 phrase-pinyin-data，找不到时按每个字最常见的读音拼出来。
- 多音字：最常见读音拿到 jieba 的全部词频，其他读音拿 1/50。
- jieba 没有、但 phrase-pinyin-data 有的词（8 个字以内）以词频 1 收录。
- 基本区（U+4E00–U+9FFF）里 jieba 没见过的字以词频 1 收录，保证每个常用字都打得出来。
- 声调去掉，ü 写作 v（lv、nve）。

## 重新生成

```sh
tools/dictgen/fetch.sh build/upstream
cargo run --release --manifest-path tools/dictgen/Cargo.toml -- \
    --jieba build/upstream/jieba_dict.txt \
    --chars build/upstream/pinyin_data.txt \
    --phrases build/upstream/phrase_pinyin.txt \
    --phrases build/upstream/phrase_large_pinyin.txt > data/zword.dict.txt
xz -9e data/zword.dict.txt
```

## 二元语法（可选）

`dictc --bigrams FILE` 可以把词对计数编进词库（每行 `左词<TAB>右词<TAB>次数`），
整句排序会用上。仓库里目前没有附带语料统计，用户自己的连续输入会被学习成词对。
