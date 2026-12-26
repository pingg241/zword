# zword

一个跨平台的拼音输入法：核心引擎用 Zig 写，对外是一层 C 接口，Windows 和 Linux 各有一层薄前端。

```
                      ┌────────────────────────────┐
                      │ core/  Zig 拼音引擎          │
                      │ 切分 · 词库 · 整句 · 用户词频  │
                      └──────────────┬─────────────┘
                              include/zword.h (C ABI)
          ┌──────────────────┬───────┴─────────┬────────────────────────┐
   frontends/fcitx5    frontends/ibus    zword-server (Zig)       tools/repl
   C++ 插件            C 引擎进程         命名管道 ⇄ TSF DLL (C++)   命令行调试
```

## 功能

- **全拼和整句**：`jintiantianqihenhao` → 今天天气很好，`zhonghuarenmingongheguo` → 中华人民共和国。
- **多种切分**：`xian` 同时给出 先 和 西安，`xi'an` 用分隔符强制切开，`fangan` 同时有 方案 / 反感。
- **简拼和未打完的拼音**：`zg` → 中国，`bj` → 北京，`zhongg` → 中国。
- **ü 的写法**：`lv` / `nv`，也接受 `lue` / `nue`。
- **分次选词**：`nihaoma` 先选 你好 再选 吗，Backspace 撤回上一次选择。
- **学习**：选过的词排到前面，连续选出的几段会记成新词，相邻的两个词会记成词对影响整句；
  `zword_session_forget` 可以删掉学错的词。用户词库是一个文本文件。
- **按键**：空格 / 数字选词，`-` `=` 或 PageUp/PageDown 翻页，方向键移动高亮，回车上屏字母，
  Esc 取消，单按 Shift 切换中英文，中文标点（，。“”‘’《》……——￥ 等）。
- **速度**：用完整词库，每次按键重新算候选平均约 0.1 毫秒（`zig build bench`）。

## 目录

```
build.zig / build.zig.zon   统一构建，Zig 版本写死为 0.17.1
include/zword.h             对外 C 接口
core/                       Zig 核心
  pinyin.zig                编译期生成的音节表，输入切分成格（lattice）
  dict.zig                  二进制词库格式（按音节的 trie，可以直接内存映射）
  rank.zig                  查词、整句（beam Viterbi，支持二元语法）、候选排序
  userdb.zig                用户词频和词对
  session.zig               按键状态机
  engine.zig / capi.zig     共享引擎、C 接口实现
  tests.zig                 状态机测试、随机按键测试、模糊测试入口
tools/dictgen/              Rust：合并开源词库，生成 data/zword.dict.txt.xz
tools/dictc/                Zig：把文本词库编译成二进制
tools/repl/                 Zig：命令行试用、检查、测速
frontends/fcitx5/           Fcitx5 插件（C++，CMake）
frontends/ibus/             IBus 引擎（C）
frontends/windows-tsf/      Windows：server/（Zig 后台进程）+ tip/（C++ TSF DLL）
data/                       词库源文件和来源说明
tests/                      C 接口、IBus、管道协议的端到端测试
```

## 构建

