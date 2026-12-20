# 此间集

此间集是一款 iPhone 个人记录应用。文字、照片、录音和手绘可以放在同一页，按天整理。记录默认保存在本机，离线也能读写。

[下载与安装](https://github.com/whygugesooslim/Cijianji/releases/tag/v1.8.3) · [基本操作](#基本操作) · [主题与字体](#主题与字体) · [记录与排版](#记录与排版) · [应用锁](#应用锁) · [备份与导出](#备份与导出) · [性能实测](#性能实测) · [从源码运行](#从源码运行) · [使用许可](#使用许可) · [开发者自述](#开发者自述)

**1.8.3 更新**　打开应用后，选景和首页更快就绪。翻篇时会提前载入相邻篇目的图片，长录音可以直接拖到想听的位置。在设置中还能查看照片、录音和手绘分别占用了多少空间。[查看性能实测](#性能实测)

适用于 iOS 26 及以上版本的 iPhone。可下载[未签名的 iPhone 安装包](https://github.com/whygugesooslim/Cijianji/releases/download/v1.8.3/Cijianji-1.8.3-iPhone-Unsigned.zip)或 [Xcode 预编译工程](https://github.com/whygugesooslim/Cijianji/releases/download/v1.8.3/Cijianji-1.8.3-Xcode.zip)。IPA 需自行签名，步骤见随包说明。更新前请先在原设备上[导出加密备份](#备份与导出)。

![此间集的首页、浅弧选景、书写与回读、图文与录音、月览和年览，以及六款主题](Screenshots/overview.webp)

<sub>总览图沿用 1.6.0 的首页与选景截图，其余界面截自 1.5.1。图中记录均为演示样本，点击截图或动图可放大查看。</sub>

## 基本操作

首次打开时，「天光初霁」居中。左右滑动屏幕，或轻点下方弧线上的缩略图，整屏画面会随之切换。选好主题，轻点「进入」。

<p align="center">
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp" width="32%" alt="沿浅弧横滑，依次预览天光初霁、一川入梦、星海拾遗、吉光片羽、银汉无声和云间朝暮"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp" width="32%" alt="首页上的两个指印向外分开，羽毛笔落下，画面切到随笔书写页"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp" width="32%" alt="在首页捏合查看当月日期，再捏合查看全年十二个月"></a>
  <br>
  <sub>横滑选景　·　双指展开书写　·　双指捏合查看月览和年览</sub>
</p>

| 功能 | 操作 |
| --- | --- |
| 书写与续写 | 在首页双指向外展开即可书写。内容自动保存。轻点「完成」回读，轻点羽毛笔续写。 |
| 翻阅 | 拖动首页浏览，轻点有记录的位置打开一篇。也可以按住空白处，滑到亮起的位置松手。阅读时左右滑动换篇。 |
| 按日期查找 | 在首页双指捏合进入月览，再捏合进入年览。依次点选月份和日期，回到那一天。 |
| 搜索与随机回看 | 轻点首页空白处，选「搜索」查找正文、图注和另存的段落，或选「随机回看」打开一篇记录。 |
| 换景与设置 | 轻点首页空白处，选「主题」。换景后向下滑动或轻点左上角的关闭按钮返回首页。右上角的齿轮可打开设置。 |

**中文搜索**　搜「下雨」时，先列出包含「下雨」的记录，再列出「下了一夜雨」这样的写法。输入两个或更多汉字时，字序要相同，中间合计最多隔三个汉字。两组结果都按日期从近到远排列，每天只列一条。结果较多时会分批显示，轻点就能读原文。

<details>
<summary>按日期翻阅 · 月览和年览截图</summary>

<p align="center">
  <a href="Screenshots/month.webp"><img src="Screenshots/month.webp" width="40%" alt="月览中的日期分布"></a>
  <a href="Screenshots/year.webp"><img src="Screenshots/year.webp" width="40%" alt="年览中的月份分布"></a>
  <br>
  <sub>月览看日期　·　年览看月份</sub>
</p>

<sub>书写演示由首页手势引导和随笔截图剪辑而成。月览和年览录屏中的蓝色、金色圆点标示双指捏合的方向。</sub>

</details>

## 主题与字体

**浅弧选景**　六款主题沿屏幕下方的浅弧循环排列。滑动时，整屏背景随手势渐变，题字和按钮也随之变换明暗。从首页打开「主题」时，当前主题会居中显示。换景后，缩略图一停稳，选择就会自动保存。

**水纹与琉璃**　选中「一川入梦」后，再轻点水面、居中的缩略图或主题名称，就能在两种水面之间切换。水纹的波光连成一片，琉璃则呈现细小的彩色切面。

<p align="center">
  <a href="Screenshots/theme-arc.webp"><img src="Screenshots/theme-arc.webp" width="32%" alt="首次选景时，天光初霁的缩略图位于浅弧正中"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp" width="32%" alt="一川入梦的水面从连续的波纹渐变为彩色琉璃切面"></a>
  <a href="Screenshots/theme-fragments.webp"><img src="Screenshots/theme-fragments.webp" width="32%" alt="选中吉光片羽时，选景背景、题字和进入按钮随之转为深色主题"></a>
  <br>
  <sub>天光初霁　·　一川入梦的水纹与琉璃　·　吉光片羽</sub>
</p>

「云间朝暮」会根据当天第一次落笔的时间调整光色。开启「跟随系统切换主题」后，应用会分别记住上次手选的浅色和深色主题。开启「每次随机」，系统切换深浅色时会从对应的三款主题中随机选择。

<details>
<summary>查看六款主题的首页实景</summary>

<p align="center">
  <a href="Screenshots/daybreak.webp"><img src="Screenshots/daybreak.webp" width="32%" alt="天光初霁的白色星云与记录光点"></a>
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

在「设置」中打开「正文字体」，可以对照样张，在原版、手写楷体、宋体和细苹方之间切换。

## 记录与排版

同一天可以分多次记录，各段按落笔时间排列。文字、照片、录音和手绘都能单独保存，也可组合使用。停笔片刻或切到后台时，应用会自动保存草稿。

- **文字**　轻点「Aa」调整字号、字色和段落样式。支持标题、小标题、粗体、斜体、下划线和删除线。回读时，纯文字短篇会根据篇幅调整字号和留白。
- **照片**　轻点「＋」选取多张照片。相邻且没有图注的照片按原顺序和比例自动拼排。长按可添加图注、调整顺序、拆分或合并照片组。回读时轻点照片可全屏查看，双击或用双指放大。退出全屏后，正文保留在原来的阅读位置。
- **录音与手绘**　轻点「＋」开始录音或打开画布。长录音按需读取。横向拖动波形可以快进或回听，上下滑动则滚动正文。画布支持换色、调整笔宽、擦除和撤销。
- **时间与地点**　每段保留落笔时的当地日期和时间，切换时区后不变。允许定位后可自动记录城市，也可轻点落款手动添加、修改或移除地点。

<p align="center">
  <a href="Screenshots/writing.webp"><img src="Screenshots/writing.webp" width="32%" alt="书写界面的键盘、正文和落款"></a>
  <a href="Screenshots/reading.webp"><img src="Screenshots/reading.webp" width="32%" alt="同一段文字完成后的阅读排版"></a>
  <a href="Screenshots/photos-audio.webp"><img src="Screenshots/photos-audio.webp" width="32%" alt="按顺序拼排的湖景照片、图注和录音波形"></a>
  <br>
  <sub>随笔书写　·　完成后回读　·　照片拼排与录音</sub>
</p>

<details>
<summary>更多排版示例 · 短句、录音与长文</summary>

<p align="center">
  <a href="Screenshots/short-note.webp"><img src="Screenshots/short-note.webp" width="32%" alt="一句话的字号和留白"></a>
  <a href="Screenshots/voice-note.webp"><img src="Screenshots/voice-note.webp" width="32%" alt="段落之间的录音播放控件"></a>
  <a href="Screenshots/long-note.webp"><img src="Screenshots/long-note.webp" width="32%" alt="带标题的长文排版"></a>
  <br>
  <sub>短句　·　文字与录音　·　长文</sub>
</p>

</details>

### 日期与封存

凌晨 5 点前开始书写，默认记在昨天。若昨天已封存，则写入今天。正在补写的内容可以跨过零点写完。轻点页首日期可切换日期或删除整篇。今天和昨天都能编辑时，轻点落款可在两天之间移动单段内容，保留原落笔时间。

今天和昨天尚未封存的记录可补写、修改或删除。更早的记录只供阅读，未记录的日期不能再补写。

**长按「完成」直到进度环走满，整篇会永久封存，无法再修改或删除。** 提前松手或滑出按钮可取消。

## 隐私、备份与导出

轻点首页空白处，选择「主题」，再点右上角的齿轮进入设置。

<details>
<summary>查看 1.8.3 实测截图 · 设置与应用锁</summary>

<p align="center">
  <a href="Screenshots/theme-settings.webp"><img src="Screenshots/theme-settings.webp" width="32%" alt="主题页右上角的齿轮打开设置"></a>
  <a href="Screenshots/settings.webp"><img src="Screenshots/settings.webp" width="32%" alt="设置中可打开应用锁、加密备份与恢复、导出日记和本机储存空间"></a>
  <a href="Screenshots/app-lock.webp"><img src="Screenshots/app-lock.webp" width="32%" alt="开启应用锁时可选六位数字、自定数字或混合密码"></a>
  <br>
  <sub>主题页的设置入口　·　设置与本机储存空间　·　选择密码类型</sub>
</p>

</details>

### 应用锁

在「应用锁」中轻点「开启应用锁」，设置独立的日记密码。通过面容 ID 验证后，按提示抄下恢复密钥，回填其中一组字符。密码类型默认选择「六位数字」。新设的自定数字密码至少六位，混合密码至少八个字符。旧版已设置的密码可以继续使用。

开启后，应用会加密本机的记录、搜索索引、照片、录音和手绘。切出应用时，屏幕上的内容会立即被遮住。重新启动应用、检测到锁屏或离开满一分钟后，需用面容 ID 和日记密码解锁。连续输错密码时，重试前的等待时间会逐步延长。

开启或关闭应用锁时，应用会先检查剩余空间，再转换记录和附件。转换期间可以查看进度，在切换到新副本前可以取消。若空间不足，原件会保留，腾出空间后即可重试。

**忘记日记密码**　轻点「忘记密码」，用面容 ID 和恢复密钥重设。每份密钥只显示一次，更改或重设密码并确认新密钥后，旧密钥随即失效。

### 本机储存空间

打开「本机储存空间」，可分类查看正文和索引、照片、录音、手绘的大小。同一份原件被多处引用时只统计一次。「清除图片缓存」释放的是阅读时占用的内存，原件仍留在本机，离线也能查看。

### 备份与导出

- **加密备份**　在「加密备份与恢复」中选择「备份」，设置独立的备份密码，轻点「导出加密备份」。把包含全部记录和原始媒体的 `.diary` 文件保存到应用之外。换机时需要这个文件和备份密码。
- **恢复**　在同一面板选择「恢复」，输入备份密码，轻点「选择备份并恢复」。只补入缺少的日期。同一天的内容有差异时，保留本机原文并提示有差异的日期。
- **导出**　打开「导出日记」，可选全部、单篇、日期范围或多选，再选择「纯文字」「文字和原始媒体」或「日记册 PDF」。即使开着应用锁，这些导出文件也不加密，照片原件保留拍摄信息。

### iCloud 同步

**发布页的两个下载包均未配置 iCloud 同步。** 自行[从源码构建](#从源码运行)并配置 CloudKit 后，可以开启「iCloud 加密同步」。正文和附件先在设备上加密，再上传。多台设备在同一天离线写下的不同段落，联网后按落笔时间合并。主动封存后，其他设备上另写的内容可单独查看。

首台设备会显示八组同步恢复密钥。按顺序保存并核对后，在新设备上用同一 iCloud 账号和这份密钥接入。应用锁的恢复密钥用于重设日记密码，备份密码用于打开 `.diary` 文件，两者都不能代替同步恢复密钥。

## 性能实测

以下数据来自 iPhone 17 模拟器，系统为 iOS 26.3.1。

**首屏就绪时间**　从应用开始初始化计时，到选景页或首页就绪为止。在 1.8.3 的首屏优化前后各测 3 次，取中位数。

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

## 从源码运行

项目使用 Swift 6 和 Xcode 26.3。首次从源码构建需要联网，Xcode 会通过 Swift Package Manager 获取 [SQLCipher.swift 4.22.0](https://github.com/sqlcipher/SQLCipher.swift/tree/4.22.0)。依赖版本已写入 [Package.resolved](Diary.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved)。发布页的两个下载包已包含 SQLCipher。

首次构建时，`Diary` 方案会自动运行[选景素材生成脚本](Tools/Scenery/bake.sh)，在本机生成全屏背景、缩略图和三段无声动画。生成过程需要 Metal 支持，素材和相关代码没有变化时会复用本地缓存。

1. 打开 [Diary.xcodeproj](Diary.xcodeproj)，选择 `Diary` 方案和 iPhone 模拟器，按 `⌘R` 运行。
2. 在真机上运行时，先将项目构建设置中的 `DIARY_BUNDLE_ID` 改为自己的唯一标识，再在 Diary 目标的 Signing & Capabilities 中选择开发团队。
3. 如需启用同步，为该应用标识配置 CloudKit，将 `DIARY_CLOUD_CONTAINER` 设为绑定的容器 ID，将 `DIARY_ENTITLEMENTS` 设为 [Config/Cloud.entitlements](Config/Cloud.entitlements)。当前同步验证使用模拟数据，真实 CloudKit 容器的双机配对、换号与生产环境仍待验证。

按 `⌘U` 运行单元测试和界面测试。涉及系统相册和文件选择器的测试只在名称以 `DiaryIntegration-` 开头的专用模拟器中执行。照片导入测试需要相册中至少有两张样本图片。

## 使用许可

此间集公开完整源码，采用[非商业使用许可协议](LICENSE)。原仓库为 [https://github.com/whygugesooslim/Cijianji](https://github.com/whygugesooslim/Cijianji)。

- 个人学习、编译和修改自用，无需公开改动。
- 非商业发布改版时，须注明基于「此间集」修改，简述主要改动，保留原仓库链接和许可声明，并按同一协议免费提供对应版本的完整源码。
- 商业用途须事先取得书面授权。可通过原仓库的 [Issues](https://github.com/whygugesooslim/Cijianji/issues) 联系维护者。

个人创作、保存或导出的内容不受本协议约束。主题图片、图标和总览图的使用范围见协议第五条。两款内置字体沿用 [SIL Open Font License 1.1](Diary/Resources/Font-Licenses.txt)，SQLCipher 遵循其[随附许可](Diary/SQLCipher-LICENSE.txt)。

---

## 开发者自述

我常常要等到明天，才有空想一想今天。

下了班，忙完手头的事，往床上一躺，终于可以安安静静地理一理自己的思绪。一看时间，已经过了零点。

一天下来，听了许多人说话，也读了许多别人写的东西。这个人怎么看，那个人怎么想，我都知道了。到了这会儿，才想起来问问自己。

我呢？我今天想了些什么？

我以前习惯写在纸上。如今，要常常腾出一段工夫，坐下来摊开本子慢慢写，倒有些奢侈。说来好笑，最初想换到手机上写，理由还要简单些。我嫌自己的字太丑了。

我又偏爱自己动手。为了让自己愿意在手机上写几行字，我一个人借助 AI 做了此间集。

我很在意云缝里透出来的那一点光，河面上漾开的那一道水纹。打开它，看见一片自己喜欢的天色，兴许就有了动笔的兴致。至于写下来的话美不美，我倒不在意。等到真的动了笔，我还希望那片费了许多心思的天色能退到纸背后去。眼前最清楚的，是刚刚写下、还没想好怎么接下去的那半句话。

过了零点才写下的几行字，我愿意把它们留在昨天那一页。落款却得照实写。页首的大字记着我写的是哪一天。底下那行小字，记着我到几点才有了这么一会儿属于自己的时间。

翻旧本子时，前几天写的话常常看得我难为情，恨不得赶紧删掉。几年前写的，倒肯坐下来，一字一句地读，有时候读着读着还会笑。可要是由着几天后的我把它删了，几年后的我，上哪儿去读呢？

所以，我只给自己留了今天和昨天来改。再往前，就让当时的我把话留在当时。今天若有了不同的想法，正好写在今天。

写在纸上，过了十年，想读的时候把本子翻开就好。换到手机上写，我也想有这份踏实。哪天想换个地方写了，这些年的文字、照片和声音，都能一起带走。我希望自己写下的东西，能比用来写它的软件留得更久。

我喜欢「闲思杂记」这四个字。想到什么就记一点，没写的日子，也不欠谁一篇。

「此间」是落笔的此时此地，也是给自己留的这一方小天地。至于那个「集」字，倒用不着着急。也许多年以后，有一晚，原本只想随手翻翻，却一页一页地看到了深夜。合上时才发觉，原来这些年，自己已经写了这么多。

连这篇自述，我也请 AI 帮忙整理了。可我越发觉得，在这样一个时代，一个人还愿意停一停，用自己的话写一点自己的事，实在很难得。

如果你也有些话想留给自己，欢迎来这里写写。哪怕只有一句。
