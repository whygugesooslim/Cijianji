<div align="center">

中文 · [English](README_EN.md)

# 此间集

**天地之大，我取此间。无意著书，偶然成集。**

一款本地优先、零账号的个人记录应用，原生支持 **iPhone、iPad 与 Mac**。<br>
在六款实时绘制的时空景物中安放文字、照片、录音与手绘；以端到端加密文件夹跨端同步，以公开格式的 `.diary` 加密归档永久留存。

<p>
  <a href="https://github.com/whygugesooslim/Cijianji/releases/latest"><img src="https://img.shields.io/badge/iPhone%20正式版-v1.14.7-9A723A?style=flat-square" alt="iPhone 正式版 v1.14.7"></a>
  <a href="https://github.com/whygugesooslim/Cijianji/tree/preview/three-platforms"><img src="https://img.shields.io/badge/三端预览-v1.15.0_(49)-5C6F82?style=flat-square" alt="iPhone · iPad · Mac 预览 v1.15.0 (49)"></a>
  <img src="https://img.shields.io/badge/平台-iOS%2026+%20%7C%20iPadOS%2026+%20%7C%20macOS%2026+-2E465E?style=flat-square" alt="iOS 26+ | iPadOS 26+ | macOS 26+">
  <img src="https://img.shields.io/badge/技术栈-Swift%206%20%C2%B7%20Metal%20%C2%B7%20SQLCipher-4A6075?style=flat-square" alt="Swift 6 · Metal · SQLCipher">
  <a href="LICENSE"><img src="https://img.shields.io/badge/许可协议-非商业使用许可%201.0-6B7B8C?style=flat-square" alt="此间集非商业使用许可协议 1.0"></a>
</p>

