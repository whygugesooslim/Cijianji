# 此间集

此间集是一款 iPhone 个人记录应用，支持文字、照片、录音和手绘。内容按天整理，默认保存在本机，离线可读写。

[下载与安装](https://github.com/whygugesooslim/Cijianji/releases/latest) · [操作演示](#基本操作) · [记录与排版](#记录与排版) · [六景预览](#主题与字体) · [从源码运行](#从源码运行) · [使用许可](#使用许可) · [开发者自述](#开发者自述)

支持 iOS 26 及以上版本。发布页提供未签名的 iPhone 安装包和 Xcode 预编译工程。安装 IPA 需自行签名，步骤见随包说明。

![此间集的六款主题，以及选景、书写、图文与录音、月览和年览界面](Screenshots/Cijianji.png)

<sub>动图和截图使用演示内容，点击单张图片可放大查看。</sub>

## 基本操作

首次打开时，转动轮盘选择主题，轻点「进入」。

<p align="center">
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/6083ca9e961664017df1c9e8c56eea25bdf06dee/Demos/spread-to-write.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/6083ca9e961664017df1c9e8c56eea25bdf06dee/Demos/spread-to-write.webp" width="32%" alt="首页的两个指印向外分开，羽毛笔落下，画面切到一则正在书写的随笔"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/6083ca9e961664017df1c9e8c56eea25bdf06dee/Demos/pinch-calendar.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/6083ca9e961664017df1c9e8c56eea25bdf06dee/Demos/pinch-calendar.webp" width="32%" alt="在首页双指捏合查看当月的日期，再捏合查看一年的十二个月"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/6083ca9e961664017df1c9e8c56eea25bdf06dee/Demos/theme-wheel.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/6083ca9e961664017df1c9e8c56eea25bdf06dee/Demos/theme-wheel.webp" width="32%" alt="转动六景轮盘，从天光初霁切换到吉光片羽、云间朝暮，再回到天光初霁"></a>
  <br>
  <sub>双指展开书写　·　捏合查看月览和年览　·　转动轮盘切换主题</sub>
</p>

| 功能 | 操作 |
| --- | --- |
| 书写与续写 | 在首页双指向外展开。内容自动保存。轻点「完成」回读，轻点羽毛笔续写。 |
| 翻阅 | 拖动首页浏览，轻点有记录的位置打开一篇。也可按住空白处，滑到亮起的位置松手。阅读时左右滑动换篇。 |
| 按日期查找 | 在首页双指捏合进入月览，再捏合进入年览。点选月份和日期，定位到某一天。 |
| 搜索与随机回看 | 轻点首页空白处，选「搜索」查找正文和图注，或选「随机回看」打开一篇记录。 |
| 主题与设置 | 轻点首页空白处，选「主题」切换场景。轻点主题页右上角的齿轮进入设置。 |

<details>
<summary>选景、月览和年览截图 · 动图说明</summary>

<p align="center">
  <a href="Screenshots/theme-wheel.webp"><img src="Screenshots/theme-wheel.webp" width="32%" alt="首次选景时的六景轮盘"></a>
  <a href="Screenshots/month.webp"><img src="Screenshots/month.webp" width="32%" alt="月览中的日期分布"></a>
  <a href="Screenshots/year.webp"><img src="Screenshots/year.webp" width="32%" alt="年览中的月份分布"></a>
  <br>
  <sub>首次选景　·　月览　·　年览</sub>
</p>

<sub>书写演示由首页的手势引导与随笔截图剪辑而成。月览和年览录屏中的蓝色、金色圆点用来标示捏合方向。</sub>

</details>

## 记录与排版

同一天可以分多次记录，各段按落笔时间排列。文字、照片、录音和手绘都能单独保存，也可组合使用。

- **文字**　轻点「Aa」调整字号、字色和段落样式。支持标题、小标题、粗体、斜体、下划线和删除线。回读时，纯文字短篇会根据篇幅调整字号和留白。
- **照片**　轻点「＋」选取多张照片。相邻且没有图注的照片按原顺序和比例自动拼排。长按可添加图注、调整顺序、拆分或合并照片组。
- **录音与手绘**　轻点「＋」开始录音或打开画布。回听时可拖动波形调整进度。画布支持换色、调整笔宽、擦除和撤销。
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

凌晨 5 点前开始书写，默认记在昨天。若昨天已封存，则写入今天。轻点页首日期可切换日期或删除整篇。今天和昨天都能编辑时，轻点落款可在两天之间移动单段内容，保留原落笔时间。

今天和昨天尚未封存的记录可补写、修改或删除。更早的记录只供阅读，未记录的日期不能再补写。

**长按「完成」直到进度环走满，整篇会永久封存，无法再修改或删除。** 提前松手或滑出按钮可取消。

### 主题与字体

六款主题分为浅色和深色两组。跟随系统切换深浅色时，可分别保留上次选择的主题，也可开启「每次随机」。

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

「云间朝暮」根据当天首次落笔的时间调整光色。「一川入梦」可在水纹与琉璃之间切换。设置中的「正文字体」提供原版、手写楷体、宋体和细苹方四种选项。

<details>
<summary>1.5.2 界面细节 · 主题轮盘与分段选择</summary>

<p align="center">
  <a href="Screenshots/controls.webp"><img src="Screenshots/controls.webp" width="88%" alt="1.5.2 浅色与深色轮盘、段落样式、密码类型、备份与恢复和导出范围"></a>
</p>

</details>

## 隐私、备份与导出

- **应用锁**　开启后，锁屏立即上锁。切到后台会先遮挡内容，满一分钟后上锁。解锁需要面容 ID 和独立密码。恢复密钥只显示一次，请单独保管。
- **加密备份**　备份包含全部记录和原始媒体，使用独立的备份密码。恢复时只补入缺少的日期。同一天的内容有差异时，保留本机原文并列出冲突。
- **导出**　可选择单篇、多篇、连续日期或全部记录，导出为纯文字、包含原始媒体的文件夹或 PDF。导出文件不加密，照片原件保留拍摄信息。
- **iCloud 同步**　发布页的安装包和预编译工程均未配置 iCloud 同步。自行从源码构建并配置 CloudKit 后，可开启加密同步。不同设备在同一天写下的内容，联网后按落笔时间合并。主动封存后，其他设备上另写的内容可单独查看。

## 从源码运行

项目使用 Swift 6 和 Xcode 26.3。

1. 打开 [Diary.xcodeproj](Diary.xcodeproj)，选择 `Diary` 方案和 iPhone 模拟器，按 `⌘R` 运行。
2. 在真机上运行时，先将项目构建设置中的 `DIARY_BUNDLE_ID` 改为自己的唯一标识，再在 Diary 目标的 Signing & Capabilities 中选择开发团队。
3. 如需启用同步，为该应用标识配置 CloudKit，将 `DIARY_CLOUD_CONTAINER` 设为绑定的容器 ID，将 `DIARY_ENTITLEMENTS` 设为 [Config/Cloud.entitlements](Config/Cloud.entitlements)。

按 `⌘U` 运行单元测试和界面测试。涉及系统相册和文件选择器的测试只在名称以 `DiaryIntegration-` 开头的专用模拟器中执行。照片导入测试需要相册中至少有两张样本图片。

## 使用许可

此间集公开完整源码，采用[非商业使用许可协议](LICENSE)。原仓库为 [https://github.com/whygugesooslim/Cijianji](https://github.com/whygugesooslim/Cijianji)。

- 个人学习、编译和修改自用，无需公开改动。
- 非商业发布改版时，须注明基于「此间集」修改，简述主要改动，保留原仓库链接和许可声明，并按同一协议免费提供对应版本的完整源码。
- 商业用途须事先取得书面授权。可通过原仓库的 [Issues](https://github.com/whygugesooslim/Cijianji/issues) 联系维护者。

个人创作、保存或导出的内容不受本协议约束。主题图片、图标和总览图的使用范围见协议第五条。两款内置字体沿用 [SIL Open Font License 1.1](Diary/Resources/Font-Licenses.txt)。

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