需要 [Zig 0.17.1](https://ziglang.org/download/)。

```sh
zig build -Doptimize=ReleaseFast     # libzword、dictc、zword-repl、zword-server、zig-out/share/zword/zword.dict
zig build test                       # 单元测试 + C 接口测试 + 服务端协议测试
zig build check                      # 用真实词库检查一批输入的首选
zig build repl                       # 交互试用：输入 nihao{space}、zhongguoren2 之类
zig build bench                      # 测速
```

### Linux：IBus

需要 `libibus-1.0-dev`。

```sh
zig build -Doptimize=ReleaseFast -Dibus -Dsysprefix=/usr
sudo zig build -Doptimize=ReleaseFast -Dibus -Dsysprefix=/usr -p /usr
ibus restart    # 然后在 IBus 设置里添加“Zword 拼音”
```

`-Dsysprefix` 是文件最终所在的前缀，会写进 IBus 组件文件和引擎里的词库路径。

### Linux：Fcitx5

插件要和 fcitx5 用同一个 C++ 标准库，所以用 CMake 和系统编译器单独构建，链接上面装好的 `libzword.a`。
需要 `libfcitx5core-dev`、`fcitx5-modules-dev`、`extra-cmake-modules`。

```sh
sudo zig build -Doptimize=ReleaseFast -p /usr          # 装 libzword 和词库
cmake -S frontends/fcitx5 -B build/fcitx5 -DZWORD_PREFIX=/usr -DCMAKE_INSTALL_PREFIX=/usr
cmake --build build/fcitx5
sudo cmake --install build/fcitx5
fcitx5 -r       # 然后在 Fcitx5 配置里添加“字词拼音”
```

用户词库位置：IBus 是 `~/.local/share/zword/user.txt`，Fcitx5 是 `~/.local/share/fcitx5/zword/user.txt`；
`ZWORD_DICT`、`ZWORD_USER_DICT` 环境变量可以覆盖。

### Windows：TSF

CI 每次推送都会生成可以直接安装的包（Actions 页面里的 `zword-windows` 附件）。也可以自己在 Linux 或 Windows 上编译：

```sh
zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-windows-gnu -p out/win64
zig build -Doptimize=ReleaseSafe -Dtarget=x86-windows-gnu -p out/win32   # 32 位程序用的 zword_tsf32.dll
```

把 `out/win64/bin` 里的 `zword_tsf.dll`、`zword-server.exe`、`zword.dict`、`install.bat`
（以及 `out/win32/bin/zword_tsf32.dll`）放进同一个文件夹，用管理员权限运行 `install.bat`，
再到“设置 → 时间和语言 → 语言 → 中文（简体）→ 键盘”里添加“Zword 拼音”。

结构：TSF DLL 运行在每个应用里，只负责收键、写组字区和画候选窗；拼音引擎在每个用户一个的
`zword-server.exe` 里，通过命名管道 `\\.\pipe\zword-<用户名>` 通信（协议见
`frontends/windows-tsf/PROTOCOL.md`）。管道设了允许 AppContainer 访问的权限，商店应用和 Edge 里也能用；
服务端在登录时自动启动，DLL 发现没有服务端时也会自己拉起来。每次请求最多等 500 毫秒，服务端卡住时按键直接交给应用，不会卡死程序。

## 测试情况

| 部分 | 怎么测的 | 结果 |
| --- | --- | --- |
| 核心引擎 | `zig build test`：20 个单元测试（切分、词库、用户词库、状态机、学习、翻页、Shift 切换），300 组随机按键序列检查不变量 | 通过 |
| C 接口 | `tests/capi_test.c` 链接 `libzword.a`，用真实词库 | 通过 |
| 真实词库首选 | `zig build check`，17 条（词、整句、简拼、未打完、ü） | 17/17 |
| Fcitx5 | `frontends/fcitx5/test.cpp`：把插件加载进真正的 fcitx5 Instance，用 fcitx5 自带的测试前端打字，核对上屏 | 通过（fcitx5 5.1.7） |
| IBus | `tests/ibus_e2e.sh`：起一个私有的 ibus-daemon，用 libibus 建输入上下文、切到 zword、发键，核对上屏 | 通过（ibus 1.5.29） |
| 服务端协议 | `tests/protocol_test.cpp`：用 TSF DLL 里同一份客户端代码，经 Unix 套接字驱动 zword-server | 通过 |
| Windows 核心 | GitHub Actions 的 Windows 机器上原生跑 `zig build test` 和 `zig build check` | 通过 |
| Windows 管道 | `pipe-test.exe`：自动拉起 `zword-server.exe`，两个客户端走命名管道 | 通过 |
| Windows TSF | `regsvr32` 注册 DLL，`tsf-test.exe` 建一个 RichEdit 窗口、切到 Zword 拼音，用 `SendInput` 真实按键打 `nihao␣`、`zhongguo1`、整句，核对控件里的文字 | 通过（64 位和 32 位） |

## 还没做 / 已知限制

- Windows 上的自动测试只覆盖 RichEdit 控件（CI 每次推送都会跑，见 `.github/workflows/ci.yml`）。
  浏览器、Office、商店应用、全屏游戏等还需要人在真机上试；遇到问题可以设置环境变量
  `ZWORD_TSF_LOG=C:\某个路径\zword_tsf.log`，输入法会把按键和编辑过程写进这个文件。
- TSF 还没有：语言栏 / 托盘的中英文状态按钮、组字区的显示属性（下划线靠应用默认样式）、`ITfUIElement`（全屏游戏里的候选窗）。
- 二元语法：引擎和 `dictc --bigrams` 已经支持，但仓库里没有附带语料统计，现在整句只靠词频加用户自己的词对。要更准的整句需要一份许可合适的语料来统计词对。
- 没有配置界面：每页候选数、模糊音、双拼都还没做（页大小在 C 接口里能设）。
- 仓库本身还没有 LICENSE 文件；词库数据是 MIT，见 `data/SOURCES.md`。

## 词库

`data/zword.dict.txt.xz` 合并自 jieba 词频表、mozillazg/pinyin-data、mozillazg/phrase-pinyin-data，
共 64 万条，都是 MIT 许可。来源、合并规则和重新生成的方法见 [data/SOURCES.md](data/SOURCES.md)。
