中文 · [English](README_EN.md)

# 此间集

> 天地之大，我取此间。无意著书，偶然成集。

**此间集**用来记下文字、照片、声音和手绘。你可以在六种景色中按日期翻阅，也可以搜索正文、图注或地点，找回一段记录。日记默认留在本机。

**iPad 和 Mac 源码预览 · 1.15.0（49）**　[运行方法](#从源码运行) · [发布说明](https://github.com/whygugesooslim/Cijianji/releases/tag/v1.15.0-preview.1) · [iPhone 正式版](https://github.com/whygugesooslim/Cijianji/releases/latest)

- **iPad**　横屏时双指展开，或轻点空白处选羽毛笔。写到一半可以插入手绘。想对照另一天，先在阅读页轻点图钉，再翻开另一篇或写今天。窗口变窄后，点日期即可换页。
- **Mac**　将指针移到星光上，按住空格暂读，松开回到原处，按回车留下这一篇。用 `⌘F` 检索，宽窗里可用上下键逐条读命中段落。按住 Shift 点一颗星留作参照，再选一篇并读。`⌘N` 落笔，`⌘↩` 完成。

每个窗口保留自己的阅读位置，同一份日记库一次由一个窗口书写。文件夹同步只传日记、附件和合并所需的加密数据。预览建议用独立样本库和新建的专用目录试用。真机 Apple Pencil、Mac 个人团队签名和三台设备经 iCloud 云盘的完整联测仍待验证。

[核心体验](#核心体验) · [隐私、同步与备份](#隐私同步与备份) · [从源码运行](#从源码运行) · [性能基线](#性能基线) · [使用许可](#使用许可) · [开发者自述](#开发者自述) · [版本记录](https://github.com/whygugesooslim/Cijianji/releases)

![此间集的首页、选景、书写、阅读、月览和年览，以及六款主题](Screenshots/overview.webp)

---

## 核心体验

以下截图以 iPhone 为例。

### 六景与直觉手势

首页没有常驻按钮，单拿出来就是一张流动的景物。写过的日子化作微光藏在云层、星河与水面中：轻点即可翻开；按住空白处，细小的光尘会向有记录的位置汇聚，慢滑靠近微亮，松手直读。

- **展开书写**　双指向外展开就能写，内容会自动保存。点「完成」阅读整篇，点右上角的羽毛笔可以续写。
- **左右翻篇**　左滑看更早的记录，右滑看更晚的记录，自动跳过空白日期。日期、正文和落款随手指移动，背景保持不动。翻到一半可以停住，也可以往回滑。
- **捏合回望**：在首页双指捏合一次进入**月览**（轻点日期直读，关闭回原月），再捏合进入**年览**。
- **轻点空白**：唤出主题、搜索与随机回看；长按主屏幕应用图标也可直达「写下此刻」「搜索」或「随机回看」。

<p align="center">
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp" width="32%" alt="沿浅弧横滑，依次预览天光初霁、一川入梦、星海拾遗、吉光片羽、银汉无声和云间朝暮"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp" width="32%" alt="首页上的两个指印向外分开，羽毛笔落下，画面切到随笔书写页"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp" width="32%" alt="在首页捏合查看当月日期，再捏合查看全年十二个月"></a>
  <br>
  <sub>滑动选景　·　双指展开书写　·　捏合查看月览和年览</sub>
</p>

<details>
<summary>查看月览与年览截图</summary>

<p align="center">
  <a href="Screenshots/month.webp"><img src="Screenshots/month.webp" width="40%" alt="月览中的日期分布"></a>
  <a href="Screenshots/year.webp"><img src="Screenshots/year.webp" width="40%" alt="年览中的月份分布"></a>
  <br>
  <sub>月览看日期　·　年览看月份</sub>
</p>

</details>

### 书写、时间与封存

同一天的多次落笔按动笔时间顺排，每段末尾留有一行独立落款，记录当时的当地时间与可选的城市或地点。

- **午夜归昨天**：凌晨 5:00 前动笔默认记在昨天那一页（昨天已封存时写入今天），落款照实记录当下时间。书写时轻点页首日期可在今天与昨天之间切换或删篇；两天均未封存时，点落款可将单段移至另一天并保留原时间。
- **落笔无悔**：今天与昨天的记录可续写、修改或删除，更早的日子自动封存为只读；长按「完成」至圆环走满可提前封存。若当天存在封存后的另存段落，可在阅读页右上角切换对照。
- **图文声画**：轻点「＋」可穿插或单独留下照片、录音和手绘。
  - **文字**：点「Aa」设置标题、小标题、字号、墨色与行内样式；阅读纯文字短句时，字号与留白会随篇幅自然舒展。
  - **照片**　同一段里相邻的无图注照片会按原序和原比例自动拼排。长按可写图注、调整顺序、拆分或合并照片组。轻点照片可全屏查看，放大后拖动图片即可看清局部细节。
  - **录音**　沿波形左右拖动调整播放进度，上下滑动翻看正文。来电或耳机断开时自动暂停，轻点波形从原处继续听。录音结束后若保存中断，下次打开并解锁时会按原日期补入。无法完整恢复的录音会单独保留在本机，并在应用内提示。
  - **手绘**：独立画布支持换色、粗细、橡皮与撤销，长按可添加或修改图注。

<p align="center">
  <a href="Screenshots/writing.webp"><img src="Screenshots/writing.webp" width="32%" alt="书写界面的键盘、正文和落款"></a>
  <a href="Screenshots/reading.webp"><img src="Screenshots/reading.webp" width="32%" alt="同一段文字完成后的阅读排版"></a>
  <a href="Screenshots/photos-audio.webp"><img src="Screenshots/photos-audio.webp" width="32%" alt="按顺序拼排的湖景照片、图注和录音波形"></a>
  <br>
  <sub>书写　·　阅读　·　照片与录音</sub>
</p>

<details>
<summary>查看短句、录音与长文排版示例</summary>

<p align="center">
  <a href="Screenshots/short-note.webp"><img src="Screenshots/short-note.webp" width="32%" alt="一句话的字号和留白"></a>
  <a href="Screenshots/voice-note.webp"><img src="Screenshots/voice-note.webp" width="32%" alt="段落之间的录音播放控件"></a>
  <a href="Screenshots/long-note.webp"><img src="Screenshots/long-note.webp" width="32%" alt="带标题的长文排版"></a>
  <br>
  <sub>短句　·　文字与录音　·　长文</sub>
</p>

</details>

### 那年今日与组合检索

给偶遇和寻找各留一条路：

- **那年今日**：往年的今天有记录时，轻点首页空白即可看到「那年今日」，从最近一年读起，左右翻页或点页底年份跳转。当天读过后首页自动收起，在空白搜索页中仍可随时重看。
- **组合检索**：同时检索正文、图注、城市、地点与另存段落，支持按整年或起止日期筛选，以及在「全部 / 照片 / 录音 / 手绘」间切换。

| 输入 | 搜索结果 |
| --- | --- |
| `杭州 雨` | 用空格分开关键词，查找同一天内同时出现「杭州」和「雨」的记录（可跨段落与落款） |
| `杭州 雨 -西湖` | 在上述结果中，排除当天提到「西湖」的记录 |
| `下雨` | 原词匹配优先，随后列出按字序合计最多隔三个汉字的匹配（如「下了一夜雨」） |
| `“下雨”` | 用中文或英文双引号查找连续出现的原词 |
| `！？` | 查找连用这两个标点的记录 |
| `雨 -😊` | 查找写到「雨」的日子，排除出现过 😊 的日期 |
| `二〇二六 café` | 查找同一天写到「二〇二六」和 `café` 的记录。后一个词也能匹配 `Cafe` 和 `CAFÉ` |

<details>
<summary>更多筛选说明</summary>

- 轻点日历图标可选整年或指定起止日期（含首尾两天）。
- 搜索框留空时，切换到「照片」或「手绘」按篇列出当天首条图注；无图注时显示媒体类型，无需解码原件。
- 检索时间较长时，搜索框下方会显示「正在检索…」。结果摘要会把多行原文连成一行，标出匹配的文字。

</details>

### 主题与字体

三款亮景（天光初霁、一川入梦、云间朝暮）与三款暗景（星海拾遗、银汉无声、吉光片羽）沿底部浅弧排列。选中「一川入梦」后再点水面或标题，可在**水纹**与**琉璃**间切换；「云间朝暮」的云隙光色会随当天首笔当地时间变化。

长按菜单里的「主题」，或点选景页右上角齿轮进入设置，可预览并切换正文字体（默认手写楷体，另含原版、宋体、细苹方），并配置「跟随系统切换主题」与「每次随机」。

<p align="center">
  <a href="Screenshots/theme-arc.webp"><img src="Screenshots/theme-arc.webp" width="32%" alt="首次选景时，天光初霁的缩略图位于浅弧正中"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp" width="32%" alt="一川入梦的水面从连续的波纹渐变为彩色琉璃切面"></a>
  <a href="Screenshots/theme-fragments.webp"><img src="Screenshots/theme-fragments.webp" width="32%" alt="选中吉光片羽时，选景背景、题字和进入按钮随之转为深色主题"></a>
  <br>
  <sub>天光初霁　·　一川入梦的水纹与琉璃　·　吉光片羽</sub>
</p>

<details>
<summary>查看六款主题的首页实景</summary>

<p align="center">
  <a href="Screenshots/daybreak.webp"><img src="Screenshots/daybreak.webp" width="32%" alt="天光初霁的白色星云和细星"></a>
  <a href="Screenshots/clouds.webp"><img src="Screenshots/clouds.webp" width="32%" alt="云间朝暮的云层与光隙"></a>
  <a href="Screenshots/river.webp"><img src="Screenshots/river.webp" width="32%" alt="一川入梦的水面与波光"></a>
  <br>
  <sub>天光初霁　·　云间朝暮　·　一川入梦</sub>
</p>

<p align="center">
  <a href="Screenshots/starlight.webp"><img src="Screenshots/starlight.webp" width="32%" alt="星海拾遗的深色星云"></a>
  <a href="Screenshots/milky-way.webp"><img src="Screenshots/milky-way.webp" width="32%" alt="银汉无声的银河与星光"></a>
  <a href="Screenshots/fragments.webp"><img src="Screenshots/fragments.webp" width="32%" alt="吉光片羽的明亮碎片"></a>
  <br>
  <sub>星海拾遗　·　银汉无声　·　吉光片羽</sub>
</p>

</details>

---

## 隐私、同步与备份

使用此间集无需注册账号。应用锁和加密备份共用一把恢复密钥，文件夹同步使用独立的同步恢复密钥。

| 能力 | 存放与流转方式 | 加密与凭据 | 核心特性 |
| --- | --- | --- | --- |
| **应用锁** | 本机 SQLCipher 数据库 + 分块加密媒体 | 日记密码 / 面容 ID / 双重验证 + **应用锁恢复密钥** | 锁定时隐藏旧稿但允许**免解锁隔离书写**，下次解锁自动合入 |
| **文件夹同步** | 用户自选的专用空文件夹（如 iCloud 云盘） | 本机端到端加密后写入 + **独立同步恢复密钥** | 不上传数据库与密钥；多端离线合篇，封存冲突另存对照 |
| **加密备份** | 单个 `.diary` 加密归档文件 | 与**应用锁共用恢复密钥**（32 位十六进制） | 支持整包验证、只补缺日恢复，以及本机完整性检查与缺失附件补回 |
| **离线读取与导出** | App 明文导出 / 电脑端离线解包 | 公开格式 + [`Tools/unpack_diary.py`](Tools/unpack_diary.py) | 无需此间集、Apple 账号或网络，可导出按天 Markdown、原件与 JSON |

> **提示**：应用锁/备份恢复密钥（8 组 × 4 字符）与文件夹同步恢复密钥（8 组 × 8 字符）彼此独立，且**均只在首次生成时显示一次**，请与备份文件分开妥善保管。

<details>
<summary>应用锁设置、解锁方式与锁定时书写</summary>

- **解锁方式**：支持日记密码（六位数字、自定数字或混合密码）、面容 ID 快捷解锁（同时可用日记密码）、以及面容与密码双重验证。切到后台立即遮挡画面，默认 1 分钟后上锁，可在设置中调整锁定间隔。
- **本机回看记录**　河面上已点亮的日期和「那年今日」的查看日期随本机记录一起保存。开启应用锁后，两者一同加密，上锁时从内存中清除。
- **锁定时书写**：应用锁定时，首页隐藏全部旧记录。只要 iPhone 已解锁，仍可双指展开写下新内容；点「完成」仅可回读和续改本次内容，离开后需解锁查看。新内容单独加密暂存，下次解锁时自动并入对应日期（遇已封存篇则另存）。
- **应急解锁与重设**：重新录入面容后，先用日记密码解锁并重新授权面容 ID。面容失效或忘记密码时，通过 iPhone 系统身份验证配合完整恢复密钥即可进入或重设密码。

<p align="center">
  <a href="Screenshots/theme-settings.webp"><img src="Screenshots/theme-settings.webp" width="32%" alt="主题页右上角的齿轮打开设置"></a>
  <a href="Screenshots/settings.webp"><img src="Screenshots/settings.webp" width="32%" alt="设置中可管理应用锁、备份恢复、导出和本机储存空间"></a>
  <a href="Screenshots/app-lock.webp"><img src="Screenshots/app-lock.webp" width="32%" alt="开启应用锁时可选六位数字、自定数字或混合密码"></a>
  <br>
  <sub>设置入口　·　设置与储存空间参考　·　密码类型</sub>
</p>

</details>

<details>
<summary>文件夹同步配置步骤与合并规则</summary>

要在多台设备间读写同一份记录，可将专用同步文件夹建在 iCloud 云盘（选「我的 iPhone」则仅留本机）：

1. iPad 和 iPhone 打开「设置」→「文件夹同步」，Mac 打开「此间」→「资料与同步…」。在第一台设备上新建并选择一个**专用的空文件夹**。
2. 按顺序记下同步恢复密钥（8 组 × 8 字符），完成核对后开启同步。
3. 待云盘将文件夹同步至另一台设备后，在该设备选择同一个文件夹并输入同一把同步恢复密钥。

**记录如何合并**

- 正文、图注、删除记录与附件均在本机加密后再写入文件夹，每台设备独立维护本机数据库与搜索索引。
- 回到前台、解锁或完成书写时自动核对，也可点「现在同步」手动触发；同步时间取决于云盘自身的传输进度。
- 同一天在不同设备上写下的段落按落笔时间排列。主动封存后，另一台设备对原文的修改会另存，方便对照阅读。如果两台设备封存的版本有冲突，此间集会保留本机和文件夹里的两个版本，暂缓合并当天的记录。
- 同一段在离线期间被两端分别改写，或一端改写、另一端删除时，会保留两边的内容与原件，暂缓当天的合并，等你核对。旧版缺少这项保护，混用时请避免同时改同一段。
- 同步按日期分批进行。某天缺少附件或某个批次的文件损坏时，其余完整的记录仍可同步。补齐附件或修复文件后，再次同步即可补入。
- 关闭同步后，本机和文件夹里的记录都会保留。本机保存的同步密钥可用于重新连接同一文件夹。要换文件夹，先关闭同步。
- 如需移除密钥，关闭同步后点「忘记本机保存的同步密钥」。可以只忘记上次连接的文件夹，也可以清除本机保存的全部同步密钥。再次连接时，输入对应的同步恢复密钥。

**整理同步文件夹**

在「文件夹同步」里点「整理同步文件夹」，选择「整理旧批次」。此间集会先核对新批次，再清理已被替代的旧批次。整理时还会清除同步留下的临时文件，前提是能确认文件来源，且创建和最后修改时间都在 30 天以前。

若有超过 30 天未被记录引用的附件，还可以选「同时移出未引用附件…」，另选一个空文件夹。附件会以加密形式另存，核对通过后才从同步文件夹移出。

</details>

<details>
<summary>加密备份、导出与电脑端离线解包</summary>

在「设置」→「加密备份与恢复」中，可以导出、验证或恢复一份 `.diary` 备份。打开备份时，使用创建这份文件时的恢复密钥。

| 操作 | 说明 |
| --- | --- |
| 导出加密备份 | 将全部记录与媒体原件封装为单个加密的 `.diary` 文件 |
| 选择备份并验证 | 逐块核验至文件末尾，显示天数与原件数，不改动本机记录 |
| 选择备份并恢复 | 补入本机缺少的日期。已有记录的日期保留本机版本，遇到差异时列出相应日期 |

在「本机储存空间」里点「检查完整性」。如果缺少原件，点「补回缺失附件」并选择一份备份。恢复记录和补回附件时，即使正文相同，封存时间或删除记录有差异的日期也会列出来。

在「导出日记」里，可选单篇、多篇、日期范围或全部记录。选「日记册 PDF」时，录音以波形和时长呈现。要保留可播放的录音，选「文字和原始媒体」。也可以单独导出「纯文字」。这些文件以明文保存，照片原件保留拍摄信息。

备份和导出时，此间集在后台逐日读取记录。如果期间保存了新改动，应用会丢弃这次生成的文件，保留最新记录。导出 PDF 时，即使正在排版长文或多张照片，也可以中途取消。

**电脑端离线解包（无需此间集、Apple 账号或网络）**

准备 Python 3.9+，在 `Tools` 目录运行（Windows 可将 `python3` 换为 `py`）：

```sh
python3 -m pip install cryptography
python3 unpack_diary.py 日记.diary --verify
python3 unpack_diary.py 日记.diary --output 我的记录 --json
```

安装依赖后即可完全离线运行，按提示隐藏输入恢复密钥即可。输出目录包含按天命名的 `YYYY-MM-DD.md`（保留标题与样式，照片、手绘内嵌，录音链接指向 `media/`）以及可选的 `journal.json`。完整二进制布局与数据结构见 [Tools/FORMAT.md](Tools/FORMAT.md)。

</details>

---

## 从源码运行

在 Mac 上安装 Xcode 26.3 或更新版本，使用 Swift 6。运行目标为 iPadOS 26、macOS 26 或 iOS 26 及以上。以下命令取得本次预览的源码。

```sh
git clone --branch v1.15.0-preview.1 --single-branch https://github.com/whygugesooslim/Cijianji.git
cd Cijianji
open Diary.xcodeproj
```

在 Xcode 选择方案和设备后按 `⌘R`。首次构建会拉取 [SQLCipher.swift 4.22.0](https://github.com/sqlcipher/SQLCipher.swift/tree/4.22.0)。

| 平台 | 方案 | 运行目标 |
| --- | --- | --- |
| iPad | `Diary` | iPad 模拟器或已签名的 iPad |
| Mac | `DiaryMac` | My Mac |
| iPhone | `Diary` | iPhone 模拟器或已签名的 iPhone |

iPad 和 iPhone 共用[选景预制工具](Tools/Scenery/bake.sh)，Mac 的[图标工具](Tools/mac_icon.py)从同一枚日间图标生成桌面图标。Xcode 构建时会自动运行相应工具。

模拟器可直接运行。真机或需要使用系统钥匙串的 Mac 构建，请在 Xcode 登录 Apple 账号，将[签名模板](Config/Local.xcconfig.example)复制为 `Config/Local.xcconfig`，填写自己的 `DIARY_BUNDLE_ID` 与 `DEVELOPMENT_TEAM`。Mac 目标会自动追加 `.mac`。[工程配置](Config/Diary.xcconfig)只在本机读取这份文件。试用时请使用与在用版本不同的标识。

### 目录结构

| 路径 | 职责 |
| --- | --- |
| `Diary/App/` | 应用入口、全局状态协调与文件夹同步接入 |
| `Diary/Domain/` | 日记领域模型、凌晨归日、落款与封存规则 |
| `Diary/Storage/` | SQLCipher 持久化、检索索引、同步合并与锁定书写暂存 |
| `Diary/Sky/` | 六款时空景物构图、光尘动画与离屏/Metal 绘制 |
| `Diary/Composer/` | 富文本样式范围、照片拼排、录音与手绘编辑器 |
| `Diary/Privacy/` | 应用锁、恢复密钥与 1 MiB 分块加密媒体流 |
| `Diary/Transfer/` | `.diary` 加密备份、验证恢复与 PDF/明文导出 |
| `Diary/UI/` | 首页、月览、年览、读写转场与设置面板 |
| `Diary/Mac/`、`MacTests/` | 原生 Mac 窗口、书写、检索与定向测试 |
| `Tools/` | 离线解包脚本 [`unpack_diary.py`](Tools/unpack_diary.py)、[备份格式说明](Tools/FORMAT.md) 与选景生成工具 |

<details>
<summary>运行自动化测试</summary>

- 在 Xcode 中按 `⌘U` 运行单元测试与界面测试。如需运行系统相册和文件选择器集成测试，请使用名称以 `DiaryIntegration-` 开头的专用模拟器，并在相册中放入至少两张样本照片。
- 安装 Python 3.9+ 与 `cryptography` 后，可在仓库根目录执行 `python3 -B Tools/test_archive.py`，由 Swift 生成临时备份并与 Python 离线工具交叉校验。

</details>

---

## 性能基线

以下数据来自 iPhone 模拟器和 Mac 本机上的样本测试。

| 场景 | 样本条件 | 实测结果 | 测试入口 |
| --- | --- | --- | --- |
| **加密照片预览与放大（1.14.7）** | iPhone 模拟器，4,800 万像素 JPEG，先载入宽 1,170 像素的预览，再读取 1,600 × 1,200 像素的局部 | 预览约 43 毫秒，局部约 18 毫秒，测试进程峰值内存约 68 MiB | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **多语检索（1.14.6）** | 模拟器上的加锁库含 3,650 天记录，每天 2,048 字，另加常用符号。两个关键词各查 3 次 | 查 `二〇二六` 的耗时中位数为 73 毫秒，查 `café` 为 79 毫秒 | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **图文长篇滚动（1.14.4）** | 在一篇含 200 张照片的记录中上下滚动，往返一次 | 照片进入可视区域共 384 次，每次都已载入。位图缓存峰值为 `31.5 MiB` | [ComposerTests.swift](Tests/ComposerTests.swift) |
| **混合检索（1.14.2）** | 加锁库含 3,650 天的记录，每天 2,048 字，另加常用符号。选取 `iPhone拍照`、`5公里`、`！？`、`😊` 等 10 组查询，每组测 3 次 | 各组查询耗时的中位数为 `66～77 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **单/组合检索首批返回** | 3,650 天 × 2,048 字加锁库，各测 24 次（含防抖） | 单关键词 p95 约 `154 ms`，组合约 `187 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **文件夹同步** | Mac 双加锁库，3,650 天 + 730 份附件（115 批） | 逐篇与逐字节一致，二次同步零新增文件 | [FolderSyncTests.swift](Tests/FolderSyncTests.swift) · [SynchronizationTests.swift](Tests/SynchronizationTests.swift) |
| **高清照片细节放大（1.12.4）** | 8,064 × 6,048 的加密照片和 16,384 × 3,800 的全景照片，各依次读取两块细节 | 进程峰值内存分别为 `98 MiB` 和 `111 MiB` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **返回首页绘制** | 六款主题各同屏七篇，预绘命中各测 5 次 | 主线程定位与绘制中位数 `0.09～0.28 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **备份验证与完整性检查** | 64 MiB 加密附件（1 MiB 分块）/ 3,650 天库 | 验证 `123–129 ms` / 约 `275 ms`，内存增量 `< 3 MiB` | [test_archive.py](Tools/test_archive.py) |

<details>
<summary>早期版本的优化前后对照记录（1.8.3 – 1.12.x）</summary>

- **放大照片（1.12.4）**：双细节请求改为依次加载后，48 MP 加密图峰值内存由 `141 → 98 MiB`，未加密全景图由 `163 → 111 MiB`（两块全部完成的总耗时有所增加）。
- **混排检索（1.12.2）**：3,650 天加锁库查询 `iPhone拍照`、`5公里` 等 7 词，数据库查询中位数由 `1.76～1.86 s` 降至 `62～74 ms`。
- **富文本样式范围保存（1.12.1）**：1,950 字、20 处强调样本的 JSON 体积由 `28,172 → 6,910` 字节，样式提取均值由 `2.2 → 0.31 ms`。
- **地点与照片联合筛选（1.10.0）**：先筛媒体再查文字，3,650 天加锁库查询耗时由约 `67 ms` 降至约 `2 ms`。
- **首屏就绪与内存（1.8.3 vs 1.8.2，iPhone 17 模拟器）**：首次选景 `410 → 285 ms`（-30.5%）、白天首页 `571 → 403 ms`（-29.4%）、夜间首页 `683 → 633 ms`（-7.3%）；退出选景后进程内存 `142.1 → 106.2 MiB`（-25.3%）。

</details>

---

## 使用许可

原项目：**此间集**  
原仓库：[https://github.com/whygugesooslim/Cijianji](https://github.com/whygugesooslim/Cijianji)

本项目采用[此间集非商业使用许可协议 1.0](LICENSE)。非商业使用、修改与分发须保留原项目名称、原仓库链接与完整许可声明，注明主要改动，并按同一协议免费提供对应版本的完整源码。商业使用须事先取得书面授权，可通过 [Issues](https://github.com/whygugesooslim/Cijianji/issues) 联系维护者。

主题图像、图标与总览图的使用范围见协议第五条。内置字体采用 [SIL Open Font License 1.1](Diary/Resources/Font-Licenses.txt)，SQLCipher 许可见[随附声明](Diary/SQLCipher-LICENSE.txt)。

---

## 开发者自述

说起来，我最初想在手机上写日记，是因为突然觉得自己手写的字太丑了。

我原本有写纸质日记的习惯，可现在拿起笔来，早没了从前读书时写字的手感。换到手机上写吧，总得有个自己看着喜欢、用着又顺手的地方。偏偏我这个人特别喜欢造轮子，为了一点小小的念头，能给自己搭出一个挺庞大、挺复杂的东西来。于是，为了让自己愿意在手机上写几行字，我一个人借助 AI，做了「此间集」。

我一直管它叫日记本，可要说往里面写些什么，其实「闲思杂记」更贴切——有时是对一件事的一点感触，有时是一阵情绪，也可能只是日常里一件小事，写下来不过一句话。要把这些年攒下的东西都交给某个云端服务，我总会惦记：万一哪天它不做了怎么办？所以我想做一个把文字踏踏实实留在自己手机上的地方。在这个到处都是 AI 生成内容的时代——说起来，连做这个软件、整理它的介绍，我都请了 AI 帮忙——但我恰恰觉得，一个人还愿意亲手写点自己的东西，是件很难得的事。哪怕只写一句话，都好。

要让人有动笔的心思，这个地方得顺手，也得美。我特别在意那些不起眼的细节：假如今天只写一句「船快靠岸了」，还按长文的样子去排，一页纸底下就太空了；所以短篇回读时字会自然大一点、往下挪一点，配了照片又会收回到平常的大小，几张照片按原本的顺序和比例自己拼好。我希望哪怕只写了一句话，翻开来，这一页也是好看的。

首页也是如此。我希望它单拿出来就能当一张壁纸，日记藏在云层、星河与水面里，画面上不摆显眼的按钮。双指展开就写，捏合就看年月；按住空白处，细小的「光尘」会从四面八方聚向写过的日子。开始落笔时，旧段与按钮都会微微退后，眼前最清楚的，只有你正在写的那一行——我不希望有什么东西打断那一刻的思绪。

我自己写东西，大多是在午夜。忙完一天躺下来，看表往往已经过了零点，可心里想记的，还是刚过完的那一天。所以凌晨五点以前动笔，默认翻到的仍是昨天那一页；比如 15 日凌晨 00:43 写下的几行字，留在 14 日那一页上，底下那行小小的落款照实记着「15 日 00:43」。我很喜欢这一行小字，过几年连着翻看，瞄一眼底下的时间，大概会觉得好笑：怎么又是半夜？原来我这么喜欢深夜发牢骚。

至于为什么只允许修改今天和昨天、再往前就自动封存，也有一点私心。翻开前几天刚写下的话，人常常会觉得难为情，一冲动就想删掉；可隔上几年再读，那些当年的念头反而弥足珍贵。写过的就让它留着，空着的日子也不必回去补——尊重当时的自己，落笔无悔。

做这六款主题时，我想的是光阴像一条河，有时候又像一场梦。「天光初霁」「云间朝暮」「一川入梦」，再到夜里的星海与光阴碎片，都是我对时间的一点想象。等在这里写了许多年，往回翻的时候，也许就像沿着那条河逆流而上，随手拾起一片，撞见某年某月的自己。

至于为什么叫「此间集」——「此间」是落笔的此时此地，也是只属于自己的一方小天地。天地之大，我取此间；今天写一点，明天写一点，日子久了，回头一翻，自然就成了一本集子。

当然，还有一个原因。我就是觉得「此间集」三个字放在一起，挺好听的。
