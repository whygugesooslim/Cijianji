# 此间集

此间集是一款 iPhone 个人记录应用，支持文字、照片、录音和手绘。同一天的内容按落笔时间排在一起，每段都有自己的落款。记录默认保存在本机，离线也能读写。

[从源码运行](#从源码运行) · [组合检索](#组合检索) · [备份与导出](#备份与导出) · [开发者自述](#开发者自述) · [版本记录](https://github.com/whygugesooslim/Cijianji/releases)

![此间集的首页、选景、书写、阅读、月览和年览，以及六款主题](Screenshots/overview.webp)

## 书写与翻阅

首次打开时，左右滑动挑选主题，轻点「进入」。在首页双指向外展开就能写，写下的内容会自动保存。轻点「完成」阅读整篇，点右上角的羽毛笔可以续写。

<p align="center">
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp" width="32%" alt="沿浅弧横滑，依次预览天光初霁、一川入梦、星海拾遗、吉光片羽、银汉无声和云间朝暮"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp" width="32%" alt="首页上的两个指印向外分开，羽毛笔落下，画面切到随笔书写页"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp" width="32%" alt="在首页捏合查看当月日期，再捏合查看全年十二个月"></a>
  <br>
  <sub>滑动选景　·　双指展开书写　·　捏合查看月览和年览</sub>
</p>

首页上的光点标记着写过的日子。点一下，就能翻开那一天的记录。也可以按住空白处，滑到亮起的位置再松手。阅读时，左右滑动即可换篇。

按日期查找时，在首页双指捏合一次看月览，再捏合一次看年览。选好月份，点日期就能回到那一天。

<details>
<summary>月览和年览</summary>

<p align="center">
  <a href="Screenshots/month.webp"><img src="Screenshots/month.webp" width="40%" alt="月览中的日期分布"></a>
  <a href="Screenshots/year.webp"><img src="Screenshots/year.webp" width="40%" alt="年览中的月份分布"></a>
  <br>
  <sub>月览看日期　·　年览看月份</sub>
</p>

</details>

轻点首页空白处，可以换主题、搜索或随机翻看一篇。长按 iPhone 主屏幕上的此间集图标，也可以直接选「写下此刻」「搜索」或「随机回看」。

### 那年今日

往年的今天有记录时，轻点首页空白处，就能看到「那年今日」。点开后，从最近有记录的那一年读起。左右翻页可以对照往年同一天的记录，也可以点页底的年份直接跳转。

当天读过后，首页会收起这行字。想再看时，在「搜索」里清空关键词和日期，媒体选「全部」，就能直接点选年份。

## 记录与排版

轻点「＋」可以添加照片、录音或手绘。一张照片、一段声音都可以单独成篇，也可以穿插在文字之间。

<p align="center">
  <a href="Screenshots/writing.webp"><img src="Screenshots/writing.webp" width="32%" alt="书写界面的键盘、正文和落款"></a>
  <a href="Screenshots/reading.webp"><img src="Screenshots/reading.webp" width="32%" alt="同一段文字完成后的阅读排版"></a>
  <a href="Screenshots/photos-audio.webp"><img src="Screenshots/photos-audio.webp" width="32%" alt="按顺序拼排的湖景照片、图注和录音波形"></a>
  <br>
  <sub>书写　·　阅读　·　照片与录音</sub>
</p>

- **文字**　轻点「Aa」调整字号、字色和段落样式，设置标题、小标题、粗体、斜体、下划线或删除线。阅读纯文字短篇时，字号和留白随篇幅调整。
- **照片**　同一段中，相邻的无图注照片会按原有顺序和比例自动拼排。长按照片可以写图注、调整顺序、拆分或合并照片组。阅读时轻点照片进入全屏，双击或用双指放大。
- **录音**　轻点波形即可播放。沿着波形左右拖动调整播放进度，上下滑动翻看正文。来电或耳机断开时，播放会暂停。再点一下波形，就能从刚才的位置继续听。
- **手绘**　可以调整画笔的颜色和粗细，用橡皮擦掉局部，或撤销上一笔。画好后，长按手绘，选「添加图注」或「编辑图注」。

<details>
<summary>短句、录音和长文的排版</summary>

<p align="center">
  <a href="Screenshots/short-note.webp"><img src="Screenshots/short-note.webp" width="32%" alt="一句话的字号和留白"></a>
  <a href="Screenshots/voice-note.webp"><img src="Screenshots/voice-note.webp" width="32%" alt="段落之间的录音播放控件"></a>
  <a href="Screenshots/long-note.webp"><img src="Screenshots/long-note.webp" width="32%" alt="带标题的长文排版"></a>
  <br>
  <sub>短句　·　文字与录音　·　长文</sub>
</p>

</details>

### 日期与封存

页首标明记录的日期。每段末尾都有一行落款，显示动笔时的当地时间。允许定位后，落款会自动带上城市。轻点落款，可以选择附近的地点，也可以自己填上地名。

凌晨 5 点前开始写，默认记在昨天。昨天已经封存时，直接写入今天。书写时轻点页首日期，可以在今天和昨天之间切换，或删除整篇。两天都能编辑时，还可以点开落款，把这一段移到另一天，保留原来的落笔时间。

今天和昨天的记录可以续写、修改或删除。再往前的记录会自动封存。长按「完成」直到圆环走满，可以提前封存整篇。松手或移出按钮可以中途取消。**封存后的记录永久只读。**

## 组合检索

想找去年在杭州录的一段雨声，可以在「搜索」里选好年份，输入 `杭州 雨`，再选「录音」。这两个词可以出现在同一天的不同段落里，比如一段的落款写着「杭州」，另一段的正文里提到了「雨」。

正文、图注、城市和地点都能搜到，另存的段落也包括在内。结果按天列出，摘要中会标出匹配的字。

| 输入 | 搜索结果 |
| --- | --- |
| `杭州 雨` | 用空格分开关键词，查找同一天里提到「杭州」和「雨」的记录。 |
| `杭州 雨 -西湖` | 在上面的结果中，排除当天写过「西湖」的记录。 |
| `下雨` | 先列出写了「下雨」的记录，再列出「下了一夜雨」这样的写法。 |
| `“下雨”` | 用中文或英文双引号查找连续出现的「下雨」两个字。 |

搜索中文词语时，字的顺序要相同，中间合计最多可以隔三个汉字。原词匹配的记录优先显示，每组按时间从近到远排列。

轻点日历图标可以选整年，也可以指定起止日期，首尾两天都算。点选或左右拖动筛选栏上的滑块，可以在「全部」「照片」「录音」「手绘」之间切换。

搜索框留空时，选「照片」可以看到每天的第一条照片图注，切换到「手绘」就能看到手绘图注。当天这类图片都没有图注时，摘要会显示「照片」或「手绘」。

## 主题与字体

轻点首页空白处，打开「主题」。六款主题沿屏幕下方的弧线排列。左右滑动或轻点缩略图，整幅画面会随之变化。缩略图停稳后，应用会记住居中的主题。

<p align="center">
  <a href="Screenshots/theme-arc.webp"><img src="Screenshots/theme-arc.webp" width="32%" alt="首次选景时，天光初霁的缩略图位于浅弧正中"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp" width="32%" alt="一川入梦的水面从连续的波纹渐变为彩色琉璃切面"></a>
  <a href="Screenshots/theme-fragments.webp"><img src="Screenshots/theme-fragments.webp" width="32%" alt="选中吉光片羽时，选景背景、题字和进入按钮随之转为深色主题"></a>
  <br>
  <sub>天光初霁　·　一川入梦的水纹与琉璃　·　吉光片羽</sub>
</p>

选中「一川入梦」后，再点水面、主题名或居中的缩略图，可以在「水纹」和「琉璃」之间切换。「云间朝暮」的光色随当天第一次落笔的时间变化。

<details>
<summary>六款主题的首页</summary>

<p align="center">
  <a href="Screenshots/daybreak.webp"><img src="Screenshots/daybreak.webp" width="32%" alt="天光初霁的白色星云和细星，截自 1.10.1"></a>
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

长按首页菜单里的「主题」，或轻点主题页右上角的齿轮，都可以打开设置。

- 在「正文字体」里，可对照样张选择原版、手写楷体、宋体或细苹方。默认字体是手写楷体。
- 开启「跟随系统切换主题」后，此间集会分别记住上次选的浅色和深色主题。打开「每次随机」，系统切换外观时会从对应的三款主题中随机选取一款。

## 应用锁

在「设置」里开启应用锁后，此间集会加密本机记录、搜索索引和媒体原件。回看时，可以用日记密码、面容 ID，或同时验证两者。切到后台时，应用立即遮住页面，默认一分钟后上锁。自动锁定时间可在设置里调整。

关闭应用锁时如果遇到锁屏，请先解锁 iPhone。若页面仍提示「请解锁 iPhone 后重试」，点「重试」即可重新打开记录。

### 锁定时书写

此间集锁定时，首页会隐藏旧记录。只要 iPhone 已经解锁，拿到手机的人就可以双指展开，写下新内容。点「完成」可以回读刚写的这一段，也可以继续修改。离开后再看这段内容，或要翻阅、搜索旧记录，都需要先解锁此间集。

新内容会单独加密保存，下次解锁时并入对应日期。遇到已经封存的篇目，新写的段落会另存。

<details>
<summary>设置与应用锁（1.8.3 界面）</summary>

<p align="center">
  <a href="Screenshots/theme-settings.webp"><img src="Screenshots/theme-settings.webp" width="32%" alt="主题页右上角的齿轮打开设置"></a>
  <a href="Screenshots/settings.webp"><img src="Screenshots/settings.webp" width="32%" alt="设置中可打开应用锁、加密备份与恢复、导出日记和本机储存空间"></a>
  <a href="Screenshots/app-lock.webp"><img src="Screenshots/app-lock.webp" width="32%" alt="开启应用锁时可选六位数字、自定数字或混合密码"></a>
  <br>
  <sub>主题页的设置入口　·　本机储存空间　·　密码类型</sub>
</p>

</details>

<details>
<summary>解锁方式与恢复密钥</summary>

选择「面容 ID」时，也可以用日记密码解锁。选择「面容与密码」时，两项都要验证。重新录入面容后，先用日记密码解锁，再到应用锁设置里重新授权面容 ID。

应用锁和新备份共用一把恢复密钥。密钥在生成时显示一次，共八组，每组四个字符。请按顺序记下全部字符，按提示回填其中一组。密钥和备份文件分开保管。

面容识别失效时，点「使用恢复密钥」，输入完整密钥，选择「验证设备并解锁」。要重设密码，在同一页点「忘记密码」。两种操作都需要通过 iPhone 的系统身份验证。

</details>

## 备份与导出

在设置里打开「加密备份与恢复」。升级或换手机前，可先在原设备上导出并验证一份备份。

| 操作 | 结果 |
| --- | --- |
| 导出加密备份 | 将全部记录和媒体原件保存为一个加密的 `.diary` 文件。 |
| 选择备份并验证 | 读取整份备份，显示记录天数和原件数量。本机记录保持原样。 |
| 选择备份并恢复 | 补入本机缺少的日期。同一天的内容有差异时，保留本机原文，并列出相应日期。 |

每份备份都用创建时的恢复密钥或密码打开。换机时，新设备可以沿用原来的恢复密钥。

**多设备升级**　从 1.12.1 起，正文和排版样式分开保存。新版可以读取旧版的富文本。多台设备共用一份记录时，请先将各台设备升级到 1.12.1 或更高版本，再继续编辑。1.12.0 能读取正文、日期和封存状态，重新保存时会丢失新格式中的样式。

**补回附件**　在「本机储存空间」里点「检查完整性」，核对记录和附件。发现原件缺失时，点「补回缺失附件」并选择备份。应用会先验证整份文件，再补回原件。

**导出文件**　在「导出日记」里选择单篇、多篇、日期范围或全部记录，再选「纯文字」「文字和原始媒体」或「日记册 PDF」。这些文件以明文保存，照片原件会保留拍摄信息。

导出时，点进度圈里的停止按钮可以取消。文件准备好之前，如果退出导出页面或应用上锁，此间集会停止导出并清理临时文件。

### 在电脑上离线读取备份

用 [`unpack_diary.py`](Tools/unpack_diary.py) 可以把 `.diary` 备份按天导出为 Markdown。照片和手绘嵌在文中，图注跟在图片下方，录音以链接打开。每天一份 `YYYY-MM-DD.md` 文件，媒体原件放在 `media/` 目录里。移动时请保留整个文件夹，文中的链接就能继续使用。

导出的 Markdown 保留标题、小标题、粗体、斜体和删除线。下划线、字色和字号用行内 HTML 表示，可在支持这些样式的阅读器中查看。

<details>
<summary>验证备份和导出 Markdown 的命令</summary>

准备 Python 3.9 或更高版本，在脚本所在的 `Tools` 目录打开终端。将 `日记.diary` 换成实际的备份路径。Windows 上可将 `python3` 换成 `py`。

```sh
python3 -m pip install cryptography
python3 unpack_diary.py 日记.diary --verify
python3 unpack_diary.py 日记.diary --output 我的记录 --json
```

安装好依赖后即可离线操作。按提示输入恢复密钥或旧备份密码。`--verify` 用于验证文件，最后一条命令会新建「我的记录」目录，写入解密后的内容。`--json` 会额外保存一份 `journal.json`，保留完整的样式参数、旧版 RTF 原文、落笔时间、地点和媒体路径。

[备份格式与脚本用法](Tools/FORMAT.md)

</details>

## 从源码运行

此间集适用于 iOS 26 及以上版本的 iPhone。工程使用 Swift 6 和 Xcode 26.3。在 Mac 上，可以从仓库的「Code → Download ZIP」下载源码并解压，也可以用 Git 克隆仓库。

```sh
git clone https://github.com/whygugesooslim/Cijianji.git
cd Cijianji
```

用 Xcode 打开 [Diary.xcodeproj](Diary.xcodeproj)，选择 `Diary` 方案和一台 iPhone 模拟器，按 `⌘R` 运行。首次构建时，Xcode 会联网获取 [SQLCipher.swift 4.22.0](https://github.com/sqlcipher/SQLCipher.swift/tree/4.22.0)，并运行[选景素材生成脚本](Tools/Scenery/bake.sh)，在本机用 Metal 生成背景、缩略图和动画。

在 iPhone 上运行时，把项目构建设置中的 `DIARY_BUNDLE_ID` 改为自己的应用标识，在 `Diary` 目标的 `Signing & Capabilities` 中选择开发团队。

<details>
<summary>iCloud 加密同步</summary>

为应用标识配置 CloudKit，将 `DIARY_CLOUD_CONTAINER` 设为绑定的容器 ID，将 `DIARY_ENTITLEMENTS` 设为 [Config/Cloud.entitlements](Config/Cloud.entitlements)。重新构建后，在设置中开启「iCloud 加密同步」。

正文和附件在设备上加密后上传。多台设备在同一天分别写下的段落，联网后按落笔时间合并。同步使用独立的恢复密钥。在首台设备上保存并核对密钥，在其他设备上用同一 iCloud 账号和这把密钥接入。

[同步测试](Tests/SynchronizationTests.swift)使用内存中的模拟服务验证设备配对、合并和恢复。

</details>

<details>
<summary>运行测试</summary>

按 `⌘U` 运行单元测试和界面测试。测试系统相册和文件选择器时，请使用名称以 `DiaryIntegration-` 开头的专用模拟器，并在相册中放入至少两张样本照片。

在 Mac 上安装 Python 和 `cryptography` 后，可在仓库根目录运行 `python3 -B Tools/test_archive.py`。脚本会用 Swift 生成临时备份，核对离线工具的读取结果。

</details>

## 性能实测

**放大照片（1.12.4）**　在模拟器上同时请求加载同一张照片的两处细节。新版改为依次加载，进程内存峰值降低，加载完两处细节所需的时间有所增加。

| 样本 | 同时加载 | 依次加载 |
| --- | ---: | ---: |
| 加密照片（8,064 × 6,048 像素） | 141 MiB | 98 MiB |
| 未加密全景照片（16,384 × 3,800 像素） | 163 MiB | 111 MiB |

**返回首页（1.12.4）**　在模拟器上分别测量六款主题，首页同时显示七个光点。光效预先绘制完成后，每款主题测量五次，主线程定位和绘制光点的耗时中位数在 0.09～0.28 毫秒之间。[查看测试代码](Tests/PerformanceTests.swift)

**中英文和数字混合检索（1.12.2）**　在模拟器上，用开启应用锁的 3,650 天记录库搜索 `iPhone拍照`、`5公里` 等七个词。每天约 2,048 字，七个词都出现在最早一天的记录里。每个词查三次，取中位数。七个词的查询耗时从优化前的 1.76～1.86 秒降至 62～74 毫秒。计时范围为数据库查询。[查看测试代码](Tests/PerformanceTests.swift)

**富文本保存（1.12.1）**　在一段有 20 处强调的 1,950 字样本中，改用样式范围保存格式后，JSON 大小从 28,172 字节降至 6,910 字节。模拟器上提取样式的平均耗时从 2.2 毫秒降至 0.31 毫秒，共测 20 次，写入数据库的时间另计。

<details>
<summary>早期版本的模拟器实测数据</summary>

**组合检索（1.12.0）**　在 iOS 26.3 模拟器上测量搜索速度。样本共 3,650 天，每天 2,048 字，已开启应用锁。每类查询各测 24 次，从提交查询计时到首批结果返回，包含等待连续输入的时间，界面绘制另计。

| 查询方式 | 首批结果耗时的第 95 百分位 |
| --- | ---: |
| 单个关键词 | 约 154 毫秒 |
| 组合检索 | 约 187 毫秒 |

组合检索期间，测得的进程内存峰值比开始时高 256 KiB，记录库文件大小保持不变。

**地点与照片检索（1.10.0）**　在含 3,650 天记录的加锁库中搜索「河畔」并筛选照片。先筛选媒体、再搜索文字后，这次查询的用时从约 67 毫秒降至约 2 毫秒。

**备份与本机检查（1.9.0）**　下表为两次测量的结果。

| 样本 | 验证备份 | 本机完整性检查 |
| --- | ---: | ---: |
| 1 天记录，含约 64 MiB 的加密附件 | 123–129 毫秒 | 29–30 毫秒 |
| 3,650 天记录，含 2 份原件 | 约 275 毫秒 | 381–387 毫秒 |

读取 64 MiB 附件时，每次处理 1 MiB。两项操作的进程内存峰值增量均低于 3 MiB。

**首屏就绪时间（1.8.3）**　在运行 iOS 26.3.1 的 iPhone 17 模拟器上，从应用开始初始化计时，到选景页或首页就绪为止。优化前后各测三次，取中位数。

| 场景 | 优化前 | 优化后 | 耗时降幅 |
| --- | ---: | ---: | ---: |
| 首次选景 | 410 毫秒 | 285 毫秒 | 30.5% |
| 白天首页 | 571 毫秒 | 403 毫秒 | 29.4% |
| 夜间首页 | 683 毫秒 | 633 毫秒 | 7.3% |

**内存与 CPU 用时**　使用相同的空白记录库，在两个版本上交替测试两轮。每轮依次打开菜单、切换主题、书写、打开相册并回读。

| 指标 | 1.8.2 | 1.8.3 | 降幅 |
| --- | ---: | ---: | ---: |
| 退出选景后的进程内存 | 142.1 MiB | 106.2 MiB | 25.3% |
| 两轮平均内存峰值 | 205.7 MiB | 200.2 MiB | 2.7% |
| 累计 CPU 用时 | 17.46 秒 | 17.02 秒 | 2.5% |

</details>

## 使用许可

此间集原仓库　[https://github.com/whygugesooslim/Cijianji](https://github.com/whygugesooslim/Cijianji)

项目采用[非商业使用许可协议](LICENSE)。分发改版时，须保留原仓库链接和许可声明，注明主要改动，并按同一协议免费提供对应版本的完整源码。商业使用须事先取得书面授权，可通过 [Issues](https://github.com/whygugesooslim/Cijianji/issues) 联系维护者。

主题图像、图标和总览图的使用范围见协议第五条。内置字体采用 [SIL Open Font License 1.1](Diary/Resources/Font-Licenses.txt)，SQLCipher 的许可见[随附声明](Diary/SQLCipher-LICENSE.txt)。

---

## 开发者自述

我常在半夜写东西。等我有空想一想今天的事，往往已经过了零点。

这时候，我心里的「今天」还是刚过完的那一天。假如我在 15 日凌晨零点四十三分动笔，这几行字就写在 14 日那一页上，底下那行小小的落款照实写着「15 日 00:43」。

我很喜欢这一行小字。过几年翻到这里，连着读上几篇，再瞄一眼底下的时间，我大概会觉得好笑。怎么又是半夜？

我以前习惯写在纸上。前几天刚写下的话，翻开来读，有时还觉得难为情。隔上几年，反倒愿意坐下来，一字一句地看。事情的来龙去脉或许还记得，至于自己当时是怎么想的，有时得靠这几行字提醒。

做「一川入梦」的时候，我想到的是梦里的一条长河。我想，等我在这里写了许多年，就可以沿着这条河慢慢往回翻，随手点开一处，看看那一天的我在做些什么。

我喜欢「闲思杂记」这四个字。有时是对一件事的感触，有时是心里一闪而过的念头，写下来也就一句话。「此间」是落笔的此时此地，也是我给自己留的一方小天地。这些零零散散的文字，日子久了，回头一翻，自然就成了一本集子。

说起来，取这个名字还有个缘故。我觉得「此间集」三个字放在一起，挺好听的。
