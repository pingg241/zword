# zword-server 协议

TSF 输入法 DLL 运行在各个应用的进程里，只负责收键、显示；拼音引擎跑在每个用户一个的后台进程
`zword-server.exe` 里，两者通过命名管道 `\\.\pipe\zword-<用户名>` 通信。这样词库只加载一份，
某个应用崩溃也不会带坏引擎，用户词库也只有一个进程在写。

Linux 上同一个服务端可以用 `--socket PATH` 监听 Unix 套接字，`tests/protocol_test.cpp`
用的就是 DLL 里同一份客户端代码（`tip/zword_client.h`）。

## 帧格式

每条消息：`u32 长度`（小端，不含这 4 个字节）+ 负载。负载上限 64 KiB。
每个连接对应服务端的一个会话（相当于一个输入上下文）。

## 请求

负载第一个字节是操作码：

| 操作码 | 名称 | 参数 |
| --- | --- | --- |
| 0 | HELLO | `u32 协议版本`（当前 1） |
| 1 | KEY | `u32 键码` `u32 修饰键`（取值同 `zword.h`） |
| 2 | SELECT | `u32 当前页内序号` |
| 3 | RESET | 无 |
| 4 | PAGE | `i32 方向`（-1 上一页，1 下一页） |
| 5 | SET_ASCII | `u8 0/1` |
| 6 | SAVE | 无 |

## 回应（每个请求都回一个状态）

```
u8  handled      这个键是否被输入法吃掉
u8  composing    是否正在输入拼音
u8  ascii_mode   是否英文模式
u8  highlight    当前页高亮的候选
u8  has_prev     有上一页
u8  has_next     有下一页
u16 page         页码
u32 cursor       preedit 里的光标（UTF-8 字节）
str commit       要上屏的文字（可能为空）
str preedit
u8  count        当前页候选个数
str × count      候选
```

`str` = `u32 长度` + UTF-8 字节。
