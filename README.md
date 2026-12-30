<div align="center">

中文 · [English](README_EN.md)

# 此间集

**天地之大，我取此间。无意著书，偶然成集。**

写几句话，放一张照片，留一段声音或一幅手绘。写过的日子，散在云层、星河与水面里。<br>
此间集是 iPhone、iPad 和 Mac 上的个人日记本。日记默认留在本机，无需注册账号。

**2.0.3（53）** · [三端源码 · main](https://github.com/whygugesooslim/Cijianji/tree/main) · [下载源码 ZIP](https://github.com/whygugesooslim/Cijianji/archive/refs/heads/main.zip) · [从源码运行](#从源码运行)

<p>
  <img src="https://img.shields.io/badge/平台-iOS%2026+%20%7C%20iPadOS%2026+%20%7C%20macOS%2026+-2E465E?style=flat-square" alt="iOS 26+ | iPadOS 26+ | macOS 26+">
  <img src="https://img.shields.io/badge/技术栈-Swift%206%20%C2%B7%20Metal%20%C2%B7%20SQLCipher-4A6075?style=flat-square" alt="Swift 6 · Metal · SQLCipher">
  <a href="LICENSE"><img src="https://img.shields.io/badge/许可协议-非商业使用许可%201.0-6B7B8C?style=flat-square" alt="此间集非商业使用许可协议 1.0"></a>
</p>

[三端体验](#三端体验) · [六景与手势](#六景与手势) · [书写与封存](#书写时间与封存) · [检索与回看](#那年今日与组合检索) · [隐私与备份](#隐私同步与备份) · [使用许可](#使用许可) · [开发者自述](#开发者自述)

</div>

![此间集 1.15.0 总览：天光初霁首页、初次选景、光尘汇聚、书写、图文与录音、月览、年览以及全部六款主题](Screenshots/overview.webp)

<sub>总览和下方截图展示的是早期版本中的示例日记，手势动图也沿用早期演示。</sub>

## 从源码运行

三个平台共用 `main` 分支。请在 Mac 上用 **Xcode 26.3 或更高版本** 打开解压后的 [Diary.xcodeproj](Diary.xcodeproj)，也可以直接克隆源码。

```sh
git clone --branch main https://github.com/whygugesooslim/Cijianji.git
cd Cijianji
open Diary.xcodeproj
```

| 平台 | Xcode 方案 | 运行目标 |
| --- | --- | --- |
| iPhone、iPad | `Diary` | iOS 26 或 iPadOS 26 及以上的模拟器或设备 |
| Mac | `DiaryMac` | My Mac，macOS 26 或更高版本 |

选好方案和运行目标后按 `⌘R`。两个应用都直接引用随仓库提供的本地 Swift 包 [DiaryDomain](DiaryDomain/Package.swift)，共用日期、落笔、封存和合并规则。保留它与工程的相对位置即可，无须单独安装。首次构建需联网获取 [SQLCipher.swift](https://github.com/sqlcipher/SQLCipher.swift/tree/4.22.0)。两个方案都会自动[准备选景图](Tools/Scenery/bake.sh)，Mac 方案还会[生成应用图标](Tools/mac_icon.py)。

构建 Mac Release 版时，请在 Xcode 中选择开发团队，用同一团队的 Apple Development 证书签署应用和 SQLCipher（在 Xcode 26.3 下实测，本地临时签名可以运行默认的 Debug 版，Release 版启动时却无法加载 SQLCipher）。

**更新已有安装时，保留原应用标识、签名团队、钥匙串访问权限和已有的编译条件（包括原先设置的 `DIARY_MAC_LOCAL_KEYCHAIN`）。** 更新前，先在原应用中导出并验证加密备份，确认已妥善保存对应的恢复密钥。

<details>
<summary>首次安装与 Mac 钥匙串设置</summary>

iPhone 和 iPad 模拟器无需个人签名配置。用自己的团队签名时，在 Xcode 登录 Apple 账号，将 [Config/Local.xcconfig.example](Config/Local.xcconfig.example) 复制为 `Config/Local.xcconfig`，填入自己的 `DIARY_BUNDLE_ID` 和 `DEVELOPMENT_TEAM`。[工程配置](Config/Diary.xcconfig)会读取这个本地文件，Mac 目标自动为应用标识加上 `.mac`。

首次在 Mac 上本地运行，选 `DiaryMac` 和 My Mac，直接按 `⌘R` 即可使用文件夹同步。默认构建根据签名权限保存同步密钥，有钥匙串访问组或应用标识权限时使用数据保护钥匙串，两者都没有时使用登录钥匙串。已设置 `DIARY_MAC_LOCAL_KEYCHAIN` 的版本继续使用登录钥匙串。权限无法确认时会提示，读写失败时不会切换钥匙串。快捷解锁另需可用的生物识别和数据保护钥匙串权限。

若首次连接中断，原文件夹里已有 `Cijian.sync`，请选择「加入已有同步」，选回原文件夹。需要输入密钥时，请填写原来的八组同步恢复密钥。备份恢复密钥不能代替它。

</details>

<details>
<summary>随源码提供的测试</summary>

在 Xcode 里按 `⌘U` 运行所选方案的测试。`Diary` 包含[单元测试](Tests/)和[界面测试](UITests/)，`DiaryMac` 包含 [Mac 测试](MacTests/)。

[系统相册和文件选择器测试](UITests/IntegrationTests.swift)只在名称以 `DiaryIntegration-` 开头的专用模拟器上运行。测相册前，请先向模拟器相册导入至少两张合成图片。[iPad 转屏测试](UITests/PadTests.swift)也需要名称带此前缀的 iPad 模拟器。

在仓库根目录用 `swift test --package-path DiaryDomain` 可单独测试[日记规则](DiaryDomain/Tests/)。在 Mac 上安装下文的 Python 依赖后，可用 `python3 -B Tools/test_archive.py` [核对 Swift 写出的备份与 Python 读取结果](Tools/test_archive.py)。

</details>

<details>
<summary>历史性能样本</summary>

以下测量使用合成样本。更多数据见[早期主线的性能基线](https://github.com/whygugesooslim/Cijianji/blob/86d948f4b05b05b59bbb44d8a094c9f54b430a3f/README.md#性能基线)。

- **1.14.4，iPhone 模拟器。** 在加锁库中将同一张 900 × 675 像素的 JPEG 存为 200 张图片。以 393 × 852 点、3 倍显示的视口分步滚动，往返一次。图片共进入可见区 384 次，每次都已就绪，位图缓存峰值约 31.5 MiB。
- **1.15.0（49），Mac 调试版。** 在同一隔离库模拟两个窗口，一个主动封存含 240 张 64 × 64 像素 PNG 的草稿，另一个读取未缓存的纯文字日记。改为异步核对原件后，**另一窗口的读取等待时间**在应用锁开启时由 57.60 降至 0.24 毫秒，关闭时由 39.70 降至 0.21 毫秒。每种条件下改动前后各测三次，取中位数。

</details>

## 三端体验

各个窗口分别记住阅读位置。同一份本机日记库一次只允许一个窗口书写。在另一窗口点羽毛笔，会回到正在写的窗口。

- **iPhone** 上双指展开即可写。回读时左滑看更早一篇，右滑看更近一篇，跳过没写的日子。
- **iPad** 上可把旧篇留在左边，一边看一边写。窗口变窄时，点日期在两篇之间切换。手绘可以直接插入正文。
- **Mac** 上把指针移到星光处，按住空格暂读，松开回到星空，按回车留下全文。按住 Shift 点选一篇可留作参照。

<p align="center">
  <a href="Screenshots/showcase-platforms.webp"><img src="Screenshots/showcase-platforms.webp" width="100%" alt="三端体验实景：左上 iPad 横屏对页对照书写，右上 Mac 宽窗双栏检索与实时预读，左下 Mac 按住 Shift 双页并读，右下 iPad 横屏单页沉浸书写"></a>
  <br>
  <sub>左上：iPad 横屏对页对照书写　·　右上：Mac 宽窗双栏检索与预读　·　左下：Mac 双页并读　·　右下：iPad 单页沉浸书写</sub>
</p>

<details>
<summary>Mac 常用快捷键</summary>

| 快捷键 | 操作 |
| --- | --- |
| `⌘N` / `⌘↩` | 写下此刻 / 完成书写 |
| `⇧⌘N` | 新建窗口 |
| `⌘F` | 检索。用上下键预读结果，按回车打开全文 |
| `⌘Y` / `⇧⌘T` | 时间总览 / 选择主题 |
| `←` / `→` | 阅读时翻篇，焦点在录音波形上时后退或前进五秒 |
| `⇧⌘P` / `⇧⌘I` | 阅读时留作参照 / 书写时加入照片 |
| `⇧⌘L` | 已启用应用锁时立即上锁 |
| `Esc` | 回到上一步 |

</details>

## 六景与手势

轻点空白，打开主题、检索和随机回看。iPad 和 Mac 还可以点羽毛笔开写。在「天光初霁」或三款暗景里按住空白，光尘会向写过日记的地方汇聚。手指慢慢滑到亮处，松开就能读，移开则取消。

<p align="center">
  <a href="Screenshots/showcase-sky-dust.webp"><img src="Screenshots/showcase-sky-dust.webp" width="96%" alt="天光初霁首页、白昼光尘汇聚与银汉无声光尘汇聚"></a>
  <br>
  <sub>天光初霁　·　白昼光尘汇聚　·　银汉无声光尘汇聚</sub>
</p>

在 iPhone 或 iPad 首页捏合一次看月览，再捏合看年览。点月份回到那一个月，点日期读当天的日记。

<details>
<summary>月览、年览与手势演示</summary>

<p align="center">
  <a href="Screenshots/showcase-calendar.webp"><img src="Screenshots/showcase-calendar.webp" width="72%" alt="2026 年十二月月览与全年楷体年览"></a>
  <br>
  <sub>月览（点日直读）　·　年览（楷体月份）</sub>
</p>

早期演示 · [浅弧选景](https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp) · [双指展开书写](https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp) · [连续捏合缩放](https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp)

</details>

## 书写、时间与封存

每天一篇，可以分几次写。落款记下动笔时的当地时间，也可以留下城市或地点。停笔后自动存稿，点「完成」回读，点羽毛笔续写。

- **凌晨写日记。** 开始书写时如果没选日期，默认按当地时间选页。凌晨五点前写在昨天，五点起写在今天。默认那天已封存就尝试另一天。手动选定的日期不会自动改换，写到五点也不会中途换页。
- **修改和封存。** 今天和昨天未封存的日记可以改写或删除。两天都可写时，点落款能把一段移到另一天。更早的日记自动封存，只能回看。也可长按「完成」直到圆环走满，提前封存整篇。
- **照片和手绘。** 同段相邻且没有图注的照片按原序和比例拼排。长按可调序或加图注。手绘以透明 PNG 插入，保留画布上的留白。
- **录音。** 系统录音器 `AVAudioRecorder` 先把声音录到临时文件。iPhone 和 iPad 上的临时文件受系统完整文件保护。录音结束后分块入库，若启用了应用锁，保存时逐块加密，播放时按需解密。保存中断后，应用在下次取得访问权限时尝试补入录音。

<p align="center">
  <a href="Screenshots/showcase-writing.webp"><img src="Screenshots/showcase-writing.webp" width="96%" alt="书写界面、随笔阅读与照片拼排录音"></a>
  <br>
  <sub>书写　·　阅读　·　照片拼排、图注与录音</sub>
</p>

<details>
<summary>短句、录音与长文排版</summary>

<p align="center">
  <a href="Screenshots/showcase-typography.webp"><img src="Screenshots/showcase-typography.webp" width="96%" alt="短句自适应字号、图文与录音混排、长文层次排版示例"></a>
  <br>
  <sub>短句自适应字号　·　图文与录音混排　·　长文层次</sub>
</p>

</details>

## 那年今日与组合检索

往年今天写过日记时，轻点首页空白就能看到「那年今日」。点题字从最近一年读起，或选年份直达。当天读过后，首页收起提示，清空检索词和筛选条件仍可重看。

检索会查原页和另存页的正文、图注、城市与地点。可以按整年、起止日期或媒体类型缩小范围。只设筛选条件时，按篇列出结果。

| 试着输入 | 会找到什么 |
| --- | --- |
| `杭州 雨 -西湖` | 同一天里有「杭州」和「雨」，又没提到「西湖」。城市和正文可以分别命中 |
| `下雨` | 先找连续的「下雨」，再找「下了一夜雨」这类中间总共隔开不超过三个汉字的写法 |
| `“下雨”` | 只找连续的「下雨」 |

<p align="center">
  <a href="Screenshots/showcase-search.webp"><img src="Screenshots/showcase-search.webp" width="100%" alt="左侧 iPhone 检索抽屉与那年今日，右侧 Mac 宽窗双栏检索与实时预读高亮"></a>
  <br>
  <sub>iPhone 检索抽屉与「那年今日」　·　Mac 宽窗双栏检索与实时预读</sub>
</p>

## 主题与字体

三款亮景是「天光初霁」「一川入梦」「云间朝暮」，三款暗景是「星海拾遗」「银汉无声」「吉光片羽」。可以跟随系统明暗换景，也可以每次随机选景。选中「一川入梦」后再点水面或题字，可在水纹和琉璃之间切换。

在选景页点齿轮进入设置，可预览手写楷体、原版、宋体和细苹方。换字体只改变本机的显示。

<p align="center">
  <a href="Screenshots/showcase-theme-picker.webp"><img src="Screenshots/showcase-theme-picker.webp" width="72%" alt="天光初霁浅弧选景与吉光片羽深色选景"></a>
  <br>
  <sub>天光初霁浅弧选景　·　吉光片羽深色选景（<a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp">查看「一川入梦」水纹/琉璃切换动图</a>）</sub>
</p>

<details>
<summary>查看全部六景</summary>

<p align="center">
  <a href="Screenshots/showcase-themes.webp"><img src="Screenshots/showcase-themes.webp" width="96%" alt="上排亮景：天光初霁、云间朝暮、一川入梦；下排暗景：星海拾遗、银汉无声、吉光片羽"></a>
  <br>
  <sub>上排：天光初霁 · 云间朝暮 · 一川入梦　｜　下排：星海拾遗 · 银汉无声 · 吉光片羽</sub>
</p>

</details>

## 隐私、同步与备份

启用**应用锁**后，本机的日记库、检索索引和媒体都会加密。可以用日记密码解锁，也可在支持的设备上设置生物识别快捷解锁或双重验证。上锁后仍可写日记，但只能回看这次写下的内容。已结束的暂存稿在认证后合入，若当天已封存，就放进另存页。

应用锁和新建的 `.diary` 加密备份共用一把恢复密钥。文件夹同步另有一把同步恢复密钥。两把密钥各自在生成时显示一次，请分别记下，与备份文件分开保管。忘记日记密码时，需要通过系统设备认证并提供完整的应用锁恢复密钥。

<p align="center">
  <a href="Screenshots/showcase-privacy.webp"><img src="Screenshots/showcase-privacy.webp" width="96%" alt="主题页右上角设置入口、1.15.0 设置总览与密码锁配置页"></a>
  <br>
  <sub>设置入口　·　1.15.0 设置总览　·　应用锁与解锁方式</sub>
</p>

### 在自己的设备间同步

iPhone 和 iPad 从「设置 → 文件夹同步」进入，Mac 从「此间 → 资料与同步…」进入。

1. 首台设备选「创建同步」，在 iCloud 云盘等能跨设备传递文件的位置选一个专用空文件夹。保存并核对同步恢复密钥。
2. 等文件夹传到其他设备，再选「加入已有同步」，选中同一目录，输入同步恢复密钥。仅存在一台设备上的本地目录无法跨设备同步。

正文、附件和删除记录在本机加密后写入目录。各设备保留自己的数据库和索引。写入目录后，另一台设备还要等文件服务传送并完成合入。**删除也会同步，请另做备份。**

在不同设备上分别写下的段落，按落笔时间合为当天的一篇日记。若两台设备离线改了同一段，或一台改写、另一台删除，应用会核对各自修改前的版本。无法确定能否覆盖时，只暂缓合入当天的日记，其他日期继续同步。在 iPhone 或 iPad 点「核对异稿」，在 Mac 点「核对暂缓的日记」，即可逐段查看。能访问同步目录时可选择「保留各稿」。

**从旧版升级。** 新版可读取已有日记，沿用文件夹同步的授权和进度。早期 CloudKit 的授权和进度不迁移。1.14.8 及更早版本缺少逐段改写和删除的完整记录，重新保存还可能丢失另存稿未封存的标记。新版会保护封存状态不明的另存稿。所有设备升级前，请避免在不同设备上同时修改或删除同一段。

### 备份与恢复

加密备份收录已存入本机日记库的原页、另存页和引用的原件。待核对的同步来稿只留在原库，此时仍可备份已入库的日记。若要一并转移这些来稿，请先核对并合入再备份。上锁期间写的暂存稿尚未合入，或录音仍待恢复时，要先处理完才能生成完整备份。

恢复时只补本机缺失或仅剩删除记录的日期。已有日记若与备份不同，会保留本机内容并列出日期。也可以只补回经核对相符的缺失原件。旧备份仍需当时的密钥或原密码。

日记可另行导出为纯文字、文字带原件或 PDF。PDF 中的录音只显示波形和时长。电脑上可用 [Python 读取程序](Tools/unpack_diary.py)离线核验备份，或解出按天排列的 Markdown、媒体原件和可选的阅读版 JSON。**要恢复到应用，请保留原始 `.diary` 文件和对应凭据。**

<details>
<summary>在电脑上离线读取备份</summary>

先准备 Python 3.9 或更高版本并安装 `cryptography`。下面以仓库根目录中的 `journal.diary` 为例。按提示输入密钥或原密码，解包时选一个尚不存在的输出目录。解出的文件是明文。

```sh
python3 -m pip install cryptography
python3 Tools/unpack_diary.py journal.diary --verify
python3 Tools/unpack_diary.py journal.diary --output MyJournal --json
```

后两条命令可离线运行。Windows 可用 `py` 代替 `python3`。详见[备份格式与读取说明](Tools/FORMAT.md)。

</details>

## 使用许可

原项目 **此间集** · 原仓库 [https://github.com/whygugesooslim/Cijianji](https://github.com/whygugesooslim/Cijianji)

[此间集非商业使用许可协议 1.0](LICENSE)允许非商业使用和修改。个人或组织内部的非商业修改无需公开。对外分发须保留来源、完整许可与相关声明。分发改版还须说明主要改动，明确区别于原版，并按同一协议免费提供对应的完整源码。商业使用须事先取得书面许可，可通过 [Issues](https://github.com/whygugesooslim/Cijianji/issues) 联系维护者。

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