[快速获取](#快速获取) · [三端体验](#三端体验) · [六景与手势](#六景与手势) · [书写与封存](#书写时间与封存) · [检索与那年今日](#那年今日与组合检索) · [隐私与同步](#隐私同步与备份) · [从源码运行](#从源码运行) · [开发者自述](#开发者自述)

</div>

![此间集 1.15.0 总览：天光初霁首页、初次选景、光尘汇聚、书写、图文与录音、月览、年览以及全部六款主题](Screenshots/overview.webp)

---

## 快速获取

> 当前 GitHub 仅发布源码（暂未附预编译安装包），需在 Mac 上用 **Xcode 26.3+** 编译运行；无需注册任何账号。

| 版本 | 适用设备 | 直达入口 | Xcode 运行方式 |
| --- | --- | --- | --- |
| **iPhone 正式版（1.14.7）** `当前分支` | iPhone（iOS 26+） | [发布说明](https://github.com/whygugesooslim/Cijianji/releases/latest) · [源码 ZIP](https://github.com/whygugesooslim/Cijianji/archive/refs/tags/v1.14.7.zip) · [构建步骤](#从源码运行) | 打开工程选 `Diary` → 选 iPhone 按 `⌘R` |
| **三端预览版（1.15.0）** | **iPhone · iPad · Mac**（26+） | [查看三端分支](https://github.com/whygugesooslim/Cijianji/tree/preview/three-platforms) · [发布说明](https://github.com/whygugesooslim/Cijianji/releases/tag/v1.15.0-preview.2) · [源码 ZIP](https://github.com/whygugesooslim/Cijianji/archive/refs/tags/v1.15.0-preview.2.zip) | iPhone / iPad 选 `Diary`；**Mac 选 `DiaryMac`** → 按 `⌘R` |

---

## 三端体验

iPhone、iPad 与 Mac 共用同一套白金星云「天光初霁」、同一份日记数据结构与端到端加密同步格式，但每一端都顺应各自的屏幕比例与交互习惯重新设计——**各窗口独立保留阅读位置，本机同一份日记库一次仅由一个窗口落笔，确保多窗口切换不丢稿、不覆写。**

| 平台 | 核心定位 | 标志性交互 |
| --- | --- | --- |
| **iPhone** | 随时落笔，掌中回望 | 双指展开写、捏合看月/年览；按住空白唤起全屏光尘，慢滑亮星、松手直读；左右跟手翻篇 |
| **iPad** | 横屏对页，提笔从容 | 横屏单页留白书写，轻点图钉将旧篇留在左页对照续写；手绘直连 PencilKit，窄窗自动切为日期切换 |
| **Mac** | 宽窗掠读，键盘直达 | 指针悬停星光按住 **Space** 暂读、松手回原处；`⌘F` 双栏实时检索预读；按住 **Shift** 点星并排对照 |

<p align="center">
  <a href="Screenshots/ipad-spread.webp"><img src="Screenshots/ipad-spread.webp" width="49%" alt="iPad 横屏对页模式：左页图钉固定旧日记录，右页书写今日新篇"></a>
  <a href="Screenshots/mac-search.webp"><img src="Screenshots/mac-search.webp" width="49%" alt="Mac 宽窗双栏检索：左侧列出命中日期与摘录，右侧实时展开原文并高亮关键词"></a>
  <br>
  <sub>iPad 横屏对页对照书写　·　Mac 宽窗双栏检索与实时预读</sub>
</p>

<p align="center">
  <a href="Screenshots/mac-spread.webp"><img src="Screenshots/mac-spread.webp" width="49%" alt="Mac 宽窗并排双页对照阅读两篇不同日期的记录"></a>
  <a href="Screenshots/ipad-writing.webp"><img src="Screenshots/ipad-writing.webp" width="49%" alt="iPad 横屏单页沉浸书写，星云在纸面背后柔和透出"></a>
  <br>
  <sub>Mac 按住 Shift 双页并读　·　iPad 横屏单页沉浸书写</sub>
</p>

<details>
<summary>查看 Mac 键盘快捷键一览</summary>

| 快捷键 | 操作 |
| --- | --- |
| `⌘N` / `⌘↩` | 写下此刻 / 完成书写 |
| `⌘⇧N` | 新建独立窗口（各窗独立浏览，互不干扰） |
| `⌘F` | 打开双栏检索（`↑` / `↓` 逐条预览命中段，`↩` 打开全文） |
| `⌘Y` | 进入时间总览（月览 / 年览） |
| `←` / `→` | 阅读更早 / 更近一篇（跳过空白日期） |
| `Space`（按住） | 指针悬停星光时按住空格暂读，松开回到星空；按 `↩` 留下全文 |
| `Shift` + 点星 / `⌘⇧P` | 将该篇留作参照页，与另一篇并排对照阅读 |
| `⌘⇧I` | 书写时插入照片 |
| `⌘⇧L` | 立即锁定（启用应用锁后） |
| `Esc` | 返回来处（从阅读回检索，再按一次回到星空） |

</details>

---

## 六景与手势

首页没有常驻按钮与工具栏，静置时本身就是一幅缓缓流动的时空画卷。写过的日子化作细微星光，藏在云层、星河与水面之中。

- **光尘汇聚**：在白星云或暗景空白处轻按停顿，细小的月白与淡金光尘从画面四周错落涌起，沿弧线交织分缕，汇向每一颗有记录的星心。慢滑靠近微亮，松手直读，移出取消。
- **展开书写**：双指向外展开即刻落笔，自动防抖保存；轻点「完成」切入阅读，点右上角羽毛笔续写。
- **跟手翻篇**：阅读时左滑看更早、右滑看更晚，自动跳过无记录的空白日期；日期、正文与落款跟手平移而底景静止，中途可停顿或反向收回。
- **捏合回望**：首页双指捏合一次进入**月览**（轻点日期球直读当篇，关闭回原月），再捏合进入**年览**（楷体「壹、貳…拾貳」嵌入星团与云隙）。
- **轻点空白**：唤出「主题」「检索」「随机回看」与「那年今日」；长按「主题」直达设置；长按主屏幕应用图标可直达「写下此刻」「搜索」或「随机回看」。

<p align="center">
  <a href="Screenshots/daybreak.webp"><img src="Screenshots/daybreak.webp" width="32%" alt="天光初霁首页：清透白金与银蓝星云中点缀着纤细星芒"></a>
  <a href="Screenshots/light-dust.webp"><img src="Screenshots/light-dust.webp" width="32%" alt="在天光初霁空白处按住，月白淡金光尘成股汇向星点"></a>
  <a href="Screenshots/night-dust.webp"><img src="Screenshots/night-dust.webp" width="32%" alt="在银汉无声空白处按住，银金色光尘弧线掠过深空银河"></a>
  <br>
  <sub>天光初霁　·　白昼光尘汇聚　·　银汉无声光尘汇聚</sub>
</p>

<details>
<summary>查看交互动图演示与月览、年览实景</summary>

<p align="center">
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp" width="32%" alt="沿浅弧横滑预览六款主题"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp" width="32%" alt="双指展开触发羽毛笔进入书写页"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp" width="32%" alt="捏合在首页、月览和年览间连续缩放"></a>
  <br>
  <sub>浅弧选景　·　双指展开书写　·　连续捏合缩放（早期交互录屏）</sub>
</p>

<p align="center">
  <a href="Screenshots/month.webp"><img src="Screenshots/month.webp" width="36%" alt="2026 年十二月月览中的手写日号光球"></a>
  <a href="Screenshots/year.webp"><img src="Screenshots/year.webp" width="36%" alt="2026 年年览中的楷体月份星团"></a>
  <br>
  <sub>月览（点日直读）　·　年览（楷体月份）</sub>
</p>

</details>

---

## 书写、时间与封存

同一天内的多次落笔按动笔时间自然顺排，每段末尾留有一行低调的落款，忠实记下当时的**当地时间**以及可选的**城市或地点**（跨时区旅行后回看仍保持写下那一刻的当地时刻）。

- **凌晨五点前归昨天**：当地 `00:00 – 04:59` 动笔默认翻到昨天那一页（昨天已封存则归今天），落款照实写着此刻的日期与时间。书写时轻点页首日期可在今天与昨天之间切换或删篇；两天均未封存时，轻点落款可将单段移至另一天并保留原始落款。
- **落笔无悔，两日自动封存**：今天与昨天的记录可自由续写、润色或删除，更早的日子自动封存为只读；长按「完成」至淡金圆环走满可主动提前封存。若封存后又有新补充（或跨设备冲突版本），将以「另存页」形式妥善保留在右上角供对照查看。
- **文字、照片、录音与手绘**：轻点「＋」可穿插或单独留下任意媒体，原件独立加密保存（系统相册删图后依然可看、可导出）。
  - **排版与样式**：点「Aa」设置标题、小标题、字号、墨色与行内强调（UTF-16 独立样式范围保存，不割裂数字字体）；回读纯文字短句时，字号与留白会随篇幅自然放大舒展。
  - **照片拼排与大图细节**：同段内相邻无图注照片按原序和原比例自动拼排矩形，长按可加图注、调序、拆组或合组；全屏查看 4,800 万像素高清大图时按需局部解码，保留拍摄信息与广色域细节。
  - **流式加密录音**：波形横拖调进度、竖拖滚正文，来电或断耳机自动暂停；长录音按需分块解密流式播放，不落盘明文副本。录音收尾遇意外中断时支持跨进程自动补入，异常文件独立保护并提示。
  - **透明留白手绘**：独立画布支持换色、笔刷、橡皮、撤销与图注，阅读时隐去画框，保留原始笔迹与透明留白。

<p align="center">
  <a href="Screenshots/writing.webp"><img src="Screenshots/writing.webp" width="32%" alt="天光初霁纸面上的清爽书写界面与液态玻璃控件"></a>
  <a href="Screenshots/reading.webp"><img src="Screenshots/reading.webp" width="32%" alt="简洁呼吸感的随笔阅读排版"></a>
  <a href="Screenshots/photos-audio.webp"><img src="Screenshots/photos-audio.webp" width="32%" alt="自动拼排的湖景照片、居中图注、城市落款与录音波形"></a>
  <br>
  <sub>书写　·　阅读　·　照片拼排、图注与录音</sub>
</p>

<details>
<summary>查看短句、文字配录音与长文排版示例</summary>

<p align="center">
  <a href="Screenshots/short-note.webp"><img src="Screenshots/short-note.webp" width="32%" alt="一句话短句自动放大字号并舒展留白"></a>
  <a href="Screenshots/voice-note.webp"><img src="Screenshots/voice-note.webp" width="32%" alt="段落之间的录音波形播放控件"></a>
  <a href="Screenshots/long-note.webp"><img src="Screenshots/long-note.webp" width="32%" alt="带标题的长文阅读排版"></a>
  <br>
  <sub>短句自适应字号　·　图文与录音混排　·　长文层次</sub>
</p>

</details>

---

## 那年今日与组合检索

给偶遇和寻找各留一条路：

- **那年今日**：当往年的今天留有记录时，轻点首页空白即可看到楷体题字「那年今日」，从最近一年读起，左右翻看或点页底年份直达。当天读过后首页不再打扰，在空白检索面板中仍可随时重看。
- **组合检索**：毫秒级跨字段检索正文、照片/手绘图注、城市、地点与另存段落；支持叠加**整年 / 起止日期范围**与 **全部 / 照片 / 录音 / 手绘** 媒体筛选。空词切换至「照片」或「手绘」时直接列出图注摘要，不解码原图。

<p align="center">
  <a href="Screenshots/search-on-this-day.webp"><img src="Screenshots/search-on-this-day.webp" width="32%" alt="iPhone 底部检索抽屉：关键词搜索、媒体筛选玻璃滑块与那年今日年份入口"></a>
  <a href="Screenshots/mac-search.webp"><img src="Screenshots/mac-search.webp" width="64%" alt="Mac 宽窗双栏检索与右侧实时预读高亮"></a>
  <br>
  <sub>iPhone 检索抽屉与「那年今日」　·　Mac 宽窗双栏检索与实时预读</sub>
</p>

| 查询示例 | 匹配逻辑 |
| --- | --- |
| `杭州 雨` | 空格分词，查找**同一天**同时出现「杭州」和「雨」的记录（可跨段落、图注与落款） |
| `杭州 雨 -西湖` | 同上，同时排除当天任意字段提到「西湖」的日期 |
| `下雨` | 原词命中优先，随后列出按字序合计隔至多三个汉字的近距匹配（如「下了一夜雨」） |
| `“下雨”` | 中英文双引号强制精确查找连续原词 |
| `！？` / `雨 -😊` | 原生支持标点连用与 Emoji 精确检索及排除 |
| `二〇二六 café` | 兼容年份中的 `〇`、扩展汉字、大小写与重音折叠（可匹配 `Cafe`、`CAFÉ`） |

---

## 主题与字体

三款亮景（**天光初霁**、**一川入梦**、**云间朝暮**）与三款暗景（**星海拾遗**、**银汉无声**、**吉光片羽**）沿底部清透浅弧排列，全部由代码实时或 Metal 预制生成，不短循环、不挪旧点。

- **一川入梦**：选中后再轻点水面或题字，可在**水纹**与**琉璃**两种材质间柔和过渡。
- **云间朝暮**：云隙透光色温随当天第一笔记录的确切当地时间自然流转。
- **自动换景与字体**：支持「跟随系统切换主题」（明暗各记手选）与「每次随机」；内置授权字体，支持**手写楷体**（默认）、原版、宋体与细苹方实时预览切换。

<p align="center">
  <a href="Screenshots/theme-arc.webp"><img src="Screenshots/theme-arc.webp" width="32%" alt="初次选景时的浅弧主题轮盘，天光初霁居中"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp" width="32%" alt="一川入梦在水纹与琉璃切面之间渐变"></a>
  <a href="Screenshots/theme-fragments.webp"><img src="Screenshots/theme-fragments.webp" width="32%" alt="选景页选中吉光片羽时的深色界面"></a>
  <br>
  <sub>天光初霁浅弧选景　·　一川入梦（水纹 / 琉璃）　·　吉光片羽</sub>
</p>

<details>
<summary>展开查看全部六款主题首页实景</summary>

<p align="center">
  <a href="Screenshots/daybreak.webp"><img src="Screenshots/daybreak.webp" width="32%" alt="天光初霁"></a>
  <a href="Screenshots/clouds.webp"><img src="Screenshots/clouds.webp" width="32%" alt="云间朝暮"></a>
  <a href="Screenshots/river.webp"><img src="Screenshots/river.webp" width="32%" alt="一川入梦"></a>
  <br>
  <sub>天光初霁　·　云间朝暮　·　一川入梦</sub>
</p>

<p align="center">
  <a href="Screenshots/starlight.webp"><img src="Screenshots/starlight.webp" width="32%" alt="星海拾遗"></a>
  <a href="Screenshots/milky-way.webp"><img src="Screenshots/milky-way.webp" width="32%" alt="银汉无声"></a>
  <a href="Screenshots/fragments.webp"><img src="Screenshots/fragments.webp" width="32%" alt="吉光片羽"></a>
  <br>
  <sub>星海拾遗　·　银汉无声　·　吉光片羽</sub>
</p>

</details>

---

## 隐私、同步与备份

此间集**不设账号体系、不接入任何自有服务器**。你的数据只存在于本机、你自主授权的同步目录，以及你亲自导出的加密备份里。

| 防护层 | 存储与流转 | 加密与凭据 | 核心设计 |
| --- | --- | --- | --- |
| **应用锁** | 本机 SQLCipher 数据库 + 1 MiB 分块 AES-GCM 媒体流 | 日记密码 / 面容 ID / 双重验证 + **应用锁恢复密钥** | 锁定时完全隐去旧稿，仍支持**免解锁隔离书写**，下次解锁自动合入 |
| **文件夹同步** | 用户自选专用空目录（如 iCloud 云盘任意目录） | 端到端本机加密批次 + **独立同步恢复密钥** | 绝不上传数据库与密钥；多端离线合篇，**1.15.0 新增「核对异稿」**保护同段并发改删 |
| **加密备份** | 单文件 `.diary` 认证归档 | 与应用锁**共用恢复密钥**（32 位十六进制） | 逐块核验至文件尾、非破坏性补缺恢复、本机完整性检查与缺失附件单件补回 |
| **永久离线解包** | App 明文/PDF 导出 + 电脑端开源解包脚本 | 公开[二进制规范](Tools/FORMAT.md) + [`unpack_diary.py`](Tools/unpack_diary.py) | 仅需 Python 即可离线解出按天 Markdown、原件与 JSON，不依赖此间集、Apple 账号或网络 |

> **重要**：**应用锁/备份恢复密钥**（8 组 × 4 字符）与**文件夹同步恢复密钥**（8 组 × 8 字符）彼此完全独立，且**均只在首次生成时显示一次**，请与备份文件分开妥善留存。

<p align="center">
  <a href="Screenshots/theme-settings.webp"><img src="Screenshots/theme-settings.webp" width="32%" alt="主题页右上角齿轮进入设置"></a>
  <a href="Screenshots/settings.webp"><img src="Screenshots/settings.webp" width="32%" alt="1.15.0 设置页：应用锁、正文字体、文件夹同步、加密备份、导出与本机储存空间"></a>
  <a href="Screenshots/app-lock.webp"><img src="Screenshots/app-lock.webp" width="32%" alt="应用锁配置页：支持日记密码、面容 ID 与双重验证及自动锁定时间"></a>
  <br>
  <sub>设置入口　·　1.15.0 设置总览　·　应用锁与解锁方式</sub>
</p>

<details>
<summary>应用锁详解：解锁方式、锁定时书写与应急重设</summary>

- **解锁与锁定策略**：支持 6 位数字、自定长度数字或混合密码（至少 8 位），可选面容 ID 快捷解锁或「面容 + 密码」双重验证。切到后台立即遮挡画面，支持立即 / 1 分钟（默认）/ 5 分钟 / 15 分钟 / 自定分钟 / 仅重启时上锁；连续输错采用跨重启单调时钟指数退避。
- **本机回看痕迹保护**：河面点亮记录与「那年今日」查看日期随主库一同加密，上锁时从内存中彻底清除。
- **锁定时隔离书写**：上锁后首页只显示无私人痕迹的纯净天空，但仍可双指展开或通过桌面快捷方式写下此刻。本次内容以独立临时密钥加密暂存，点「完成」仅可回读本次，离开即隐藏，下次认证解锁时自动合入对应日期（若当天已封存则安全另存）。
- **应急解锁与重设**：重新录入面容后先用日记密码解锁再重新授权；忘记密码或生物识别不可用时，通过系统设备认证配合完整恢复密钥即可进入或重设密码，且不会悄悄更换恢复密钥。

</details>

<details>
<summary>文件夹同步详解：跨端配置、异稿保护与目录整理</summary>

在 iPhone / iPad 打开「设置 → 文件夹同步」，或在 Mac 打开「此间 → 资料与同步…」，选择建在 **iCloud 云盘**（或其他支持文件提供方的云盘）中的同一个**专用空文件夹**：

1. 首台设备新建并选中专用空文件夹，抄录并核对 **同步恢复密钥（8 组 × 8 字符）** 后开启同步。
2. 待目录同步至其他设备后，在新设备选择同一目录并输入同一把同步恢复密钥即可双向合入。

**合并与容错机制**

- 每台设备维护独立的本机数据库与搜索索引，同步目录中只存放不可变的端到端加密批次与附件，不依赖设备时钟或文件修改时间。
- 同一天不同设备的独立落笔按实际动笔时间顺排；主动封存后的异机修改保留在另存页对照。
- **1.15.0 异稿保护**：同一未封存段落在离线期间被多端分别改写，或一端改写、另一端删除时，系统先暂缓该日合并并完整保留各方正文与附件，其余日期继续正常同步；打开「**核对异稿**」即可按日审阅并选择「保留各稿」。（1.14.8 及更早版本目录格式兼容，但在全部设备升级至 1.15.0 前请避免跨端同时改删同一未封存段落。）
- 某天缺件或单个批次损坏时，仅隔离该批次，其余完整日期照常同步；关闭同步不删两端数据，并可按需选择「忘记本机保存的同步密钥」。
- **整理同步文件夹**：支持「整理旧批次」（先校验替代批次，并清理超过 30 天且来源可辨的临时文件）与「移出超过 30 天未引用的附件」（加密另存至独立空目录并回读校验后再移出）。

</details>

<details>
<summary>加密备份、明文/PDF 导出与电脑端离线解包</summary>

- **`.diary` 加密备份（设置 → 加密备份与恢复）**：
  - **导出加密备份**：以 60 万轮 PBKDF2-HMAC-SHA256 与 1 MiB 分块 AES-256-GCM 将全部日记与原件打包为单个认证文件。
  - **验证备份**：逐块认证至文件末尾并校验结束帧，报告天数与去重原件数，不修改本机库。
  - **恢复与补回附件**：恢复只补缺日，遇到同日差异（含封存时间与删除记录差异）保留本机并列出日期；在「本机储存空间 → 检查完整性」发现缺失原件时，可直接从历史备份中单件校验补回。
- **明文与日记册导出**：支持单篇、多选、日期范围或全库导出为 **日记册 PDF**（录音以波形与时长排版）、**文字与原始媒体**（保留完整可播录音与照片 EXIF）或 **纯文字**。后台逐日读取，编辑发生时自动丢弃过期成品，排版全程可随时取消。

**电脑端离线解包（无需此间集、Apple 账号或网络）**

准备 Python 3.9+，在 `Tools/` 目录执行（Windows 可将 `python3` 换为 `py`）：

```sh
python3 -m pip install cryptography
python3 unpack_diary.py 日记.diary --verify
python3 unpack_diary.py 日记.diary --output 我的记录 --json
```

在隐藏提示中输入恢复密钥即可离线校验，或解包为按天命名的 `YYYY-MM-DD.md`（保留标题、样式、内嵌照片/手绘、图注与 `media/` 录音链接）及可选结构化 `journal.json`。完整格式说明见 [Tools/FORMAT.md](Tools/FORMAT.md)。

</details>

---

## 从源码运行

> **预览试用建议**：建议使用独立应用标识、样本日记与新建专用同步目录试用。真机 Apple Pencil、Mac 个人团队签名以及三端经 iCloud 云盘的长期联测仍待进一步验证。

### 环境要求与克隆

- **工具链**：macOS 装有 **Xcode 26.3+**（Swift 6）
- **运行系统**：iOS 26+ / iPadOS 26+ / macOS 26+

```sh
# 1) 获取 iPhone 正式版（1.14.7 · main 分支）
git clone https://github.com/whygugesooslim/Cijianji.git

# 2) 获取 iPhone / iPad / Mac 三端预览版（1.15.0）
git clone --branch preview/three-platforms --single-branch https://github.com/whygugesooslim/Cijianji.git

cd Cijianji && open Diary.xcodeproj
```

选择对应方案与设备按 `⌘R` 运行。首次构建会自动拉取 [SQLCipher.swift 4.22.0](https://github.com/sqlcipher/SQLCipher.swift/tree/4.22.0)，并自动调用 [选景预制工具](Tools/Scenery/bake.sh)（Metal）或 [Mac 图标工具](https://github.com/whygugesooslim/Cijianji/blob/preview/three-platforms/Tools/mac_icon.py)。

| 目标平台 | Xcode 方案 | 运行目标 |
| --- | --- | --- |
| **iPhone** | `Diary` | iPhone 模拟器或已签名 iPhone |
| **iPad** | `Diary` | iPad 模拟器或已签名 iPad |
| **Mac** | `DiaryMac` | My Mac |

### 真机与签名配置

模拟器可直接免配置运行。如需部署至真机或使用系统钥匙串的 Mac 构建：

1. 在 Xcode 登录 Apple 账号。
2. 将 [Config/Local.xcconfig.example](Config/Local.xcconfig.example) 复制为 `Config/Local.xcconfig`（已被 `.gitignore` 忽略）。
3. 填入自己的 `DIARY_BUNDLE_ID` 与 `DEVELOPMENT_TEAM`（Mac 目标会自动追加 `.mac`）。[Config/Diary.xcconfig](Config/Diary.xcconfig) 会自动加载该本机配置。

### 工程架构

| 目录 | 职责说明 |
| --- | --- |
| `Diary/App/` | 应用入口、多窗口协调（`LibraryWindows`）、快捷入口与文件夹同步调度 |
| `Diary/Domain/` | 日历归属日（5:00 AM 分界）、落款与主动/自然封存领域模型 |
| `Diary/Storage/` | SQLCipher 持久化、混合检索索引、分批同步合并、异稿核对与锁定写入暂存 |
| `Diary/Sky/` | 六款时空景物构图、统一 `FirstLight` 白星云公式、光尘物理与 C/Metal 绘制 |
| `Diary/Composer/` | UTF-16 样式范围富文本、照片拼排、流式加密录音与 PencilKit 手绘 |
| `Diary/Privacy/` | 应用锁、PBKDF2 凭据、恢复密钥与 1 MiB 分块 AES-GCM 媒体流 |
| `Diary/Transfer/` | `.diary` 加密归档生成/校验/恢复与可取消 PDF/明文导出 |
| `Diary/UI/` | iPhone / iPad 共享界面、横屏对页（`PadSpread`）、浅弧选景与液态玻璃控件 |
| `Diary/Mac/`、`MacTests/` | 原生 AppKit/SwiftUI Mac 窗口、空格暂读、双栏检索、并读与桌面专项测试 |
| `Tools/` | 离线解包脚本 [`unpack_diary.py`](Tools/unpack_diary.py)、[归档格式规范](Tools/FORMAT.md)、选景与图标生成工具 |

<details>
<summary>运行自动化测试与跨语言归档验证</summary>

- **Xcode 测试**：按 `⌘U` 运行对应方案的单元与界面测试。如需运行系统相册与文件选择器集成测试，请使用名称以 `DiaryIntegration-` 开头的专用模拟器，并在相册放入至少两张样本图。
- **跨语言备份互验**：安装 Python 3.9+ 与 `cryptography` 后，在仓库根目录运行 `python3 -B Tools/test_archive.py`，由 Swift 生成临时加密归档并与 Python 离线解包器交叉核对。

</details>

---

## 性能基线

以下数据均在 iPhone 模拟器与 Mac 本机上使用合成样本实测：

| 场景 | 测试样本与条件 | 实测结果 | 测试入口 |
| --- | --- | --- | --- |
| **加密大图预览与局部放大** | 4,800 万像素加密 JPEG：先载 1,170px 预览，再读 1,600×1,200 局部 | 预览 `~43 ms`，局部 `~18 ms`，进程峰值 `~68 MiB` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **多语与特殊符号检索** | 3,650 天 × 2,048 字加锁库，查 `二〇二六` / `café` 与 10 组混排/Emoji 词 | 数据库中位数 `66 – 79 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **首批检索延迟（含防抖）** | 3,650 天 × 2,048 字加锁库，24 次采样 | 单关键词 p95 `~154 ms`，组合检索 p95 `~187 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **200 图长篇往返滚动** | 单篇 200 张照片往返滚动一次 | 384/384 次入屏即就绪，位图缓存峰值 `31.5 MiB` | [ComposerTests.swift](Tests/ComposerTests.swift) |
| **十年库双端文件夹同步** | Mac 双加锁库，3,650 天 + 730 份附件（115 批） | 逐篇与逐字节一致，二次同步零新增文件 | [FolderSyncTests.swift](Tests/FolderSyncTests.swift) · [SynchronizationTests.swift](Tests/SynchronizationTests.swift) |
| **超清与全景双细节放大** | 8,064×6,048 加密图与 16,384×3,800 全景图串行读取双局部 | 进程峰值内存 `98 MiB` / `111 MiB` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **返回首页绘制** | 六款主题各同屏 7 篇，预绘命中各测 5 次 | 主线程定位与绘制中位数 `0.09 – 0.28 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **备份验证与完整性检查** | 64 MiB 分块加密附件 / 3,650 天归档 | `123 – 129 ms` / `~275 ms`，内存增量 `< 3 MiB` | [test_archive.py](Tools/test_archive.py) |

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
