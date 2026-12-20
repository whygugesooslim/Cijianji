# 此间集 .diary 备份格式 v1

把这份说明、[独立读取程序](unpack_diary.py)和备份一起留存。密钥分开保存。读取无需此间集、Apple 账号或网络。用 Python 3.9+ 并预先安装带 AESGCM 的 cryptography 包。在本目录的终端里运行，Windows 可把 python3 换为 py。

```sh
python3 -m pip install cryptography
python3 unpack_diary.py 日记.diary --verify
python3 unpack_diary.py 日记.diary --output 我的日记 --json
```

在隐藏输入提示中填恢复密钥或原备份密码，勿写在命令行里。旧文件需要当时的密钥或密码。新文件实测可用此间集 1.7.0、1.8.3 的读取器打开，旧版密码框须输入全部 32 位大写字符，去掉空格和横线。第一条读取命令不写文件。第二条需要一个不存在的目标目录，会在同一磁盘暂存明文，成功后整体移入。请在可信的本机目录操作，留足解包空间。每篇为 YYYY-MM-DD.md，原件按标识保存在 media/。可省略 --json。journal.json 版本 1 按 days 数组保留日记顺序、原始时间数值、时差、图注、RTF 和封存信息，另附 localTime、manualSeal 和附件相对路径 path，省略合并用的删除、恢复和身份集合。

## 字节布局

所有整数为无符号 64 位大端，版本为单字节 01，字符串常量均为 ASCII。所有密文盒均用 AES-256-GCM，依次为 12 字节随机 nonce、等长密文、16 字节认证标签。AAD 是额外认证数据，不随密文盒再写一次。

|起点（从零起）|长度|内容|
|---|---|---|
|0|8|DIARYAR 和版本|
|8|8|密钥封装长度 84|
|16|8|DIARYBK 和版本|
|24|16|随机盐|
|40|60|随机 32 字节文件密钥的密文盒，AAD 为偏移 16 至 39 的 24 字节|
|100|至文件尾|按顺序排列的认证帧|

备份密码经 Unicode NFC 后取 UTF-8，无终止符。用上述盐、600000 轮 PBKDF2-HMAC-SHA256 取得 32 字节封装密钥。新备份使用去空白和分隔横线的 32 位大写十六进制恢复密钥文本。读取先试原文，保留旧密码大小写、空格及符号，只有符合恢复密钥形式且原文认证失败时再试规范形式。

每帧为一个独立密文盒，使用同一文件密钥。AAD 为文件头全部 100 字节的 SHA-256 原始 32 字节拼接从零开始的帧序号。每个长度字、数据块、结束标记各占一帧，序号连续不重置。流内没有额外帧头。

1. 先读日记天数。每篇先读 JSON 字节数，再按最多 1,048,576 字节一帧读取 UTF-8 数据。仅末块可短，不补齐。
2. 从正文 passages 和另存内容 late 的 blocks 中收集 assets，按大写规范 UUID 去重，按 UUID 字符升序读取，每件都用相同的长度字加分帧数据。无额外件数或文件名。只用 UUID 加原名末尾 1 至 12 个小写化的 ASCII 字母数字扩展名，其他扩展名用 bin。禁止把原名作为路径。
3. 最后必须读到明文恰为 finished 的认证帧，且立刻到达文件尾。拒绝认证失败、重复日期、同一标识对应不同扩展名、无效内容、空附件、截断或多余字节。完成前不能发布任何结果。

## 日记结构

day 为公历 YYYY-MM-DD。段落 beganAt、modifiedAt 和封存时间 sealedAt 为从 2001-01-01 00:00:00 UTC 起的秒数，可含小数。offsetSeconds 为落笔时当地相对 UTC 的秒差。dateOnly 为真时只显示日期。含 fixedIDs 表示主动封存。removals 和 restored 为交替的 UUID 和时间数组。段落依次保留 city、place 和有序 blocks。kind 取 text、photo、drawing 或 audio，text 也存放图注，rtf 为 Base64。附件含 id、name、width、height、duration 和 waveform。原件保持原始字节，读取程序不解析媒体或执行富文本。
