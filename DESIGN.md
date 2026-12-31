# 书房（暂定名）— 小说阅读原生 App 设计

UI 依据：空间原型「小说阅读工具原型」（slug `xiao-shuo-yue-du-gong-ju-yuan-xing`）。
单首页无底部 Tab；左上角导入加号、右上角设置；继续阅读卡、统计、格式筛选、书架网格；
阅读页点中央显隐菜单、左右翻页、目录、进度；Aa 实时自定义；Azure 朗读面板
（密钥/区域/音色/语速/音调、关键词过滤、六档停顿、SSML 预览、逐句高亮播放）。

## 编号决策

### D-01 产品名暂定「书房」
理由：原型首页标题即「书房」，先沿用不阻塞开发。备选：srv 定名后全局替换
（工程名 NovelReader 与显示名解耦，改名只动 project.yml 的 CFBundleDisplayName）。

### D-02 Bundle ID 暂定 `com.novelreader.app`
理由：占位可构建；真机签名/上架前须 srv 定。备选：`com.livestore.*` 风格自有域名反写。
注意：App ID 名额有限，定 bundle 前不要在开发者后台创建。

### D-03 iOS 17+、SwiftUI、Swift 5.9+
理由：srv 设备 iOS 27；17 起 SwiftUI 导航/滚动 API 足够（scrollPosition、ContentUnavailableView）。
备选：iOS 16 扩大兼容，但要为多处 API 写回退，自用无必要。

### D-04 格式分波，第一波真解析、第二波明确报错
- 第一波真支持：TXT（UTF-8/GBK/Big5 探测+章节切分）、EPUB（ZIP 解 OPF/spine/XHTML）、
  FB2（XML）、HTML（去标签）、PDF（PDFKit 抽文本，有书签按书签分章）、CBZ（ZIP 图片序）。
- 第二波：MOBI/AZW/AZW3/PRC（KF8 解析）、DOCX、RTF、CHM、UMD、DJVU、CBR（RAR 解压）、
  ZIP/RAR 容器导入。导入时抛 `unsupportedFormat` 并提示「第二波」，绝不假装能开。
- DRM（EPUB encryption.xml / PDF 加密 / Kindle DRM）：明确提示打不开，不做绕过。
理由：先把中文网文主力格式（TXT/EPUB）做真做透；MOBI 系解析量大，单独一波。
备选：引入 Readium Swift Toolkit 管 EPUB/PDF/CBZ——它排版强但不带 UI、不支持
TXT/FB2/MOBI，且自带导航与我们的单首页/Aa/TTS 高亮管线耦合深；第一波自写解析统一
输出 `[Chapter]`，后续若 EPUB 排版（图文混排/固定版式）成瓶颈再评估引入。

### D-05 Azure 走 REST，不用 Speech SDK
理由：只需 SSML 合成一个端点，REST 少一个大二进制依赖、包体小、无 SDK 版本绑定；
逐句合成+预合成下一句的缓存策略自己可控。备选：官方 SDK（流式播放、词边界事件），
若将来要词级高亮再换。端点 `https://{region}.tts.speech.microsoft.com/cognitiveservices/v1`，
请求头 `Ocp-Apim-Subscription-Key` + `X-Microsoft-OutputFormat: audio-24khz-48kbitrate-mono-mp3`。

### D-06 SSML 停顿映射（与原型一致）
逗号/顿号→`mstts:silence Comma-exact/Enumerationcomma-exact`，分号/冒号→`Semicolon-exact`，
句间→`Sentenceboundary-exact`，省略号并入句间档（Azure 无独立 ellipsis silence 类型，
以句间档近似，UI 仍分开调、生成时取两者较大值——见 SSMLBuilder 注释）；
段落/章节标题后→`<break time>`；语速/音调→`<prosody rate/pitch>`。文本一律 XML 转义。

### D-07 关键词过滤在合成前管线执行
四种动作：删除、替换、跳过整句、改读（以指定读音文本替换送合成）；支持正则开关；
规则按列表顺序依次作用；测试区实时显示过滤结果与每条命中次数。理由：过滤发生在
SSML 生成之前，预览所见即合成所读。备选：SSML `<sub alias>`——只覆盖替换一种动作，
且跳句/删除做不到，故不用。

### D-08 密钥存 Keychain，其余数据存沙盒 JSON+文件
Azure 密钥只进 Keychain（`kSecClassGenericPassword`），不进 JSON、不进日志。
书库元数据/设置/过滤规则存 Documents 下 JSON；原书文件与章节缓存、CBZ 图片页
存 Documents/Books/<bookID>/。理由：自用单机，JSON 可查可备份；备选 SwiftData——
查询需求低（书架列表+进度），JSON 更透明，量大再迁。

### D-09 依赖只用 ZIPFoundation（SPM）
EPUB/CBZ 都是 ZIP；其余全系统框架（PDFKit、AVFoundation、Security）。
理由：依赖越少 CI 与签名越稳。备选：自写 ZIP 解压（deflate 需 Compression 框架拼装，
不值得）。

### D-10 工程用 XcodeGen 生成，CI 用 GitHub Actions 无签名构建
仓库只存 project.yml+源码，不存 .xcodeproj（避免冲突与噪音）。
CI：macos runner 装 XcodeGen→generate→`xcodebuild build CODE_SIGNING_ALLOWED=NO`
（generic iOS）+ 模拟器跑单元测试。理由：与 srv 现有项目「CI 出包」习惯一致；
签名/打包 IPA 等 srv 定仓库与账号后再接（CircleCI/GitHub 额度策略另议）。
备选：手写 .xcodeproj 入库——合并冲突多，不取。

### D-11 阅读排版自绘（SwiftUI Text 段落流），不走 WebView
理由：Aa 参数（字体/字号/行距/段距/边距/主题/简繁）实时生效、TTS 逐句高亮
（AttributedString 背景色）都直接可控；EPUB 的 XHTML 先抽成段落文本。
代价：EPUB 内嵌图片/复杂 CSS 第一波不渲染（图片段落跳过），第二波评估图文混排。
备选：WKWebView+CSS——排版还原好，但高亮定位与翻页控制复杂。

### D-12 简繁转换用 CFStringTransform
`Hans-Hant` / `Hant-Hans` 系统转换，零依赖、离线。备选：OpenCC 词库（短语级更准），
体积与维护成本高，第二波再议。


### D-13 第二波真支持：DOCX / RTF / MOBI 系 / CBT / ZIP 容器 / UMD 文本型
- DOCX：ZIP 解 word/document.xml，w:t/w:p 抽段，Heading1/2 与 outlineLvl 切章，
  core.xml 取标题作者。代价：图片/表格结构不渲染，表格文字按段落流出。
- RTF：完整词法解析（控制字、\'xx 按 \ansicpg 代码页、\uN+\uc 回退跳过、
  目标组跳过、转义），章节走 TXT 正则。图片（\pict）不渲染。
- MOBI/AZW/PRC/AZW3：PDB 记录表、PalmDOC 头、MOBI 头/EXTH（100 作者/503 标题）、
  extraDataFlags 去 trailing entries、PalmDOC LZ77 全解、mbp:pagebreak+h1/h2 切章。
  compression 17480 HUFF/CDIC 明确抛错；encryption 非 0 抛 DRM。
  AZW3/KF8 只抽文本记录：骨架/片段未重组、图片不渲染，目录可能与原书不完全一致。
  编码 65001=UTF-8、1252=Windows-1252（中文 MOBI 多为前者）。
- CBT：tar（ustar/GNU 长名/pax path）抽图片序，与 CBZ 同路渲染。
- ZIP 容器：内含支持格式的书逐本导入（LibraryStore.importBooks，逐本失败汇总、
  已成功保留）；内含图片按漫画；皆无明确报错。
- UMD 文本型：头签名、属性块（标题/作者 UTF-16LE）、0x83 章节偏移、0x84 章名、
  '$' zlib 正文块（Compression 框架去 zlib 头尾解 raw deflate）、UTF-16LE 按偏移切章。
  结构经 umdlib 写入端源码核实，真实文件未实测（见风险）；漫画型（类型字节 2）明确不支持。
理由：这批格式规格公开可核实、自写解析可控；统一输出 [Chapter] 不动阅读/TTS 管线。
备选：引入 libmobi 等 C 库——跨编译与签名成本高，且 HUFF 仍要单独处理，不取。

### D-14 CBR/RAR 只支持 stored 条目
RAR4/RAR5 头真解析（vint、method 位），只抽不压缩图片；压缩条目抛
「RAR 压缩暂不支持」。理由：RAR 压缩算法（LZSS+PPMd/增量过滤器）自写未经验证
必然出错，冒充支持比明确报错更坏。备选：引入 UnRAR 源码——许可证与体积问题，
且自用场景解压转 CBZ 成本低，暂不取。

### D-15 容器导入接口最小改动
LibraryStore 新增 importBooks（ZIP 多书逐本递归 importBook，每本独立目录/原文件），
importBook 单本接口不变；HomeView 改调 importBooks。章节缓存丢失重解析时
ZIP 漫画原文件仍可 parseComic，内含书的原文件是内层文件本身，均自洽。

### D-16 CHM / DJVU 部分支持，如实标注
- CHM：ITSF/ITSP/PMGL 目录真解析（ENCINT），只抽 Uncompressed 段 HTML 成章；
  正文在 MSCompressed（LZX）段抛「CHM LZX 压缩暂不支持」——大多数 CHM 属此类，
  设置页文案同步标注。理由：LZX 解码器自写未经验证不冒充。
- DJVU：IFF 块遍历抽 TXTa 未压缩文本层；TXTz（BZZ）抛暂不支持；无文本层报错；
  页面图像 JB2/IW44 不解。

### D-17 DOC（旧二进制）明确不支持
OLE 复合文档 + piece table 正确实现量大（FAT/DIFAT/目录/WordDocument 流/
CLX piece 表/格式化信息），启发式抽文本会出乱码冒充支持，故抛 unsupportedFormat
并提示另存 DOCX。备选：后续若 srv 有真实 DOC 藏书需求再单独立项。

### D-18 第二波未实测风险（如实）
本地无 Swift 工具链，第二波与第一波一样未编译、未用真实文件实测。
高风险点：UMD 真实文件块序变体（封面 0x82/页偏移 0x87 位置）、MOBI KF8
trailing entries 变体、RAR5 extra 字段、CHM quickref/freeSpace 边界、
ZIPFoundation Archive 迭代与 entry.type API。首次 CI 编译+真实样本导入后逐项销账。

## 第一波范围清单

- 首页：左上＋导入（fileImporter 多选格式）、右上设置、搜索、继续阅读卡、
  统计三卡（藏书/在读/总章节）、格式筛选 chips、书架网格、长按删除。
- 阅读：章节段落流、左右点按翻页（滚动步进/到界换章）、中央点按显隐菜单、
  目录跳章、上下章、进度条（按章）、进度持久化、自动阅读滚动。
- Aa：四字体、字号/行距/段距/边距滑杆、六主题、简繁开关、自动阅读开关，实时生效。
- 朗读：Azure 配置（Keychain 密钥/区域/四音色/语速/音调）、过滤规则增删开关+
  正则、测试区命中报告、六档停顿滑杆、SSML 预览复制、逐句合成顺序播放+
  预合成下一句+当前句高亮+后台音频。
- 设置：朗读入口说明、后台播放、睡眠定时（朗读到时停）、格式支持说明（含第二波与 DRM）。

## 第二波范围清单（2026-12-19）

- 真支持：DOCX、RTF、MOBI/AZW/AZW3/PRC（HUFF/CDIC 除外）、CBT、ZIP 容器
  （多书逐本/图片漫画）、UMD 文本型。
- 部分支持：CBR/RAR（stored）、CHM（未压缩段）、DJVU（TXTa）。
- 明确不支持：DOC、漫画型 UMD、DRM 书。
- 导入失败一律带具体原因弹窗；设置页格式说明同步分级。

### D-19 MOBI HUFF/CDIC 真解 + KF8 骨架/片段重组（第三波）
- HUFF/CDIC（compression 17480）：HuffCdicDecoder 独立实现（HUFF 两表、CDIC 短语、
  32 位大端位流、嵌套短语递归+缓存、自引用/越界/输出封顶防御），按 fileformats.org
  MOBI 规格与 calibre 派生公开实现交叉核对 dict1/dict2 位字段与终止条件；手算向量
  测试（字面/嵌套/非终止 dict1+dict2 递增/跨 CDIC/越界/签名错/PDB 全链）。
- KF8：version≥8 且 FDST+骨架/片段双索引齐、全部校验通过时按 insertPosition 重组
  HTML 再切章；任一步对不上退回第二波直抽，不整本失败。MOBI+KF8 合并文件
  （BOUNDARY）未处理，走直抽。
分级：真支持（构造向量验证与规格一致）；无真实 HUFF/AZW3 样本，见 D-23。

### D-20 DOC 旧二进制真支持（第三波，取代 D-17）
CFB 容器（DIFAT/FAT/MiniFAT/目录）+ FIB（fEncrypted 明确报错、fcClx 按
csw/cslw/cbRgFcLcb 推导定位）+ CLX piece table（压缩 CP1252 映射/未压缩
UTF-16LE、ccpText 截主 story、域指令跳过留结果）+ SummaryInformation 标题作者。
Word 95（wIdent 0xA5DC）、加密/混淆、加密 OOXML 套 CFB 明确报错；子 story/
图片/样式切章不抽（TXT 正则切章）。构造最小 CFB 双 piece 全链测试。

### D-21 CHM LZX 实验性解码（第三波，更新 D-16）
LZX 解码器（verbatim/aligned/uncompressed 三块、pretree RLE、主/长度树、
位置槽+R0/R1/R2、窗口环形、E8 帧级恢复、reset interval 复位）+ CHM
ControlData/ResetTable 接入，MSCompressed 段整段解后按条目切 HTML；
解出内容做可打印比例≥90%+尖括号合理性校验，不过明确报错不出乱码。
按 MS-PATCH/libmspack/chmlib/ClamAV 规格实现；E8 头位分歧按 chmlib（CHM 无
CAB 头位）走，这是首要未实测风险。分级：部分支持（实验性），文案不得写真支持；
真实压缩型 CHM 样本与 chmlib/7-Zip 逐字节比对后才可去「实验性」。

### D-22 BZZ / RAR 压缩 / JB2·IW44 本波不写解码器（调研结论）
详见 WAVE3_RESEARCH.md。BZZ（TXTz）：DjVu v3 规格附录公开可 clean-room 实现
（约 400–700 行），但规格有实测勘误，须 DjVuLibre 工具作黑盒 oracle 向量验证，
列下一波首选；本波仅修 TXTa 剥 [u24be 长度][文本][version][zone] 头与分隔符。
RAR 压缩：算法未公开、UnRAR 源码为唯一完整描述；RAR4 自写数千行不建议，
真支持走引入 UnRAR（许可允许自用解压，但推翻 D-09 依赖极简，需 srv 拍板），
否则维持 D-14 stored-only。JB2/IW44：各数千行+像素级验证，与文本/TTS 主线
收益不匹配，纯图像 DjVu 转 PDF/CBZ；引入 DjVuLibre 为 GPLv2 传染，不取。

### D-23 第三波未实测风险（如实）
本地无 Swift 工具链，三波全部未编译、未用真实文件实测；构造向量多为按规格
手算/同源反推（LZX 向量同源风险已在测试头注明），只能证与规格理解一致，
不能证与真实编码器兼容。待真实样本销账：HUFF 压缩 MOBI、商店 AZW3、
Word 97–2003 DOC（DIFAT 链/v4 扇区/多 piece）、压缩型 CHM（E8 头位分歧）。
首次 CI 编译+真实样本导入是下一步门槛，堆第四波前应先过。

## 第三波范围清单（2026-12-19）

- 真支持新增：MOBI HUFF/CDIC、AZW3/KF8 骨架重组、DOC（Word 97–2003 未加密）。
- 部分支持（实验性）：CHM MSCompressed LZX（失败明确报错）。
- 保持暂不支持：DJVU TXTz BZZ、RAR 压缩条目、JB2/IW44 页面图像、漫画型 UMD、DRM。
- 设置页版本 0.3.0（第三波），格式说明同步分级。

### D-24 DJVU TXTz BZZ 真解（第四波，更新 D-16/D-22）
BZZ 解码器独立实现自 DjVu v3 规格附录 3/4（ZP 自适应二进制算术解码 +
逆 MTF 频率排序 + 逆 BWT，上下文跨块保留），应用公开规格勘误（MPS 用
C ≥ Z、MPS 状态迁移双条件、pass-through 分割 A/2、MTF 旋转全索引、
频率溢出右移 24）。Table 9 转录误格以 DjVuLibre 工具黑盒 oracle 逐格
订正（状态 97/151/163/191/195 的 Δ、状态 191/192 的 μ；状态 191 曾使
长游程/周期样本解错，订正后全集通过）。未复制 DjVuLibre 代码，apt 装的
djvulibre-bin 仅作验证 oracle，不进 App。
验证（Python 原型 Tools/bzz_reference.py，Swift 为等价移植）：
- oracle `bzz -e` 样本全集 109/109 逐字节通过（空/单字节/英文/中文/
  全字节/随机/长游程/周期/150k/1.2M/2M 等）；
- 新鲜样本 7 个（空/单字节/长游程/周期中文/64K 随机/200K 文本/全字节）
  与 oracle 回读一致；`bzz -e900` 多块样本 950,000 字节（2 块）与
  2,500,000 字节（3 块）逐字节通过；
- 真实 DjVu：cjb2 造两页 + djvm 打包 + djvused set-txt 写中文文本层，
  提取两页 TXTz 原始字节解码，文本与 djvutxt 输出逐字一致
  （djvutxt 每页另加 LF+FF 分隔）。
接入：TXTz 解压后与 TXTa 同构 [u24be 文本长][UTF-8 文本][version]
[zone 树]，严格校验长度头/UTF-8/可打印比例≥90%，失败明确报错不出乱码；
分隔符 0x0B/0x0C/0x1D/0x1F 统一换行分段。顺带修 DJVU 顶层子块起始偏移
（form type 后自 16 起，旧代码自 12 起会误读首块）。
分级：DJVU 文本层（TXTa/TXTz）真支持；DJVU 整体仍部分支持——页面图像
JB2/IW44 不渲染、页序按块出现序（未读 DIRM 目录序）、无文本层报错。
Swift 未编译（本地无工具链），待 CI/真机销账；真实藏书 DjVu 样本仍待补。

## 第四波范围清单（2026-12-19）

- 真支持新增：DJVU TXTz 文本层（BZZ，oracle 验证，D-24）。
- 部分支持不变：CBR/RAR（stored）、CHM（LZX 实验性）、DJVU（页面图像不渲染）。
- 保持暂不支持：RAR 压缩条目、JB2/IW44 页面图像、漫画型 UMD、DRM。
- 设置页版本 0.4.0（第四波），格式说明同步分级。


### D-25 DJVU 页面图像 JB2/IW44（第五波，更新 D-16/D-22/D-24）
JB2（Sjbz/Djbz/INCL/FGbz）与 IW44（BG44/FG44）独立实现自 DjVu v3
规格附录 2/1/3，Python 原型（Tools/jb2_reference.py、
Tools/iw44_reference.py）先行、DjVuLibre 工具黑盒 oracle 逐像素验证
后等价移植 Swift（JB2.swift/IW44.swift），未复制 DjVuLibre 代码。
验证：JB2 真实样本（文字形/大页 872×1232/噪声精修密集/有损/半色调/
彩色 FGbz 4 色/单色）掩膜与上色全 0 差异，构造流覆盖 oracle 编码器
不产生的记录类型（仅入字典/仅入图/非符号/注释/numcoder reset/共享
字典+INCL，ddjvu 渲染裁决 0 差异），djvm 双页共享字典 0 差异；
IW44 扫描 180/180 逐字节一致（9 种尺寸×灰度/彩色/半色度/全色度×
多种 slice/渐进多块，含随机噪声/纯色/锐边/渐变）。
规格勘误（oracle 证实）：JB2 整数 phase2 解出 0=在范围内、首行列 0
放置、范围预定决策不编码但整数树穿过下降、整数上下文 16 个、字典
流起始尺寸须 0x0、JB2 的 ZP 无 pass-through 位；IW44 pass-through
分割 0x8000+3A/8、桶上下文数非零父系数、激活按桶 ACTIVE 分档/初值
11/8、精修半区间中点、预测/提升公式与行尾外推、YUV 的 B 公式、
半分辨率色度 2×2 复制规则（规格未载，实测）。
**Table 9 状态 191 的 λ 订正为 39**（IW44 随机噪声页差分定位；BZZ/
JB2 样本未触发该迁移故此前未暴露）：BZZ.swift、JB2.swift、
bzz_reference.py 已同步，BZZ 新鲜 oracle 样本与 JB2 掩膜样本复验
无回归。ZP 表三处复制（BZZ/JB2/IW44），改表须三处同步。
整合（DJVUParser.swift）：DIRM 页序/组件 ID/标题、DJVI 共享字典
INCL、INFO 尺寸与旋转、MRC 合成（掩膜选 FGbz 逐 blit 色/FG44/黑
与 BG44/白，低分层双线性放大，gamma 不校正与 ddjvu 默认输出对齐），
PNG 写 pages/ 走 CBZ 图片路；每页一章，文本段落与页面图并存，
ReaderView 顶栏切换文本/页面图、朗读按段落判。BGjp/FGjp/Smmr 层与
indirect 文档：有文本或可渲染层时保留可读部分，整页只靠不支持层
且无文本时抛 unsupportedFeature 写明层名；图像解码失败同理有文本
保留文本。FGbz 对应个数对不上降级默认黑（oracle 忽略调色板）。
分级：DJVU 文本层+JB2/IW44 页面图真支持（oracle 验证）；整体仍
部分支持——BGjp/FGjp/Smmr/indirect 不支持、FG44 未单独造 oracle
样本（与 BG44 同结构解码）、嵌套字典（Djbz 再引用父字典）与
eventual refinement 明确报错、16 位回绕未实测。Swift 未编译
（本地无工具链），待 CI/真机销账；真实藏书 DjVu 样本仍待补。

## 第五波范围清单（2026-12-19）

- 真支持新增：DJVU 页面图像 JB2 掩膜/FGbz 前景色/IW44 背景前景层
  合成渲染、DIRM 页序与共享字典、文本与页面图并存切换。
- 部分支持不变：CBR/RAR（stored）、CHM（LZX 实验性）、DJVU
  （BGjp/FGjp/Smmr/indirect 不支持）。
- 保持暂不支持：RAR 压缩条目、漫画型 UMD、DRM。
- 设置页版本 0.5.0（第五波），格式说明同步分级。

## 第六波决策（2026-12-19，srv「增强自定义功能」+「音色多支持一些」+「关键词过滤按动作分组」+「所有默认停顿时长减一半」）

- D-26 自定义体系：ReaderSettings 扩字重/字间距/首行缩进/对齐（NSAttributedString
  段落样式真两端对齐）/左右上下边距分开/段首空行；自定义背景与文字色存 hex
  覆盖主题、选主题恢复；亮度用阅读页黑色遮罩（不改系统亮度，避免退出阅读页
  残留与权限面）；夜间开关切纯黑并记 preNightThemeName 切回；背景图相册/文件
  选图存 Documents/ReaderAssets 转 JPEG、透明度滑杆、可清除；字体导入 ttf/otf
  存 Documents/Fonts，CTFontManagerRegisterFontsForURL(.process) 注册、启动重注册，
  失败明确报错，删字体进程内无法注销（重启生效、引用回退内置）；页眉页脚开关+
  内容（书名/章名/时间/进度/电量，电量开 batteryMonitoring）+进度样式；
  翻页三模式（点按步进含点按区比例/上下滚动/左右滑动换章手势）；预设内置
  护眼/夜间/大字 + 用户命名预设存取删；书架网格/列表、封面三档、排序三式
  持久化；每本书独立设置（ReaderSettingsResolver 纯逻辑，开时复制全局为起点、
  关保留独立值）。兼容：ReaderSettings/TTSSettings/SettingsBundle 全部
  decodeIfPresent 容错，旧 margin 跟随 horizontalMargin，旧 settings.json
  无 resolver/presets/shelf 字段可解码迁移。
- D-27 Azure 音色：内置表 30 个（zh-CN 女 13/男 9 含云杰+辽宁晓北/陕西晓妮+
  zh-HK 粤语 3+zh-TW 3），ID 2026-12-19 核实来源为微软官方语言/音色支持页
  与神经容器镜像清单（learn.microsoft.com language-support /
  speech-container-ntts）并多源交叉，核不实的不写；在其之上在线拉取
  {region}.tts.speech.microsoft.com/cognitiveservices/voices/list 区域全集，
  UserDefaults 按区域缓存，失败明确报错回退内置；音色选择可搜索列表按
  语言/性别筛选；自定义音色名手动输入覆盖 SSML voice name
  （effectiveVoice），旧存 voice id 不变；试听复用逐句合成管线，无密钥明确提示。
- D-28 过滤按动作分组：删除/替换/跳过整句/改读固定序，组标题启用数/总数，
  组内开关/左滑删/点按编辑；每组底部内联添加行（关键词+替换/读音+正则小开关，
  回车或点添加即建该动作规则并清空可连加，不弹表单），空关键词/缺替换文本
  轻提示，同组同词提示已存在不重复建；空组空态文案；测试区命中按动作分组。
  数据模型不变，旧规则按 action 自动归组。
- D-29 默认停顿减半：逗号 100/分号 150/句间 250/省略号 300/段落 500/
  标题后 400（ms），只改 PauseSettings 默认值，已保存用户设置不迁移覆盖。
- D-30 提前缓存字符：TTSSettings.preCacheChars 默认 1000、范围 0–10000，
  旧 JSON decodeIfPresent 兼容；播放管线按 PreCachePlanner 纯函数从当前句
  向后整句预合成到已缓存未播字符达标，0 只合成当前句；推进持续补缓存、
  已播句缓存淘汰；暂停保留缓存，停止/换章（新 play）全失效，音色/语速/
  音调/区域变更经 updateSettings 失效内存缓存重补，过滤规则变更失效内存
  缓存（规则完整生效在下次朗读）；并发合成上限 2 句防打爆 Azure 配额；
  预合成失败记账、已缓存继续播，播到失败句重试一次仍失败明确报错不跳过。
- D-31 翻页动画：ReaderSettings.pageAnimation（无/覆盖滑动/淡入淡出/
  仿真卷曲，默认覆盖滑动，旧 JSON 兼容），Aa 面板可调；点按步进与左右
  滑动换页/换章经 ReaderView.turnPage 播约 0.35s 动画（content 身份
  章-段变化 + transition，覆盖新页滑入盖旧页、上一页反向，淡入交叉
  淡化，卷曲为 rotation3D 绕左边缘+阴影近似、文案如实不宣称真纸张
  物理），动画中防重复触发；上下滚动模式与自动滚动不播；朗读高亮与
  进度不进页身份不受影响。
- D-32 已播音频持久缓存：合成音频落盘 Application Support/TTSAudio
  自管目录并排除备份（Caches 会被系统清、兑现不了保留天数；Documents
  进用户文件与备份，故不用）；缓存键 SHA256（过滤后文本+音色+语速+
  音调+六档停顿），同句重播/回退/重进章节命中直播不重复合成省配额，
  提前缓存合成同样入盘；TTSSettings.audioCacheDays 默认 7、范围 0–90
  （0 不保留：不读不写盘），旧 JSON 兼容；启动（LibraryStore init）与
  天数变更时按最后访问时间（命中 touch 修改时间）清过期；TTSView 显示
  占用文件数/大小与「立即清除缓存」。音色/语速/过滤文本变化自然换键，
  旧文件靠过期回收。

- D-33 全局锁定浅色：App 设计为浅色首页+阅读主题自管颜色。首页背景
  硬编码浅米色、卡片白色、文字用 .primary/.secondary 语义色，系统深色
  模式下语义文字变白、背景不变，成白底白字不可读（2026-12-19 srv
  真机截图证实）。修法为根视图 .preferredColorScheme(.light) 全局锁定，
  而非逐处改显式颜色：阅读页主题/自定义背景文字色/夜间纯黑/页眉页脚
  均为显式指定颜色（effectiveBackground/effectiveText/theme.secondary），
  夜间模式只是切纯黑主题、无依赖系统深色的逻辑，均不受锁定影响；
  Aa/TTS/设置/目录为语义底+语义字，锁定后统一浅色与首页一致；阅读页
  菜单条 ultraThinMaterial 随锁定变浅色材质+深色字，压纯黑页仍可读。
  全仓同类扫描：硬编码背景+语义文字仅首页一处，其余硬编码背景均配
  显式文字色（封面、选中 chip、主题色板、朗读高亮）。若将来做真深色
  首页，须整套语义化背景后再解除锁定。

## 第六波范围清单（2026-12-19，本地未出包）

- 新增：排版/颜色/亮度/夜间/背景图/字体导入/页眉页脚/翻页模式/预设/
  书架自定义/每书独立设置；Azure 音色内置 30+在线拉取+自定义名+试听；
  过滤规则按动作分组内联添加；追加提前缓存字符（默认 1000）、翻页动画
  （默认覆盖滑动）、已播音频落盘缓存（默认保留 7 天）。版本 0.6.0
  （第六波，本地未出包）。
- Swift 未编译（本地无工具链）；新增 API 风险点：PhotosUI PhotosPickerItem
  loadTransferable、CTFontManager 注册/描述符属性、ColorPicker 与
  Color↔UIColor hex 往返、searchable、AttributedString(NSAttributedString)
  段落样式，待 CI 编译+真机销账。

### D-34 关键词过滤改标签云显示（2026-12-19 srv 截图反馈）

- 原每条规则一行大开关+两行文字，词多页面极长。改为四组内胶囊标签云
  （FlowLayout 自实现 Layout 协议自动换行）：删除/跳过显示关键词，
  替换/改读显示「词 → 替换文/读音」，正则带 .* 角标，超长截断。
  点按标签切换启用（禁用变灰+删除线），长按菜单编辑/删除（编辑走
  原编辑表单）；组底部内联添加行保留并压缩，空组一行小字。
  数据模型/过滤管线不动。未编译，Layout 协议与 contextMenu 在
  List Section 内的手势待 CI+真机销账。

### D-35 阅读页菜单栏跟主题配色、正文不被栏遮（2026-12-19 srv 截图反馈）

- 原顶/底栏 .ultraThinMaterial 灰毛玻璃覆盖正文，压米黄页突兀且
  首尾行被遮。改：栏底取 effectiveBackground（自定义色/背景图时
  为近似底）+ 0.5pt 分隔线（effectiveText 14%），栏内文字/图标/
  滑杆 tint 取 effectiveText，次级文字取 effectiveText 65%（不用
  theme.secondary：系统绿/棕在浅底对比偏弱）；纯黑夜间即黑底浅字，
  六主题与自定义色对比度跟随正文。按钮不再用系统蓝；上下章到界
  禁用变灰。正文上下章按钮同改 effectiveText。
- 菜单改 safeAreaInset 占位：显示时正文视口上下内缩栏高，首行完整
  露出、末行不被底栏压；隐藏恢复全屏，显隐带 0.2s 动画；正文原
  固定 +56/+84 内边距改回 verticalMargin，图片页同理。页眉页脚
  逻辑不变（仅菜单隐藏时显示）。
- 右下 Aa 去掉 textformat.size 图标只留文字，与其它图标+文字按钮
  等高。未编译，safeAreaInset 与翻页 transition/滚动锚点的配合
  待 CI+真机销账。

### D-36 设置页高密度排版（2026-12-19 srv 截图反馈）

- Aa/TTS/设置/规则编辑/音色选择共用 DenseSettings.denseSettingsForm：
  行内边距上下 4pt、左右 12pt，最小行高 34，正文字号降一档
  subheadline、说明 caption2，控件 controlSize .small（开关/分段/
  步进/按钮小尺寸），listSectionSpacing .compact，页边距压缩。
- 并排压缩：预设标签与「存预设」同行横滚、字体选择与导入同行、
  自定义背景/文字色同行、背景图相册/文件同行、页眉/页脚开关同行、
  繁体/自动阅读同行；主题色板格高 44→34、间距 12→8；音色行
  名称+语言性别压一行；滑杆行标签/数值列收窄；说明文案缩短。
- 目标同屏可见项约 1.5 倍，不删设置项、不改功能与数据。未编译，
  listRowInsets 对整 Form 的传播与 controlSize 对滑杆/开关的实际
  压缩量待 CI+真机销账。

### D-37 阅读页菜单按钮失效根因与固定层级（2026-12-19 srv 截图反馈）

- 根因：已装 0.6.0 阅读页 ZStack 中正文 `.zIndex(Double(pageToken))`，
  pageToken 每翻一页递增，上下菜单栏无 zIndex（默认 0）；翻几次后
  正文层级压过菜单栏，截图中正文文字压在半透明栏上、按钮点击被
  正文层截走，与机制一致。
- 修法：层级固定化——正文 0、翻页动画中新页 1（盖旧页）、页眉
  页脚与菜单栏 2、亮度遮罩 3 且 allowsHitTesting(false)；
  pageToken 改动画期间置 1、动画毕归零，绝不递增累积。菜单栏移出
  正文子树为 ZStack 兄弟层（VStack 顶/底对齐，中部 Spacer 不截
  点击），正文改以菜单栏实测等高 Color.clear 占位 safeAreaInset
  内缩，保持 D-35 首行/末行不被遮语义。手势论证：SpatialTap/
  Drag 均挂 ScrollView，菜单栏在其 frame 之外且层级更高，
  transition 新旧正文副本 z 序均 ≤1，不可能截走栏上点击。
- 全仓扫描：递增 zIndex 仅此一处；其余 overlay 为主题色板/标签
  描边/栏分隔线，不盖按钮。未编译，真机复验点：连翻多页后点
  目录/Aa/上下章/返回/朗读/进度滑杆，均应立即生效且正文不压栏。

### D-38 Aa 阅读设置改悬浮面板（2026-12-19 srv 原话「把改阅读设置成悬浮的，阅读设置不要挡文字界面。改到设置时实时可看到变化」）

- Aa 不再 .sheet 全屏表单：阅读页内底部悬浮卡片，主题
  effectiveBackground 97% 不透明底 + 圆角 20 + 阴影，默认高
  屏高 45%，顶部拖拽条上下拖调高（120–85% 屏高），拖到
  <180 或快速下甩松手收起，标题+关闭按钮，弹簧动画滑入滑出。
  卡片外无遮罩，正文全屏铺在面板后可见；面板打开时上下菜单栏
  隐藏（占位同步撤掉）、关闭恢复，页眉页脚照常显示且页脚抬到
  面板上方。层级并入 D-37 固定体系：面板 z4 在菜单栏 2 与
  亮度遮罩 3 之上，调亮度时面板不被压暗、正文变暗当场可见。
- 手势：点按/滑动仍挂正文 ScrollView，卡片 frame 之外不截；
  面板打开时面板外左右点按照常翻页、中央点按收起面板（非点按
  模式面板外点按只收面板）；面板内滚动/拖拽只落在卡片上不触发
  翻页。AaView 去 NavigationStack/完成按钮/presentationDetents
  只剩表单本体（高密度 D-36 不变，scrollContentBackground 隐藏
  露卡片主题底）；字体导入 fileImporter、背景图 PhotosPicker/
  fileImporter、存预设/报错 alert 均从面板内视图呈现，预设与
  每书独立设置逻辑不动。面板每次打开重建 AaView，draft 从
  store 现读。
- 实时生效核查：draft onChange 写回 store.settingsResolver
  (@Published)，ReaderView settings 计算属性随之重渲染——字体/
  字重/字号/字距/行距/段距/空行/缩进/对齐/边距/主题/自定义色/
  亮度/夜间/背景图与不透明度/页眉页脚/进度样式/繁体/翻页模式/
  点按区/翻页动画均逐项核到正文读取处，即时反映。发现一处此前
  未接线：autoScrollSpeed 从未被读（自动阅读定时器写死 2 秒/
  段），改 .task(id: 开关+速度) 循环，间隔 60/速度秒夹
  0.5–6 秒（默认 30 → 2 秒与旧行为一致），改速度即时变速。
- 未编译（本地无工具链）。风险点：frame(maxHeight:.infinity,
  alignment:.bottom) 空区点击是否穿透到正文、Form 在卡片内
  高度/滚动与拖拽条手势冲突、fileImporter/PhotosPicker 从非
  sheet 层级呈现、纯黑主题下表单白行与 section 头对比。真机
  复验点：开面板正文上半可见，拖字号/行距/主题正文当场变；
  面板外左右点按翻页、滚动正文、中央点按收起且菜单栏回来；
  拖拽条调高/下甩收起；面板内滚表单不翻页；导入字体/选背景图
  picker 正常弹出；自动阅读改速度当场变速。

### D-39 设置页紧凑化与真实数据行（2026-12-19 srv 截图问「这里能优化一下吗」）

- 截图问题：页面稀疏大片空白、格式支持整段文字占半屏、版本行
  硬编码「0.6.0（第六波，本地未出包）」已过时、深色 sheet 与浅色
  首页不一致（D-33 根视图锁定浅色后设置页同为浅色，已核实
  preferredColorScheme 全仓仅根视图一处）。
- 格式支持改标签：可导入 16 格式小胶囊标签 FlowLayout 换行
  （复用关键词标签云布局）；部分支持与 DRM/OCR 说明合并缩为
  一段 caption2 小字，限制信息不删。
- 版本从 Bundle 读 CFBundleShortVersionString + CFBundleVersion
  显示，不再硬编码文案，出包自动正确。
- 新增数据行：「数据与关于」区书库本数+占用（LibraryStore
  .libraryDiskBytes 递归 Books 目录，原书+章节缓存+页面图）、
  朗读音频缓存个数+占用+清除按钮（复用 TTSAudioCache.stats/
  clearAll，与 TTS 页同源）、导入字体数；沙盒/Keychain 说明
  保留一句。统计 onAppear 现算，清除后即时刷新。
- Azure 区入口/后台播放/睡眠定时保留，高密度 D-36 不变；
  全页三区约 11 行，常规屏高一屏装下不滚动。
- 未编译（本地无工具链）。风险点：FlowLayout 在 Form 行内
  高度计算、书库大时递归统计耗时（onAppear 主线程）。真机
  复验点：设置页浅色与首页一致、一屏看全、版本与包一致、
  缓存清除后占用归零、书库占用与实际大致相符。

### D-40 后台播放接线与锁屏控制（2026-12-19 srv 报告 LS 容器内切后台音频暂停）

- 已核实：project.yml 已声明 UIBackgroundModes audio、会话
  .playback/.spokenAudio 并 setActive、无进后台暂停逻辑；但设置
  「后台播放」backgroundPlayback 从未被读取（死设置）。客应用在
  LS 宿主进程内运行时其 Info.plist 后台模式不生效，后台持续
  取决于宿主保活；宿主被系统挂起则本仓代码不运行、救不了，
  需 srv 侧信息判别（宿主保活状态等），不在本仓猜修。
- 本仓接线：App scenePhase 进 .background 时按开关处理——关=
  自动暂停，开=不暂停；设置页文案按实际行为改并注明容器内
  取决于宿主保活。暂停改 pauseRequested 机制：合成中暂停也
  生效（播前挂起等 resume），此前合成中点暂停会被下一句
  播放覆盖。
- 锁屏/控制中心：MPNowPlayingInfoCenter 显示书名（试听为
  「音色试听」）/章名/句进度（总句数作时长、当前句作已播）/
  播放速率，停止/播完/失败清除；MPRemoteCommandCenter 注册
  播放/暂停/切换/上下句，跳句经 pendingJump 由播放循环消费，
  暂停态跳句后仍暂停。
- 音频中断：interruptionNotification 开始时若在播则暂停记账，
  结束且系统 shouldResume 且此前在播则重激活会话续播；
  用户手动暂停不被中断结束擅自续播。
- 死开关全仓扫描（设置字段逐个查读取处）：仅 backgroundPlayback
  一处真死开关，已接线。顺带查出段落档/标题档停顿此前只进
  音频缓存键、逐句管线从未生效（SSML build 的 break 只在
  整段合成路径，播放器走 buildSentence）：playChapter 改逐段
  过滤切句，标题末句/段末句后经 pauseOverrides 用标题档/
  段落档停顿。ReaderSettings.margin 为旧 JSON 兼容字段
  （horizontalMargin 跟随），非 UI 开关，保留。其余阅读/TTS/
  书架设置均有读取处。
- 未编译（本地无工具链）。风险点：MediaPlayer 远程命令在
  容器宿主进程内的注册归属、Now Playing 与宿主自身音频的
  冲突、scenePhase 在容器内的投递。真机复验点：独立安装
  锁屏见书名章名且可暂停/上下句；关后台播放切后台即停、
  开则继续；来电中断后自动续播；段落/标题停顿可闻。

### D-41 自动深色 / 恢复默认 / 字体下载（2026-12-19 srv 真机反馈三项）

- 自动深色（撤 D-33 锁定浅色）：外观三档跟随系统（默认）/
  浅色/深色，设置页 segmented，持久化进 settings.json
  （SettingsBundle.appearance 可选字段，旧包兼容）；根视图
  preferredColorScheme(mode.colorScheme)，跟随系统为 nil。
  首页底/卡片/chip/搜索框/强调色按 colorScheme 双色，文字
  语义色；设置/TTS/目录为系统 Form/List 语义配色自动适配；
  Aa 悬浮面板表单 colorScheme 跟随面板底色明暗（自动夜间
  纯黑面板配深色表单），不混搭白行。
- 阅读页自动夜间规则：深色外观 + followAppearanceTheme 开
  （默认，Aa 主题区可关）+ 当前浅色主题 + 未用自定义色/
  背景图 → displaySettings 显示副本以纯黑渲染，不改存储
  themeName，切回浅色自动恢复原主题；自定义色/背景图是
  显式选择永不覆盖；深色下手动点选浅色主题自动关跟随，
  尊重手动选择；手动浅/深档同理（colorScheme 即所选档）。
  颜色类读取（正文/栏/面板/页眉页脚）一律走 displaySettings。
- 恢复默认：Aa 预设行「恢复默认」确认后 draft=出厂默认，
  作用域随每书独立开关（开=只重置本书，关=全局），确认
  文案写明，正文实时可见；TTS 页底部「恢复默认」重置
  语速/音调/六档停顿/提前缓存/音频保留/睡眠/后台播放，
  区域/音色保留，密钥（Keychain）与过滤规则不动，文案写明。
- 字体无效根因（论证后修）：宋体-简/楷体-简/圆体-简在
  iOS 是 Apple 可下载字体、不预装，STSongti-SC-Regular /
  STKaiti-SC-Regular 等 PostScript 名本身正确，未下载时
  UIFont(name:) 返回 nil，旧 uiFont 静默回退系统黑体，
  故选楷体正文仍黑体样（srv 截图）。黑体走系统苹方始终
  可用。修法 FontSupport：字重面映射（宋体 Light/Regular/
  Bold/Black，楷体无 Light 面细=Regular、中=Bold、粗=Black，
  圆体 Light/Regular/Bold；无对应面 Aa 明示已用最接近面），
  选中未下载面经 CTFontDescriptorMatchFontDescriptorsWith
  ProgressHandler 按需下载（Apple 官方 downloadable 路径，
  需联网），FontDownloadManager 记下载中/失败状态，Aa
  字体改标签云：每项以该字体预览「字体」二字 + 需下载/
  下载中/失败点重试标注，导入字体同样预览与未生效标注；
  阅读页渲染时若选中面未下载自动触发下载，完成后状态
  变化重渲染换真字体，下载期间暂黑体且面板明示不冒充。
- 未编译（本地无工具链）。风险点：可下载字体在 LS 容器
  宿主进程内的下载/注册归属、CTFontDescriptor 进度回调
  线程、Aa 标签云在 Form 行内高度、preferredColorScheme
  nil 跟随在容器内的投递。真机复验点：系统深色首页/设置/
  TTS/Aa/目录深色可读无白底白字；阅读页自动纯黑、切浅色
  恢复米黄、深色下手选米黄后不再自动黑；外观三档切换；
  Aa/TTS 恢复默认作用域与保留项；选楷体见需下载→下载中
  →正文真楷体，宋体/圆体同，字重面变化可见。

### D-42 应用图标含深色/tinted（2026-12-19 srv 追加）

- 此前无图标（默认白）。Tools/make_app_icon.py 程序化绘制
  （PIL 超采样，无外部素材）：深绿渐变底 + 米黄打开的书
  （页弧/书脊/文字行）+ 金色书签带，1024 PNG 三版：
  浅色深绿底、深色近黑绿底书页提亮、tinted 灰度明度分层。
- Sources/Assets.xcassets/AppIcon.appiconset Contents.json
  配 universal iOS any/dark/tinted luminosity appearances，
  project.yml ASSETCATALOG_COMPILER_APPICON_NAME=AppIcon，
  Sources 目录 glob 自动纳入。源图即三版 PNG，脚本留 Tools。
- IPA 验证方法（下次出包执行）：解包后 Payload/NovelReader
  .app 内应有 Assets.car 且 Info.plist CFBundleIcons/
  CFBundlePrimaryIcon 指向 AppIcon（actool 编译产物），
  或 AppIcon*.png 散图；真机主屏浅/深色模式图标随外观
  切换，tinted 在主屏自定义着色时生效。未编译未出包，
  本轮只核 PNG 尺寸/Contents.json 合法。

### D-43 爱阅记 .nrs 听书配置导入兼容（2026-12-19 srv 追加）

- schema 按公开生成器核实（yy4382/ms-ra-forwarder、
  tts-importer）：JxdAdvCustomTTS 顶层 + ttsHandles 多步，
  forGetMethod 1=GET/0=POST，params 文本占位 %@，
  parser.playData=ResponseData 为响应体即音频。
- 解析层（NRSConfigParser）：JSON 直读单对象/数组/顶层
  包装键探测（configs/list/data/items/ttsConfigs 等一层）；
  校验 _ClassName 与 ttsHandles/url，错误报明字段与第几
  步；.nrs 若为 zip/plist 包装格式明确报错请 srv 发真实
  样本再补，不猜内部结构。params 数字/布尔保真。
- 执行引擎（NRSExecutor）：按 handles 顺序请求，%@ 替换
  过滤后句文本（GET 查询编码、POST 依 Content-Type 走
  JSON 体或 form，默认 form）；playData 支持 ResponseData
  与 JSON 路径（a.b[0].c）提取 base64/data URI/音频链接
  再取；前步 parser 字段进变量表，后步 {字段}/$字段/整值
  引用替换；不支持的 processType/解析规则（正则/xpath）
  明确报错不静默；200 返回 JSON 错误体冒充音频也报错。
  useCookies=false 整条无 cookie 会话；loginUrl 只提示
  需先在爱阅记登录，不做网页登录。
- 整合：引擎选择（Azure 内置/.nrs 配置）持久化在
  TTSSettings，配置本体存 Application Support/NRSConfigs
  .json 排除备份（headers 可能带 token，不进 Documents）；
  同 ID 导入覆盖，删选中配置自动切回 Azure，导入不自动
  切换引擎。逐句/提前缓存/已播缓存/停顿/过滤/高亮/
  Now Playing 全复用同一管线，合成按引擎分发，失败原因
  带步号进播放错误提示（不再只说 Azure）。音频缓存键含
  引擎指纹（Azure 区域/.nrs 配置内容哈希）防串音，旧键
  格式变化后旧缓存文件靠过期清理回收。语速/音调只对
  Azure 生效，.nrs 由配置 params 决定，面板文案写明。
- 构造样本单测 12 个（GET/POST form/POST JSON 请求构造、
  JSON 路径 base64 与链接提取、数组/包装导入、坏文件
  报字段、变量替换、processType 不支持、引擎旧 JSON
  兼容、缓存键分离、指纹）。未编译（本地无工具链）。
  真机复验点：导入真实 .nrs 见配置名、点选后试听出声、
  朗读本章逐句高亮与停顿、切回 Azure 正常、删配置回
  Azure；真实样本若为包装格式按报错发样本补解析。

### D-44 .itts 听书配置容器导入（2026-12-19 srv 发样本追加）

- srv 样本 261017.itts 实测：WinZip AES 加密 ZIP
  （method 99、强度 3=AES-256、真实压缩 deflate），内含
  单个 configs.json（20839 字节）。固定口令未知（常见
  候选 21 个均不对，可能是爱阅记固定口令或导出者自设），
  不猜不暴力破解：加密包弹口令输入，用户输对才解；
  口令只在内存用一次，不落盘不进日志，错口令明确报错
  可重试。样本内容与口令不进仓。
- 解密自实现（ITTSArchive，CommonCrypto）：中央目录解析
  选 configs.json（次选任一 .json）；AES extra field
  （0x9901）读强度 1/2/3 与真实压缩方式；PBKDF2-HMAC-
  SHA1 1000 轮派生加密/MAC/校验密钥，2 字节校验判错
  口令，AES-CTR 小端计数器从 1 起解密，HMAC-SHA1 前
  10 字节验完整；deflate 用 Compression 框架 raw 解。
  未加密 zip 直接取 JSON。传统 ZipCrypto 不支持、明确
  报错（二选一选报错）。configs.json 内容走现有
  JxdAdvCustomTTS 解析，与 .nrs 同列表同引擎。
- 单测 6 个：pyzipper 独立生成的 WinZip AES-256/128
  向量（固定测试口令）正确口令解出并解析、未输口令
  抛 passwordRequired、错口令抛 wrongPassword、未加密
  zip 直读、非 zip 报错。算法另以 Python 按同规格复算
  向量校验/HMAC/明文一致。未编译（本地无工具链）。
  真机复验点：导入真实 .itts 弹口令框、输对见配置名
  点选试听、输错提示重试、取消不导入。


### D-45 自然听书韵律控制（2026-12-19 srv 指南追加）

- 按《在线 TTS 自然听书韵律控制开发指南》实现独立
  「自然听书模式」，默认开（小说预设 + Hybrid + 自然
  强度），关 = 原有六档逐句行为。分层模块
  Sources/TTS/Prosody.swift：TextPreprocessor（原文/
  标准化分离、不删标点不改字、空行分段普通换行衔接、
  场景标记/章节标题识别）→ PunctuationAnalyzer（中英
  标点、连续问叹/省略号整组、引号括号、破折号；
  Mr. Smith/3.14/iOS 17.5 句点不误切）→
  SemanticSegmenter（句切分、>48 字长句意群/换气切分、
  连接词意群转换）→ DialogueAnalyzer（引号对话、人物
  切换、嵌套引号内不切、同引号短句连贯）→
  ProsodyController（参数集中 ProsodyParameters）→
  TTSProviderCapabilities（Azure SSML/break/rate/pitch；
  导入引擎无 SSML 靠分段间隔）。播放复用现有队列
  （提前缓存/取消/重试/高亮/Now Playing 不变）。
- 参数（指南 §3）：逗号180(140-250)/顿号100(70-140)/
  分号280(220-380)/冒号250(180-350)/句号400(320-550)/
  问号450(350-600)/叹号400(300-550)/省略号650
  (450-1000)/破折号300(200-450)；语义短语80/意群160/
  换气220/句末400/对话300/段落650/场景1000/章节1500。
  不叠加，优先级章节>场景>段落>对话>句末>标点>短语；
  同档停顿按段文本哈希确定性微变 ±8% 防机械一致。
- 预设五档（§7）：小说=基础表；悬疑省略号850/悬念句
  700/对话380；快节奏逗号160/句末300/对话215/段落500；
  舒缓逗号225/句末500/省略号900/段落800；科普句末450/
  段落725/意群200。停顿强度 0.75/1.0/1.2/1.4，章节档
  不乘系数保底。用户可调开关/风格/策略/强度/段落/
  对话/章节滑杆，持久化旧 JSON 兼容，并入 TTS 恢复默认。
- 策略三档（§9）：Native 不加额外停顿；Hybrid（默认）
  只补段落/场景/对话/章节/标题边界，句内交引擎，
  Azure SSML 省略 mstts:silence 保留原生韵律；Manual
  系统全控，Azure 句内 mstts:silence exact 按计算值、
  Sentenceboundary 置 0、句间播放器静音间隔防重复，
  非 SSML 导入引擎全靠分段间隔。引擎原生停顿无法
  精确测量，配置值是插入目标，不宣称实际总静音等值
  （设置文案已注明）。韵律指纹进已播缓存键防串音；
  播放中改韵律设置失效已缓存音频重补。
- 接入：ReaderView.playChapter 过滤后（过滤不改原文）
  交韵律引擎产出段+段后停顿，pauseOverrides 全覆盖；
  章节停顿在章节结束段计算（单章朗读末段不实际等待，
  跨章连续朗读未实现，文案已注明切换时生效）。
- 单测 Wave10 共 21 个（指南 §12 标点/语义集：缩写
  小数、连续标点、中英混排、长短句、多人物对话、嵌套
  引号、段落/场景/章节优先级不叠加、策略差异、SSML
  落点、预设/强度/章节保底、微变确定性、旧 JSON、
  缓存键、原文保留）。未编译（本地无工具链）；播放
  连续性与自然度未验收，待 srv 真机试听：Hybrid 长篇
  连读有无机械停顿/重复停顿、对话轮次是否连贯、段落
  场景切换是否自然、Manual 与 Hybrid 对比、五预设
  听感、导入引擎分段间隔、暂停/跳转/换章无重叠漏播。

### D-46 第九波：跨章连续朗读/书签/全文搜索/内嵌图/阅读统计（2026-12-20 srv「还有其它功能继续做吧」）

- 跨章连续朗读：TTSSettings.continuousChapter 默认开（朗读面板
  播放区开关，恢复默认回开）。播放器新增 onNaturalFinish 回调，
  仅整章自然播完触发（手动停止/睡眠定时/合成失败不触发）；
  ReaderView 等待章节停顿（自然听书开用章节停顿档默认
  1500ms、Native 策略 0、自然听书关固定 1500）后同步翻到
  下一章续读，Now Playing/高亮/进度随 playChapter 更新，
  最后一章停。等待中点停止/离开阅读页/手动重播由 token
  作废等待任务；离开阅读页后不自动跨章（无同步翻章界面）。
  纯策略 ContinuousChapterPolicy 单测覆盖。
- 书签：Bookmark（书 ID/章/段/章名/摘录 60 字/时间）随
  settings.json 持久化、按书隔离，删书连带删。顶栏书签图标
  在当前锚点段切换加/删（已加实心）；目录页改目录/书签
  双页签，书签列表点跳章段、左滑删除、空态说明。
- 全文搜索：BookSearch 纯逻辑搜全部章节段落，大小写不敏感、
  同段多次命中逐条、摘录带前后 30 字上下文与命中偏移、
  上限 200 条防卡（UI 提示缩小关键词）。顶栏放大镜打开
  搜索页，点结果跳章段并在正文橙底高亮全部命中
  （简繁转换开启时高亮按输入词匹配显示文本，可能对不上，
  搜索本身按原文）。
- EPUB/MOBI 内嵌图：InlineImageExtractor 把 img/image 标签
  换私有标记后段落切分，按原文位置记插入段位（段前/章末），
  Chapter.inlineImages 持久化（旧 chapters.json 无字段取空）。
  EPUB 按 spine XHTML 相对路径（含 ../、百分号解码、单双
  引号 src/xlink:href）提取图片资源落盘 Books/<id>/images/
  同图只存一份，纯图章（封面页）保留；无图 EPUB 结果不变。
  MOBI 按 MOBI 头 firstImageIndex（记录 0 偏移 108）+
  img recindex（经典 MOBI 1 起，规格直读）提取图片记录，
  扩展名按魔数判定；KF8 kindle:embed:XXXX 按 base32 序号
  映射同路提取，但该映射未经真实 AZW3 样本验证，图错位/
  缺图时以真实样本再校（不宣称已验证）。阅读页段间插图
  全宽显示，点按全屏放大（双指缩放/拖动/双击复位）。
  DOCX/RTF/FB2/CHM 内嵌图本波未做，不冒充。
- 阅读统计：Book 新增 readingSeconds/totalCharacters/
  readCharacters（旧 library.json decodeIfPresent 兼容不丢
  书架）。导入时统计总字数，旧书打开回填；已读字数按当前
  章之前章节+本章锚点段估算且只增不减。计时按阅读页前台
  停留每 5 秒 tick，无操作 120 秒后暂停累计防挂机（翻页/
  点按/滑动/锚点变化/朗读中算操作），30 秒批量落盘、
  离开落盘。首页统计区改藏书/在读/阅读时长/已读字数，
  设置数据区加累计时长、已读/总字数、最近阅读书名与时间，
  均为真实累计数。
- 单测 Wave11 共 14 个（跨章策略/停顿档/旧 JSON、书签摘录、
  搜索大小写/上下文/多命中/上限、计时防挂机、统计格式、
  Book/Chapter 旧 JSON、内嵌图位置/相对路径、EPUB 构造包
  落盘与无图不变、MOBI recindex 构造样本落盘）。
  未编译（本地无 Swift 工具链），静态自查括号配平/无 TODO。
  真机验收清单：跨章播完等约 1.5 秒自动下一章且页面同步
  翻章、关开关只读本章、最后一章停、等待中停止不续；
  书签加/删/跳转/左滑删；搜索跳转段落与高亮；EPUB 图文
  位置与点按放大、MOBI 图位置；阅读数分钟后首页/设置
  时长与字数增长、挂机 2 分钟后不再增长。

### D-47 UnRAR 引入：RAR4/RAR5 压缩条目真解压（2026-12-20 srv「UnRAR 依赖引入」，推翻 D-14 的暂缓）

- 依赖：UnRAR 7.1.8 源码（rarlab.com `unrarsrc-7.1.8.tar.gz`）vendored 进
  `Sources/UnRAR/`（上游 OBJECTS+LIB_OBJ 的 .cpp + 全部 .hpp + license.txt，
  114 文件约 952KB）。许可（license.txt 原文要点）：可免费用于处理 RAR
  档案的任何软件；不得用于开发 RAR/WinRAR 兼容压缩器或重造 RAR 压缩
  算法；分发修改源码须在许可/文档与源码注释中附该段——本项目仅解压
  自用，`NRUnRAR.h` 注释与本条即附带说明。
- 包装层 `NRUnRAR.h/.cpp`：C 接口 `nr_unrar_extract_all`，回调拒绝
  口令/换卷请求（返回 -1），加密头返回 ERAR_MISSING_PASSWORD(22)；
  Swift 侧 `RARParser.extractEntries` 解到临时目录读回条目，
  22/24→「已加密需要口令」明确报错不猜，13/14→坏档，其余→解压失败码。
  桥接头 `Sources/App/NovelReader-Bridging-Header.h`；project.yml 加
  RARDLL 等宏、C++11、头搜索路径与上游同款 warning 抑制。
  注意 dll.hpp 依赖 rar.hpp/os.hpp 的 CALLBACK/HANDLE 类型，包装层
  必须先 include rar.hpp（本地编译实证，漏了整片报错）。
- 功能：CBR 压缩图片页真解压；RAR/CBR 包内书籍与 ZIP 容器同路逐本
  导入（`LibraryStore.importBooks`），无书籍条目回落漫画解析。
  格式分级：cbr/rar 移入 wave4 全支持，partial 只剩 chm/djvu；
  设置页格式标签加 CBR/RAR、部分支持文案去掉 RAR。
  旧 parseRAR4/5 头解析保留作结构对照，不再是导入路径。
- 验证（本地，2026-12-20）：vendored 源码在 Linux 以官方 makefile
  宏编译 libunrar 成功；包装层与之链接后解 RAR5 压缩漫画样本
  （rar 7.12 -m5 造）与 RAR4 压缩包内书样本（rar 6.24 -ma4 -m5 造，
  RAR7 已移除 RAR4 创建）均逐字节一致；加密头样本返回 rc=22 与
  Swift 映射一致；手写零 CRC 旧样本 rc=14 坏档，旧单测相应改判
  明确报错（机制已实证，非放宽断言）。三样本 base64 入
  `Tests/Wave12UnRARTests.swift`（5 项：RAR5 页字节序、RAR4 包内书、
  加密报错、坏档报错、分级）。
- 未证实/风险：iOS 上 C++ 编译与桥接头、XcodeGen 对 vendored
  头文件/license.txt 的处理、包体积增量均须 CI 构建证实（本批未编译
  未构建）；分卷档案回调拒绝会明确报错；真实 CBR 样本待真机验收；
  条目路径穿越依赖 UnRAR 自身拒绝绝对/.. 路径，未单独构造验证。
- 真机验收：导入压缩 CBR（非 stored）能翻页；RAR 包内 epub/txt
  逐本入架；加密 RAR 弹明确报错不卡死。

### D-48 第十波：四格式内嵌图/划线笔记/数据备份/按章睡眠（2026-12-20 srv 继续攒批）

- DOCX/RTF/FB2/CHM 内嵌图（复用 D-46 落盘/段间插图/点按放大）：
  通用 InlineImageWriter（同 key 只存一份、images/ 落盘）+
  InlineImageExtractor.extractMarkers（解析时图片引用写私有标记
  混段落，提取时按位置生成 InlineImage 并摘标记）+ 魔数判格式
  （判不出如 EMF/WMF 跳过该图不冒充）。DOCX 走 a:blip r:embed /
  v:imagedata r:id + word/_rels 关系表；FB2 走 body 内 image
  href="#id" + binary base64（段内图排段后，封面 description 图
  不入正文）；RTF 捕获 \pict hex 与 \bin 原始字节，
  {\*\shppict} 取新格式、{\nonshppict} 旧回退整组跳过防重复；
  CHM 主题 HTML img 相对路径查目录条目，未压缩段直读、
  MSCompressed 段复用 LZX 整段解压（仅图片在压缩段时解压失败
  降级无图、正文照常；HTML 在压缩段仍原行为明确报错）。
  四格式图片缺失/损坏/格式不支持一律跳过该图，正文不受影响。
- 划线笔记：HighlightNote（书/章/段/章名/摘录 200 字/颜色黄绿
  蓝粉/笔记/时间）随 settings.json 按书隔离，删书连带删，同位置
  至多一条、重复划线改色改笔记。长按段落菜单划线选色/写笔记/
  取消划线，正文整段淡色底；目录页加「笔记」页签（点跳原文、
  左滑删、长按编辑）。
- 数据备份：单个 .nrbackup（ZIP：backup.json 清单 + Books/<id>/
  原书/章节缓存/图片 + Fonts/ + ReaderAssets/）。明确不含 Azure
  密钥（Keychain）与 .nrs/.itts 导入引擎配置（可能带 token），
  清单内 TTS 设置导出时强制切回 Azure 并清配置选择，设置页文案
  明示。导入先解析清单弹确认（覆盖/新增本数、书签笔记数），
  同 ID 书以备份为准覆盖文件/进度/书签/笔记，本机其它书保留，
  设置整体恢复；条目路径安全检查拒绝对路径/..穿越/非白名单目录。
- 按章睡眠：TTSSettings.sleepChapters（0=不按章停，旧 JSON 兼容，
  恢复默认含此项）与分钟睡眠并列、任一先到先停，设置页与朗读
  面板均可调（1/2/3/5/10 章）。SleepChapterPolicy 纯逻辑：
  手动重播重新计数，设了按章停即使跨章连续关也连播到该章数，
  最后一章永远停。
- 单测 Wave13 共 13 项（标记位置/魔数、DOCX·FB2·RTF·CHM 构造
  样本图位置与缺失降级、RTF shppict 去重与 \bin、笔记模型、
  备份脱敏/合并计划/路径安全/清单往返无密钥、按章策略/旧 JSON）。
  未编译（本地无 Swift 工具链），静态自查括号配平/无 TODO。
  真机验收清单：四格式带图样本图位置与点按放大、RTF Word 导出
  样本不重复图；长按段落划线四色/写笔记/取消、笔记页签跳转
  编辑删除、重启后保留；导出备份到文件、删一本书后导入恢复、
  同书进度以备份为准、导入后 Azure 密钥需重填且引擎回 Azure；
  按章睡眠设 2 章连播两章停、与分钟定时并列先到先停。


### D-49 第十一波重点优化：TXT 分章/阅读自定义/合成增强/缓存进度/悬浮球（2026-12-20 srv 指定）

- TXT 章节识别重写为 TXTChapterSplitter（Parsers.swift 只转发，
  RTF/DOC 纯文本共用）：行级分类卷/章/特殊/正文。章级覆盖
  第X章/节/回/话/幕（中文数字+阿拉伯+全角）、Chapter/Part/Book N、
  纯数字标题（001/12、/3. 副题）；卷级第X卷/篇/集/部/卷X 分级
  （章标题带「卷名 · 章名」前缀，卷本身无正文不单独成章）；
  特殊章序章/楔子/引子/前言/后记/番外/尾声/大结局/终章/外传等；
  装饰符【】《》★# 等包裹可识别、标题清理去装饰符。防误判：
  整行命中才算标题、正文行中间含「第X章」不切、>60 字行不作
  标题、副题含句末标点不算、4 位年份纯数字不算；目录页抑制
  （正文前连续 >=4 标题行或任意处 >=6 行无正文间隔，降为正文
  保留在前言章不切碎，真章照常切）；纯数字噪声抑制（与真章
  标题并存时数字行降正文，数字行远多于正文时全降级）；无标题
  书按约 6000 字/章均匀分章兜底（段落不切碎、章名第N部分，
  短书单章正文；只识别到一章且超长同样兜底拆）。导入后预览
  修正未做（章节数合理性靠识别+兜底，目录页可查）。
- 阅读自定义增强（审计现有 Aa 后补短板，不重复）：页眉页脚
  组合内容（书名+章名/章节数/章内进度/时间+电量）+ 页眉页脚
  各自左中右对齐；进度样式加圆环/百分比+进度条；点按三区
  动作各自可选（上一页/下一页/显隐菜单/无动作，默认左上中
  菜单右下）；长按选词开关（textSelection 真生效）。全部旧
  JSON 兼容、Aa 悬浮面板实时预览。
- 在线合成增强：Azure 情感风格 style+styledegree（SSML
  mstts:express-as 包 prosody，style 字符白名单防注入）；支持表
  不编造——AzureVoice 解码 voices/list 的 StyleList，UI 只列
  在线拉取表中当前音色的风格，未拉取/无风格明确提示，已选
  风格不在支持表橙字警告可清除；风格进音频缓存键与设置变更
  失效。语速/音调滑杆 5%→1% 步进+步进器。失败自动重试退避
  （SynthesisRetryPolicy：网络/超时/429/5xx/空音频最多 3 次
  尝试间隔 0.5/1.5s，密钥/配置/解析类不重试，取消立即停）；
  Azure 请求 30s 超时、导入引擎单步 20s/取音频 30s 超时且
  超时文案区分（cookie 会话不换 session 保登录态，超时走单
  请求 timeoutInterval）。句间衔接沿用提前缓存预合成+段后
  停顿间隔，播放中持续补缓存。
- 合成缓存进度：播放器发布 cacheProgress（已缓存句/总句、
  当前句后已缓存字/提前目标、合成中数，纯计算
  SynthesisCacheProgress 单测），阅读页朗读时顶部细条实时
  显示（半透明、不截点击不挡正文），朗读面板状态行同步。
- 朗读悬浮球：朗读时阅读页右下悬浮球，进度环=本章句进度、
  图标播放/暂停，拖动跟手松手贴最近左右边、纵向夹屏内；
  点按展开小面板（句进度/已缓存、上一句/暂停继续/下一句/
  停止、语速 ±5% 即时生效并失效缓存重补）；不朗读隐藏。
  与朗读面板共存（面板管配置、悬浮球管播放控制），层级在
  Aa 面板与缓存条之上。
- 单测 Wave14 共 17 项（标题分类各类与误判例、卷分级、目录
  不切碎、纯数字书/噪声、无标题均匀兜底、自定义新字段旧
  JSON、style 注入/校验/StyleList 解码/缓存键、重试策略、
  NRS 可重试性、缓存进度计算），总计 183。未编译（本地无
  Swift 工具链），静态自查。编译风险点：枚举关联值默认值、
  悬浮球拖拽与点按手势共存、textSelection 条件分支、
  ProgressView 缩放。真机验收：带目录/卷/番外的 TXT 导入
  章节数与目录层级、无标题长 TXT 均匀分章；Aa 改对齐/进度
  样式/点按动作/选词当场生效；在线拉取音色后选风格试听、
  换不支持风格的音色见警告；断网/限流时自动重试后报错文案；
  朗读时缓存条数字增长、悬浮球拖贴边/展开控制/语速调整。

### D-50 第十二波：WiFi 传书/书架分组/封面自定义/每日目标（2026-12-20 srv 指定攒批）

- WiFi 传书：NWListener 本地 HTTP 服务（WiFiTransfer.swift），
  默认关、手动开启、离开页面自动关；显示局域网地址
  （en0 IPv4 + 随机端口）与 CoreImage 二维码；浏览器上传页
  multipart 多文件，文件名清洗只取基名拒隐藏文件、格式白名单
  同 BookFormat、单请求上限 300MB；上传落临时目录走现有
  importBooks 管线（容器多书同路），逐文件结果回显浏览器与
  App。无鉴权，仅可信局域网——App/网页文案明示；
  NSLocalNetworkUsageDescription 已加。HTTP/multipart 解析
  纯逻辑单测；真机局域网（权限弹窗/路由器隔离/大文件）待验。
- 书架分组：BookGroup 本体随 settings.json，Book.groupID
  归属（旧 library.json decodeIfPresent 兼容）；建/改名/删
  （重名与空名明确报错，删组书回未分组，悬空 groupID 按
  未分组不丢书）；首页分组 chips 筛选（全部/未分组/各组带
  本数）+ 全部分组视图按组分节可折叠；长按书移入分组。
- 封面自定义：长按书从相册（PhotosPicker）/文件换封面，
  JPEG 落 Books/<id>/custom-cover.jpg 随书目录备份/删除，
  CoverView 自定义优先、内存缓存换图失效；恢复默认删文件
  回色块封面。Book.customCoverFileName 旧 JSON 兼容。
- 每日阅读目标：目标分钟（默认 30，5–240 步进 5，设置页调），
  DailyReadingLog 按本地自然日累计、保留 90 天，与每书
  readingSeconds 同源双写（addReadingSeconds，防挂机口径
  不变）；首页进度环卡（今日分钟/目标/百分比/达成徽标），
  达成同日只弹一次提示（goalCelebratedDayKey 持久化）。
- 备份联动：清单加 groups/dailyGoalMinutes/dailyLogs
  （可选字段，旧备份导入保持本机值），封面随书目录恢复。
- 单测 Wave15 共 11 项（HTTP 头/multipart 二进制/文件名清洗/
  页面转义、分组名规则/悬空归属、Book 与备份清单旧 JSON、
  目标进度/跨日累计/裁剪），总计 194。未编译，静态自查。
  真机验收：WiFi 开服务电脑浏览器传 txt/epub 多选入架、
  关页服务停、地址二维码可扫；分组建改删/移书/筛选折叠/
  重启保留；换封面相册与文件两路/恢复默认/重启保留；
  目标改分钟、读满达成弹一次、次日清零。

### D-51 第九至十二波攒批审计与修复（2026-12-20 srv「审计」）

两路只读审计（死开关/旧 JSON、缓存键/并发/路径安全/未证实
标注），结论高 7 / 中 17 / 低多项。已修：
- 高：睡眠定时跨章重置（截止时间定格、自动续章不重置、
  播放中改定时重排）；试听误触发续章（isPreview 清回调、
  停止统一入口）；解码失败静默覆盖（容错解码全覆盖+
  损坏文件隔离改名+首页提示）；备份非原子（staging+
  完整性校验缺书文件整包拒绝）；备份注入 Azure region
  （解码/脱敏/请求三处白名单）；备份文件名穿越删文件
  （safeBasename 全使用点）；UnRAR vendored 缺被 include
  的 37 个 .cpp（已从 rarlab 7.1.8 官方源补齐至 153 文件，
  vendored 目录本身本地编译 49 对象归档成功，project.yml
  排除被 include/非 lib 对象防重复符号——D-47 原「Linux
  编译成功」说法当时不成立，现已实证更正）。
- 中：播放中改停顿失效缓存+文案明示下章生效段后停顿；
  情感风格换音色自动清/未校验明示；备份摘要补分组记录
  覆盖+goalCelebratedDayKey 入清单+孤儿引用过滤；恢复后
  同步播放器；过期缓存不命中不续命+清除连带内存缓存；
  WiFi waiting 死开关、负 Content-Length 崩溃、连接上限
  4、只监听 WiFi 接口、上传页无鉴权明示；滚动锚点跟随
  可见段（书签/统计/章内进度）；背景图/字体引用计数；
  synthesized 结构容错解码；预合成任务令牌防旧音串播；
  备份条目数/总量上限+Books 条目绑定清单；ZIP/CBZ/EPUB/
  DOCX 解压预算（单条目/总量）；跳句打断句间停顿。
- 低已修：数值解码夹取、对话停顿夹取与 UI 对齐、筛选
  悬空回全部、删书清每书设置、SSML 音色名转义。
- 记账未修：预缓存进度口径、自定义字体字重无效提示、
  页脚关进度样式、时间电量刷新、繁体搜索、备份孤儿文件、
  缓存键过宽、磁盘缓存容量上限、封面原图尺寸、字体下载
  超时、格式标签 AZW3/UMD 未验证提示（DESIGN 已标注）。
- 单测 Wave16 共 7 项，总计 201。未编译（本地无 Swift
  工具链），静态自查；UnRAR 仅 Linux 编译实证，iOS/XcodeGen
  excludes 效果待 CI。真机复验：睡眠+跨章、朗读中试听、
  无网开 WiFi、滚动模式书签位置、备份导入。

### D-52 第十三波：清 D-51 记账项 + 听书历史/章节预加载/书架批量（2026-12-20 srv 继续攒批）

A. D-51 记账未修项逐项处置（先定位机制再修）：
- 预缓存进度口径（已修）：旧口径已缓存/整章句数、当前句
  后字数/原始目标，与规划（含当前句整句累计、章末窗口
  小于目标、整句包含可超目标）对不上、永远不满格。
  改窗口口径：分母=PreCachePlanner 实际规划窗口句数/
  字数，窗口外缓存与合成中不计；关闭提前缓存窗口=当前
  句，未缓存不假满格。阅读页小条/悬浮球/朗读面板统一
  「已缓存 x/窗口句 · 已备 a/窗口字」。
- 自定义字体字重无效提示（已修）：导入字体单一字面、
  Resolver 按名取字体不吃字重，旧 Aa 只提示内置字面
  缺失。选导入字体+非常规字重时橙字明示不生效及恢复
  路径（FontWeightNotice 纯逻辑）。
- 页脚关进度样式（已修）：进度样式只作用页脚，旧 Aa
  页脚关时仍摆开关、且底部菜单百分比又偷用该样式。
  改为页脚开才显示「页脚进度样式」，关时文字说明；
  底部菜单百分比解耦常显，不再是死开关的隐藏作用面。
- 时间电量刷新（已修）：旧页眉页脚在渲染时算 Date/电量、
  无定时器，时间停住。内容含时间/电量且对应栏开启时
  每 15 秒刷新（clockTick），电量电平/状态通知即时
  刷新；不含时不跑定时器。
- 繁体搜索（已修）：旧搜原文、高亮按输入词匹配显示
  文本，繁体显示时对不上。改按显示文本搜索（繁体开
  搜转换后文本），搜索词原词/繁/简变体双向都认，
  摘录/章名为显示形态不再二次转换，高亮逐变体匹配，
  命中偏移与正文同坐标。
- 备份孤儿文件（已修）：导出 Fonts/ReaderAssets 改
  引用白名单（customFonts 记录、全局/每书/预设背景图），
  无记录残留与 .corrupt- 隔离文件不进备份；导入后清
  覆盖书目录/字体/背景中备份没带且恢复后不再引用的
  旧文件（原书/章节缓存/现封面永远保留；旧备份缺
  字段无法区分时字体/背景保守不删）。书目录内
  chapters.json 引用的图片页/内嵌图无法安全枚举，
  整目录保留不逐文件裁——此为保留项，理由是误删
  正文引用文件比多带文件代价大。
- 缓存键过宽（已修）：键收窄到真正进单句音频的字段，
  与 SSML 实际输出对齐——Azure 音色/整数百分比语速
  音调/合法风格+强度/有效 silence（Manual 韵律缩放值、
  Hybrid/Native 省略、关自然听书取逗号/分号/
  max(句间,省略号)，复用 ProsodyController 判定防漂移）；
  段落/标题停顿与韵律间隔是播放器静音不进键；.nrs
  只吃配置指纹+文本，配置指纹去掉 id/名称/来源文件；
  播放中改设置失效缓存改用同一音频指纹判定。
  保留项：Azure 区域仍进键——跨区部署模型无法证明
  音频一致，不猜。旧键文件靠保留天数/容量回收。
- 磁盘缓存容量上限（已修）：audioCacheMaxMB 默认
  200MB、0 不限、旧 JSON 兼容、恢复默认含此项，
  与保留天数并列；落盘后与启动/改设置/备份恢复时
  按最后访问 LRU 淘汰到上限内（单文件超上限也淘汰，
  内存份照常播放），听书页滑杆/步进可调。
- 封面原图尺寸（已修）：自定义封面落盘前最长边限
  600px 等比缩小（不放大、按显示方向算尺寸），旧大图
  读时 ImageIO 限尺寸解码不全尺寸进内存；同类问题
  阅读背景图一并限 1600px。
- 字体下载超时（已修）：60 秒未回调终态记 .timedOut
  明确终态，Aa 标签/状态文案区分超时与失败、可点
  重试；尝试令牌防超时重试后旧回调顶掉新状态，
  迟到完成且字体已到则清终态。
- 格式标签 AZW3/UMD 未验证提示（已修）：设置页
  AZW3*/UMD* 橙底区分，文案明示尚无真实文件样本
  验证（AZW3 内嵌图映射、UMD 真实块序变体），
  与 CHM/DJVU 部分支持说明并列，不再同等宣称。

B. 新功能三项：
- 听书历史/最近播放：ListeningHistoryEntry（书/章/
  句下标/句摘录/时间）随 settings.json 持久化（旧
  JSON 无字段取空），同书去重保留最新、至多 20 条；
  阅读页朗读句下标变化即记（试听/别书不记，播放器
  isPreviewPlayback 标记），删书/批量删连带清，
  备份清单带历史（旧备份保持本机并按书架过滤）。
  首页「最近听书」区（至多 5 条、清除全部/长按删
  单条），点按跳记录章并从记录句续播（句下标夹取）。
- 章节预加载：接近章末（阅读锚点距末 <=4 段或朗读
  句进度 >=80%）后台预热下一章、接近章首预热上一章
  的句计划（过滤+切句/韵律分段，ChapterSentencePlanner
  与 playChapter 共用构造）与内嵌图（至多 6 张限尺寸
  解码）；切章/跨章续读指纹匹配直接消费计划不重算，
  指纹含设置/规则/章内容不匹配不消费。缓存只留
  当前+相邻章（至多 3 章计划、图片随计划裁剪），
  离开阅读页取消任务并释放；不预合成音频（提前
  缓存管那件事）。说明：章节文本本体已随 chapters.json
  全量载入内存，预加载预热的是切章时真正要算的
  句计划与图片解码，不冒充解析预热。
- 书架批量管理：工具行「多选」或长按书「多选」进入
  （长按进入预选该书），网格/列表/分组节/筛选视图
  共用点选切换与选中角标；底部栏已选本数、全选/
  取消全选（当前筛选视图）、批量移入分组（含未分组/
  新建分组）、批量删除（确认框列本数与书名、不可
  恢复明示），完成/删除/移组后退出并清选中态；
  筛选/搜索/书架变化时剔除不可见已选，防删看不见
  的书（折叠分组内书仍属当前筛选，全选会计入、
  本数明示）。批量删/移走 LibraryStore 单次落盘，
  删连带书签/笔记/历史/每书设置/封面缓存/书目录。

- 单测 Wave17 共 18 项（窗口口径章末/跳句、字重提示、
  时钟判定、格式标签、字体超时、繁简双向搜索与偏移、
  备份孤儿/引用白名单、缓存键收窄各面、NRS 指纹、
  LRU 淘汰、容量设置兼容、封面尺寸、历史去重上限
  清理与旧 JSON、预加载策略/计划指纹裁剪、多选逻辑），
  并更新 Wave6/8/14 旧口径断言（机制变更非放宽），
  总计 219。未编译（本地无 Swift 工具链），静态自查
  括号配平/无 TODO/接线 grep。
- 真机验收清单：朗读时缓存条已缓存/窗口句与已备字
  随合成增长、章末能满格、关提前缓存不假满；导入
  字体选粗体见橙字提示；页脚关 Aa 无进度样式开关、
  底部菜单百分比常显；页眉时间跨分钟自动变、电量
  变化即时变；繁体显示搜简体词命中且高亮对位、
  简体显示搜繁体词命中；导出备份不含残留字体/背景、
  恢复默认封面后导入旧备份不复活旧封面文件；改段落
  停顿不重合成、改逗号停顿（关自然听书）重合成；
  容量上限调小后缓存占用降到上限内；大照片换封面
  后书架清晰且备份体积不暴涨；断网选楷体 60 秒后
  见下载超时可重试；设置页 AZW3*/UMD* 橙标与说明；
  听书后首页最近听书出现、点按从记录句续播、删书
  记录消失；读到章末切下一章朗读不卡、快速跳远章
  不串旧计划；多选批量删（确认本数）/移分组、筛选
  下多选、退出后选中态清零。

### D-53 第十四波：对话多音色 / 笔记导出 / 大书性能（2026-12-20 srv 继续攒批；原第 4 项无障碍 srv 明确「不需要」，已去掉）

- 对话多音色：DialogueAnalyzer.quotedRatio 算引号内实义字
  占比（嵌套深度≥1 都算），>=0.5 用对话音色——纯对话与
  「他说：『…长句…』」归对话，短引语+长旁白归旁白，防一句
  频繁换声。ChapterSentencePlan 带与 sentences 等长
  dialogueFlags（韵律/非韵律两路同判定，标题恒旁白）；
  播放器逐句 synthesisSettings(isDialogue:) 换音色合成，
  缓存键吃实际音色天然分键；情感风格只作用旁白（对话
  音色未必支持同一风格，合成时清风格防 Azure 拒绝）；
  听书页「对话多音色」区开关默认关、对话音色选择复用
  音色页（双目标），导入引擎明确提示不支持不假装；
  朗读中开关/换对话音色经播放器指纹补对话面失效缓存；
  恢复默认开关回关、对话音色选择保留。旧 JSON 兼容。
- 笔记导出：NotesMarkdownExporter 按章分组章内段序，
  摘录逐行引用块、笔记正文、颜色与时间；标题 #*_[]
  转义；文件名「书名-笔记.md」非法字符清洗。目录笔记
  页签顶部「导出 Markdown」走 fileExporter 落 .md，
  失败弹窗明示。
- 大书性能：①目录/书签/笔记/搜索结果均 SwiftUI List
  （行虚拟化），正文/图片页 LazyVStack，核查无全量建行；
  章节文本本体仍全量驻内存（chapters.json 架构，D-52
  已说明），本波不改存储模型。②全文搜索后台化：
  Task.detached 扫全章，BookSearch 逐章取消检查，新搜索
  取消旧任务旧结果不回填，搜索中转圈+文案，离页取消。
  ③导入后台化：LibraryStore 拆 prepare（nonisolated
  拷贝/解析/缓存落盘）+ commit（主线程入架），同步入口
  语义不变（WiFi 同路）；首页异步批量导入逐文件进度
  浮层（第几本/文件名/大小/解析中），导入中禁用导入钮，
  安全作用域全程持有。单文件内无百分比（解析器无进度
  回调，不编造百分比，阶段文案+转圈）。④打开大书
  chaptersAsync 后台解码/重解析，阅读页「正在打开」浮层，
  就绪后统计/续播/预加载照常。
- 单测 Wave18 共 7 项（对话判定/占比/嵌套、合成设置
  开关与导入引擎不假装、旧 JSON 与恢复默认、缓存键
  分离、计划标记两路对齐、Markdown 排序转义文件名、
  搜索取消），总计 226。未编译（本地无 Swift 工具链），
  静态自查括号配平（SSMLBuilder 字符串内括号为粗查
  误报）/无 TODO/接线 grep。
- 真机验收清单：开对话多音色读对话章听旁白/对话换声、
  关开关回单音色、导入引擎见不支持提示、朗读中开关
  不串旧音；笔记导出 .md 打开排版/章序/转义；大 TXT
  导入见进度浮层且首页可滑、导入中不能重复点导入；
  大书打开见正在打开提示不冻屏；大书搜索转圈出结果、
  连搜两次只出后一次；千章目录滑动不卡。

### D-54 第十五波：十三/十四波审计修复 + 睡眠淡出/段落收藏/书架排序（2026-12-20 srv 继续攒批）

A. 审计（Wave17/D-52、Wave18/D-53 新代码逐路核机制，
高 3 / 中 11 已修，记账 4）：

高：
- 备份孤儿清理误删图片：pruneBackupOrphans 把书目录
  全部相对文件喂 orphanFiles，referenced 只含原书/
  chapters.json/现封面——备份没带 images//pages/ 时
  恢复会删本机仍被 chapters.json 引用的内嵌图/页面
  图，与 D-52「整目录保留不逐文件裁」声明矛盾。改
  只裁书目录顶层文件，子目录一律保留。
- 章节后台加载离页回填：chaptersAsync 完成无令牌，
  离开阅读页后旧加载仍写 chapters 并走
  afterChaptersLoaded，听书历史续播入口会误起播。
  加 chaptersLoadToken，离页作废、旧结果不回填。
- 预加载取消重开记账互删：preload 任务收尾无条件
  remove inFlight/清 task，取消后同章重开新预加载
  时旧任务收尾删新记账（新任务变不可取消孤儿、
  可重复预热）。加每章任务令牌，只认令牌收尾。

中：
- 对话标题误用对话音色：计划层对标题句也算
  usesDialogueVoice，带引号章名（如「“走吧”」）用
  对话音色，与 D-53「标题恒旁白」不符。ProsodySegment
  加 isTitle，非韵律路标题段强制旁白，两路同修。
- 计划指纹只吃首尾段+总字数：中间段同长改动
  （备份覆盖等）误消费旧预加载计划。指纹改全段+
  内嵌图引用入哈希（一章哈希成本远小于切句）。
- 搜索高亮词错位+单章取消不及时：点结果按当前
  输入框词高亮（结果出来后改词即错位），改绑定
  出结果的 searchUsedQuery；取消只逐章查，单章
  超大时旧搜索继续抢 CPU，改每 128 段查一次。
- 听书历史每句整包落盘：句下标每句变化记历史、
  didSet 每句写 settings.json。改记录抑制即时
  落盘、5 秒合并写一次（内存位置最新，崩溃至多
  丢 5 秒位置）；删/清历史立即落盘。章下标越界
  （备份覆盖变短）记录不展示、不再记录。
- 设置页改睡眠不重排：SettingsView 只同步
  backgroundPlayback 到播放器，朗读中在设置页改
  分钟/按章睡眠对当前会话无效。改全量 ttsSettings
  同步；按章 remaining 朗读中改以当前章重计数，
  淡出最后一章标记同步播放器。
- 笔记导出文件名/结构：长书名超文件名上限、带
  换行/控制字符书名导出失败或成隐藏文件；标题
  换行、笔记行首 # 破坏 Markdown 结构。文件名
  清洗控制字符、去首尾点、书名截 60 字；标题
  单行化，笔记行首 # 转义。
- 缓存进度窗口缩小时停旧口径：refillCache 窗口
  缩到当前句直接 return 不发布，进度条分母停在
  旧窗口。改 return 前 publishCacheProgress。
- WiFi 导入仍卡主线程：onUpload 同步回调在主线程
  解析，与 D-53 导入后台化声明不符（只有首页文件
  导入走了异步）。onUpload 改 async，WiFi 走
  importBooksAsync 后台解析、完成再回浏览器结果。
- 容器导入条目名防御：prepareImportBooks 直接以
  entry.name 拼临时路径（解析器已取基名，但落盘点
  无校验）。落盘前再过 safeBasename，非法跳过报错。
- 批量/单本移组悬空：目标分组在菜单打开期间被删
  仍写入悬空 groupID。moveBook/moveBooks 校验
  分组存在，否则整批不动。
- 封面缩图先全尺寸解码：downscaledJPEG 先
  UIImage(data:) 全解码再缩小，大照片内存峰值仍
  在。改 ImageIO 限尺寸解码（与读时路径同法）；
  备份清单字体只带文件真存在的，不带悬空记录。
- 内嵌图放大路径直拼 fileName（含 ../ 可读到书
  目录外图片）：zoomSheet 过 safeBasename。

记账未修（机制已定位，代价/风险不值当本波动）：
- 对话音色与旁白同音色时开关仍失效缓存重合成
  （无串音，只是多费合成）；导入不可取消（进度
  浮层无取消钮，逐文件完成入架，取消需解析器
  取消点）；背景图引用文件本地已丢时备份清单仍
  带引用名（恢复后回退主题底色，不假装有图，
  剥离需改设置本体）；听书历史句摘录定位段落
  靠过滤后文本匹配，过滤改写过的句锚点停章首
  （续播句下标不受影响）。

B. 睡眠定时淡出：
- TTSSettings.sleepFadeEnabled 默认开（理由：只在
  设了分钟/按章睡眠时触发，未设定无任何作用；
  睡眠场景渐弱是预期行为），旧 JSON 无字段取开、
  类型不符容错，恢复默认含此项回开。听书页播放
  区加分钟定时选择（原只有设置页）+ 淡出开关与
  如实文案。
- 分钟定时：最后 30 秒线性渐弱到 0 再停
  （SleepFadePolicy.minuteVolume 纯逻辑）。每句
  新播放器先按口径设初始音量再用 AVAudioPlayer
  原生 setVolume(fadeDuration:) 渐弱，跨句不跳回
  满音量；长句跨过窗口起点时排任务在起点起渐弱，
  换句取消重排。跨章保留原截止（H1）淡出口径
  随之延续。
- 按章停：无预知整章时长，只在最后一章
  （remaining==1，ReaderView 传入播放器）的最后
  一句、其音频时长已知后最后至多 5 秒（不超过
  该句一半，短句不整句无声）渐弱；分钟截止在
  本句内先到时以分钟淡出为准。
- 暂停冻结淡出（取消渐弱任务、音量定格口径值），
  继续按剩余时间重排；手动停立即停不淡出、状态
  全清下次满音量；朗读中开关淡出立即生效（关回
  满音量、开补渐弱）；朗读中取消分钟定时撤销
  已排渐弱恢复音量。试听永不淡出。

C. 阅读页段落收藏：
- HighlightNote 加 isFavorite/hasHighlight（旧
  JSON 取未收藏/划线），纯收藏无颜色、收藏与
  划线可并存；长按菜单收藏/取消收藏切换（纯收藏
  再切换整条删、有划线只摘收藏标记），同加
  取消收藏与取消划线（有收藏/笔记时只摘划线
  标记保留记录）。正文收藏段右上角星标，笔记
  列表星标+「收藏」标记（纯收藏无颜色条），
  点跳/左滑删/长按编辑同笔记；导出 Markdown
  标收藏（纯收藏不写颜色），备份随 notes 同带，
  删书连带。按书隔离同笔记。
- 手势更正（2026-12-20 srv 拍板）：原双击段落
  收藏需单点延迟 300ms 消歧，srv 选「双击收藏
  去掉」。双击手势与消歧延迟/抑制状态全部移除，
  单点翻页/显隐菜单恢复即时；收藏只保留长按菜单
  入口，星标/笔记页/导出/备份不变。
D. 书架排序新增：
- ShelfSort 加最近添加/字数多到少/字数少到多。
  旧「导入时间」本就是 addedAt 倒序即最近添加，
  改名不新增重复档，旧 JSON "导入时间" 自定义
  解码映射最近添加不丢偏好，未知值容错回最近
  阅读。ShelfSortLogic 纯逻辑统一出口，分组
  分节/筛选/多选都在排序结果上分节过滤、顺序
  一致；并列以最近添加再书名定序。字数未知
  （totalCharacters=0 旧书未打开回填）两档都
  排最后，不冒充最少/最多。

- 单测 Wave19 共 13 项（引号标题旁白两路、指纹
  中间段、单章搜索取消、导出文件名/结构、孤儿
  口径、淡出分钟/按章策略与设置兼容恢复默认、
  收藏判定/旧 JSON/导出往返、排序三档与未知
  字数/最近阅读/旧 JSON 映射），并更新 Wave18
  导出标题断言（机制变更非放宽），总计 239。
  未编译（本地无 Swift 工具链），静态自查括号
  配平（字符串内括号粗查误报同前）/无 TODO/
  接线 grep。编译风险点：ShelfSort 自定义
  Codable、WiFi onUpload async 闭包、AVAudioPlayer
  setVolume fadeDuration 行为。
- 真机验收清单：导入旧备份（无图片）恢复后
  内嵌图不丢；听书历史续播打开大书立刻返回
  不误起播；对话章带引号章名听旁白音色；大书
  搜索改词后点旧结果高亮对位、连搜只出后一
  次；朗读中设置页改睡眠定时立即重排；WiFi
  传大 TXT 上传期间 App 可操作、浏览器收结果；
  睡眠定时设短时听最后 30 秒渐弱、按章 1 章
  最后一句渐弱、暂停/继续/手动停不误淡出、
  关淡出开关回突停；长按菜单收藏星标出现、
  再长按取消、单点翻页/菜单即时无延迟、
  笔记页收藏跳/删、导出含收藏标记；书架排序
  最近添加/字数两档在分组/筛选/多选下顺序
  一致、重启保留、旧排序偏好不丢。


### D-55 第十六波：清 D-54 记账 + 倍速档/章节字数（2026-12-20 srv「继续」）

- 双击收藏去掉已在 D-54 更正（单点即时，长按收藏）。
- 记账 4 项全修：①对话音色与旁白同音色且无情感
  风格差异时 dialogueVoiceIsDistinct=false，合成
  设置不换、播放器失效指纹对话面等同关闭，开关
  切换不误清缓存重合成（风格非空时对话清风格，
  确有差异照常失效）；②导入可取消：首页进度浮层
  加取消钮取消外层 Task，当前文件解析完不入架并
  清残目录、后续不再导入、已入架保留（单文件解析
  内无取消点，不假装中断解析）；③备份剥悬空背景
  引用：导出时背景图文件已丢的引用从清单设置
  （全局/每书/预设）剥掉，恢复回主题底色；
  ④听书历史锚点直存段下标：计划层句→段下标
  （韵律段带 paragraphIndex、非韵律按段序，标题
  -1），历史记录 paragraphIndex，续播优先用它、
  旧记录回退摘录匹配，过滤改写句锚点不再停章首。
- 倍速快捷档 0.8/1.0/1.25/1.5/2.0（rate -20/0/
  25/50/100 同一字段）：听书页语速滑杆下与悬浮球
  面板各一排，当前档高亮，滑杆微调后无档高亮。
- 章节字数/预计时长：章标题下小字「本章 N 字 ·
  预计约 M 分钟」，速度按本书已读字数/阅读秒数
  推算（样本 <300 秒或 <2000 字不用，夹 200–800
  字/分），无样本 400 字/分，文案标预计。
- 单测 Wave20 共 6 项，总计 245。未编译，静态
  自查。真机清单：单点翻页即时、长按收藏；同
  音色开关对话多音色朗读不重合成卡顿；多文件
  导入中取消（当前本不入架、已入保留）；删背景
  图文件后导出导入不悬空；过滤改写章听书历史
  续播锚点到段；倍速档两处一键生效；章标题下
  字数/预计分钟合理。

### D-56 外观模式设置实时更新（2026-12-22 srv 截图反馈）

- 根因定案（读现代码，0.9.0 与截图 0.8.0 同）：①说明文案写死
  「跟随系统：…」，选浅色/深色不更新；②preferredColorScheme
  只挂根视图 HomeView，已呈现的设置 sheet 不随根视图变更实时
  切换外观，停在呈现时外观，关掉重开才对。
- 修：AppearanceMode.detailText 按档文案；AppAppearanceModifier
  读 @Published appearanceMode 再挂 preferredColorScheme，全部
  sheet 内容根部套用（设置/TTS/WiFi/分组/目录/搜索/笔记编辑/
  图片放大/音色选择/规则编辑），改选当场切换。Aa 悬浮面板是
  阅读页内 overlay，随根视图外观，面板配色按主题底色明暗，
  不另挂。持久化本就 didSet 落盘，关闭重开保持不变。
- 真机清单：设置页内切跟随/浅色/深色，页面当场变色、说明
  随档更新；从设置进 TTS 页外观一致；关重开保持选择。

### D-57 导入书名回落源文件名（2026-12-22 srv 反馈）

- 根因定案：prepareImportBook 把源文件拷贝改名为
  original.<ext> 后对 dest 解析，解析器无元数据时
  fallbackTitle(url) 取存储文件基名，书名全是
  "original"。fileImporter 本身拿得到文件名（安全作用域
  已持有、进度文案正常显示），丢失点在拷贝改名这一步。
- 影响面逐格式核查：TXT/RTF/CBZ/CBT/CBR/RAR 漫画/
  ZIP 漫画/DJVU 无元数据书名必现；EPUB/FB2/HTML/PDF/
  DOCX/MOBI/AZW3/PRC/UMD/CHM/DOC 有元数据时正常、
  无/空元数据时同现（空 dc:title 等还会出空书名）。
  ZIP/RAR 容器内书与 WiFi 上传同走 prepareImportBook，
  一并受影响（一并修复：容器条目名/WiFi 文件名即源名）。
- 修：BookParser.parse 新增 fallbackTitle 参数透传全部
  解析器，prepareImportBook 传源文件名（去扩展名）；
  元数据优先、空/纯空白元数据标题回落文件名、标题
  统一去首尾空白。章节缓存重解析传现有书名作回落。
  存储文件名仍 original.<ext> 不动（备份/文件引用不变）。
- 已导入的 "original" 书源文件名已丢失、无法自动恢复：
  书架长按新增「改书名」补救（只改显示名）。
- 单测 Wave21 共 10 项（真管线 prepareImportBook：
  TXT/HTML 无题/RTF/FB2 无题/EPUB 空 dc:title/DOCX
  无 core/CBZ/ZIP 内层书回落文件名，HTML 元数据优先，
  normalizedTitle），总计 256。未编译，静态自查。
  真机清单：文件导入中文名 TXT 书架显示文件名；
  EPUB 有元数据仍显示元数据书名；ZIP 合集内层书名；
  WiFi 传 TXT 书名；旧 original 书长按改名。

### D-58 书籍信息编辑（2026-12-22 srv 要求）

- 导入确认步：文件导入解析后不直接入架，进待确认队列逐本
  弹编辑页（书名/作者/封面预览可换图/分组），确认才
  commitPrepared 入架；跳过此本/取消全部 discardPrepared
  清解析残目录不入架，下滑关闭同取消全部；「全部直接
  导入」当前本用已编辑信息、其余按解析结果直接入架，
  批量不卡流程。解析失败汇总在队列处理完后统一提示。
  WiFi 传书浏览器端无确认步，仍解析即入架（importBooksAsync
  包装 prepare+commit，语义不变）。
- 已导入长按「编辑书籍信息」同编辑页：书名/作者/封面
  换图（相册/文件）/恢复默认/分组，保存即时更新书架。
  D-57 长按改书名与旧长按换封面入口合并进编辑页，
  不重复入口（移入分组快捷菜单保留）。
- 作者字段 Book.author 早已有（解析元数据填充），无模型
  变更、旧 JSON 不受影响。书名去空白非空、作者可空、
  分组须存在，编辑页禁用空名保存、store updateBookInfo
  整笔校验兜底。导入封面先校验可读再入架。
- 封面三路（srv 追加）：相册/文件/网络搜索，所有格式含
  TXT 都可设。网络搜索按书名+作者预填关键词（可改），
  Openverse 主源（api.openverse.org 免 key）失败/限流切
  Wikimedia Commons 备源，双源失败报两边原因不假装；
  网格点选下载原图，10MB 上限+魔数判格式校验。开发机
  共享出口 IP 实测被 Openverse 限流，真机直连一般正常，
  限流时文案明示稍后再试。三路选图后统一进裁剪调整：
  固定封面比例框拖动/双指/滑杆缩放，确认按原图坐标
  裁 JPEG，取消保留原封面；已选封面可再「调整裁剪」。
- 单测 Wave22 共 9 项（规范化/应用/空名拒绝/双源解析/
  搜索地址编码/魔数校验/裁剪几何），总计 265。未编译，
  静态自查。真机清单：单本导入改名换封面选分组确认
  入架；多本逐本确认/跳过/全部直接导入/取消全部；
  已导入长按编辑保存书架即时变；空书名保存钮禁用；
  TXT 网络搜封面点选下载、裁剪拖动缩放后封面区域对；
  断网/限流搜图明确报错。


### D-59 封面三按钮串开与搜图换源（2026-12-23 srv 真机实证）

- 三按钮同行为根因：编辑页 photosPicker+fileImporter+
  搜图 sheet+裁剪 sheet 四个呈现修饰叠同一视图，任一
  按钮都先弹相册（首个修饰），关掉后排队的搜图自动
  弹出。全仓扫：photosPicker 修饰符仅此一处；其余
  Home/Reader/Settings/TTS 是 sheet/fileImporter 链式
  叠加，Home 导入与设置、Reader 目录等已真机可用，
  本轮不动。修复：封面四路改单 sheet(item:) 枚举状态
  （photo/file/search/crop），相册/文件改 PHPicker/
  UIDocumentPicker representable 作 sheet 内容，选图后
  onDismiss 接续弹裁剪，取消只关当前不串开。
- 搜图失败双根因：①Openverse 匿名 page_size 上限 20，
  代码发 30 必返 401（「page_size may not exceed 20
  for anonymous requests」），改 20；②Openverse/
  Wikimedia 是 CC 图库，基本没有中文小说封面。换源
  实测（开发机 curl，2026-12-23）：Bing 图片搜索
  《天道方程式》《斗破苍穹》《诡秘之主》均返回真
  封面（m="{...}" JSON 块含 murl/turl/t）；360 图片
  接口可用但每页结果少；百度 acjson 与搜狗接口拒绝
  爬虫（Forbid spider/forbid），DuckDuckGo i.js 403。
  新顺序 Bing→360→Openverse→Wikimedia，逐源失败
  原因汇总报错。Bing/360 为网页接口解析，改版可能
  失效，失败自动切源并如实报。http 原图升级 https
  （ATS 拦明文，实测图床 https 可达），下载带浏览器
  UA。关键词清洗去（校对）/【精校】等括号后缀与
  书名号，变体顺序：清洗词+「小说封面」→清洗词→
  原词重试。
- 单测 Wave23 共 7 项（Bing/360 解析去重与 https
  升级、关键词清洗/变体、page_size=20、地址编码），
  总计 272。未编译，静态自查。真机清单：三按钮各开
  各的、取消不串开、选图后接裁剪；搜《天道方程式》
  出封面网格点选下载；断网报错含各源原因。

### D-60 启动自动阅读（2026-12-23 srv 要求）

- 设置「启动自动阅读」默认开（srv 明确要的功能）、可关，
  在设置页在线听书区，文案说明触发口径；旧 JSON 无字段
  默认开，恢复默认回开。
- 冷启动首页一次性尝试（didAttemptAutoRead 标记）：优先
  最近一条有效听书历史（书在架、章未越界）自动打开阅读
  页从记录句续播（复用 D-52 resumeEntry + D-55 段锚点）；
  无历史取最近在读书（读过未读完）从当前章首句；都没有
  停首页不动作（不借 continueReading 首书兜底误开未读书）。
  目标选择纯逻辑 AutoReadOnLaunchPolicy 可单测。
- 从后台回前台、阅读页返回首页都不重复触发（标记随
  HomeView 身份存活，冷启动才重置）。
- 失败明确提示不卡死：阅读页 isAutoReadLaunch 时合成
  失败（无密钥/引擎未配/网络）弹窗报原因+「打开朗读
  设置」入口，只弹一次；记录章无可朗读文本（图片页）
  同样弹窗说明并停在该章。
- 单测 Wave24 共 6 项（开关关/无记录/最新有效/无效回落/
  在读回落/默认值旧 JSON 恢复默认），总计 278。未编译，
  静态自查。真机清单：冷启动自动进书续播句位；关开关
  冷启动停首页；后台回前台不重开；无密钥冷启动弹窗
  报未填密钥且可进朗读设置；清听书历史后按在读书续。

### D-61 审计 D-56–D-60 + srv 三项更正（2026-12-23）

- 高危修：①commitPrepared 入架后写封面失败、调用方
  discard 删已入架书目录——改封面先写盘再入架，
  discardPrepared 防御已入架不删；②搜图下载 10MB 上限
  在全量载入后才查——改流式累积超限断开，搜索页
  5MB 上限；③搜图点选 onPick 后再 dismiss 误关编辑页
  ——去掉二次 dismiss，搜/下载任务离页取消。
- 中危修：Openverse/Commons http 图升级 https（缩略图
  ATS 拦）；搜图变体循环查取消；导入确认队列被杀进程
  残目录启动清孤儿（只删 UUID 命名不在架目录）；
  自动开书标记改静态（视图重建不重复触发）且用户已
  打开弹窗时不抢导航。记账：Home/Reader 多 sheet 链式
  叠加真机已可用未动；搜图三变体×四源顺序最坏耗时长
  靠取消兜底。
- srv 更正一：冷启动只自动打开上次听/读的书定位到
  上次位置，不自动朗读；待播句位留给悬浮球/底部朗读
  钮，手动翻章作废。开关改名「启动自动打开上次的书」。
- srv 更正二：悬浮球朗读过一次后阅读页内永久显示
  （听书历史有本书即算，跨会话；停止后不消失），展开
  面板加关闭钮——关闭只对本次阅读有效、不单独持久化，
  下次开始朗读自动再出现。闲置点球从待播句/章首朗读。
- srv 更正三：缓存进度条并入顶栏下方占位，正文
  safeAreaInset 同高内缩，菜单显隐都不压顶栏书名/
  按钮与正文（旧版悬浮 z5 压顶栏，截图实证）。
- 单测 Wave25 共 3 项，总计 281。未编译，静态自查。
  真机清单：冷启动开书定位不发声、点球从句位播；
  停止后球仍在、关闭后本次不再现、再朗读再现；
  缓存条不压顶栏/正文；封面写失败不丢书；搜图点选
  进裁剪不关编辑页。

### D-62 自有听书配置格式 + 爱阅记兼容（2026-12-23）

srv 定口径：「我们按自己的配置，表达，但兼容爱阅记的」。
不写死任何一份配置的域名/音色/参数，通用支持带
voiceList/@json: 占位的爱阅记配置。

**自有格式规范**（内部存储 NRSConfigs.json 与导出统一此
格式，导出 JSON 可再导入）：

```json
{"format":"NovelReaderTTS","version":1,"id":"…","name":"…",
 "group":"分组（可空）","loginUrl":"…（可空）",
 "headers":{"…":"…"},
 "voices":[{"name":"音色标识","display":"展示名"}],
 "steps":[{"method":"GET|POST","url":"…",
   "params":{"text":"{{text}}","voiceName":"{{voice}}"},
   "headers":{},"response":{"playData":"ResponseData"},
   "processType":1,"useCookies":true}],
 "source":"导入来源（可空）"}
```

占位：`{{text}}` 过滤后句文本、`{{voice}}` 该配置选定
音色、`{{rate}}/{{pitch}}/{{volume}}` App 语速/音调/音量
（带符号百分比 +10%/-5%/+0%，与 Azure SSML prosody 同
口径）。response 规则同 D-43（ResponseData/JSON 路径）。

**兼容映射表**（导入自动转换进自有模型）：

| 爱阅记 JxdAdvCustomTTS | 自有格式 |
|---|---|
| _TTSConfigID / _TTSName | id / name |
| ttsConfigGroup | group |
| voiceList[{name,display}] | voices |
| ttsHandles[] | steps[] |
| forGetMethod 1/0 | method GET/POST |
| params 文本 "%@" | "{{text}}"（导出时转） |
| "@json:voiceName" | "{{voice}}" |
| "@json:rate/pitch/volume" | "{{rate}}/{{pitch}}/{{volume}}" |
| parser | response |
| httpConfigs.headers/useCookies | headers/useCookies |
| loginUrl | loginUrl |

**通用占位口径**：执行时两种占位语法都认（转换前残留
%@/@json: 与自有 {{}} 等价）；params 中 rate/pitch/
volume/voiceName 为空串时按爱阅记语义用 App 设置填充、
不省略参数，其余空串原样发送；固定非空值不被 App 设置
覆盖；未知 @json: 占位清掉不发字面量。音色选择按配置
ID 持久化（TTSSettings.nrsVoiceByConfigID），默认
voiceList 第一个，听书页导入引擎下选音色。新增音量设置
（-50…100%，Azure SSML volume + 导入占位共用，恢复默认
含此项）。缓存指纹只带本配置实际吃到的 App 设置
（appSettingKeysUsed），改无关滑杆不误清缓存。粘贴配置
JSON 导入入口与文件导入同管线；导出当前配置为自有格式
JSON（文案明示含凭据勿外发）。旧版落盘配置（handles/
voiceList 键）解码兼容不丢；备份脱敏清音色选择。
单测 Wave26 共 6 项（脱敏样本），总计 287。未编译，
静态自查。真机清单：粘贴该配置导入→选音色→试听；
语速/音量滑杆对该配置生效；导出再导入配置一致。


### D-63 配置 UI 编辑器 + 导入链接 + tts.yfi.moe 格式兼容（2026-12-23）

srv 要求「支持 ui 配置，也支持手动粘贴」并给出
https://tts.yfi.moe（TTS Importer）。站点公开源码
（github yy4382/tts-importer）实测其生成格式：

- Read Aloud 爱阅记：JxdAdvCustomTTS JSON（即 srv 发的
  样本形态，D-62 已支持）。
- Azure 爱阅记：JxdAdvCustomTTS，params.text 为数组
  ["@dyn:正则规则", SSML 模板]，httpConfigs.
  customFormatParams=params[text] 表示整段作原始请求体；
  SSML 内 %@voiceName&/%@content& 占位，headers 带
  Content-Type application/ssml+xml 与订阅密钥。
- 阅读（legado）Read Aloud：{name,url,id} 或数组，GET
  query 含 {{encodeURIComponent(speakText)}}（或
  String(speakText).replace… 兼容式）与 {{speakSpeed/10}}。
- 阅读 Azure：{name,url,id,header(JSON 字符串)}，url 为
  合成地址后跟 ,{"method":"POST","body":SSML,"headers":{…}}，
  body 含 {{speakText}} 与 {{speakSpeed/10}}。
- 一键导入链接：iReadNote://import/itts=<https 配置地址>
  （地址为 tts.yfi.moe/api/ifreetime?…，GET 返回爱阅记
  JSON）；legado://import/httpTTS?src=<url 编码配置地址>
  （/api/legado?… 返回阅读 JSON）。RA 侧无一键链接，
  只有复制 JSON/下载文件。

兼容实现：NRSHandle 新增 bodyTemplate（原始请求体模板，
自有格式 steps[].body）；爱阅记数组 params 取末项模板
（@dyn 规则无法执行不假装，文本 XML 转义）；阅读格式
自动识别转换（GET query 拆 params、模板转 {{text}}/
{{rate}}——语速口径近似已注明；POST 后缀拆 method/body/
headers，{{speakSpeed/10}} 执行时按 App 语速百分比换算
倍率）。导入链接：听书页「从导入链接添加」+ 粘贴入口
识别链接，解析 iReadNote/legado/配置直链后抓取（20 秒
超时、2MB 上限、HTTP 状态校验）走同一导入管线。

UI 编辑器（NRSConfigEditorView）：听书页「新建配置
（UI）」、已有配置左滑「编辑」；表单编辑名称/分组、
音色列表增删改、请求步增删（method/URL/params 键值
增删/headers 键值/playData/原始体模板），占位符
{{text}}/{{voice}}/{{rate}}/{{pitch}}/{{volume}} 快捷
插入；保存校验（名称非空、至少一步、URL http/https
合法、params 重复键、缺文本占位、playData 非空、音色
重名）逐条提示；试听验证用草稿直接合成不保存。编辑
保留 loginUrl/顶层 headers/processType/useCookies/来源
与非 playData parser 字段；params 数字/布尔按字符串
编辑。手动粘贴 JSON 入口保留并列。单测 Wave27 共 6
项，总计 293。未编译，静态自查。真机清单：新建配置
填 RA 地址+占位保存→点选试听；编辑已有配置改名/加
音色保存不丢；粘贴 tts.yfi.moe 一键导入链接导入；
粘贴阅读格式 JSON 导入试听；校验提示逐条对。


## 待 srv 定

1. 产品名（暂定「书房」）与 bundle ID（暂定 `com.novelreader.app`）。
2. GitHub 仓库账号与仓库名（本地源码已就绪，建仓/推送等指令）。
3. CI 出包路线（GitHub Actions 无签名先行；签名 IPA 用哪条额度线）。
4. Azure 区域与音色默认值是否按原型（eastasia / 晓晓）。

### D-64 审计 D-62/D-63 修复（2026-12-23）

高危已修：
- 缓存指纹漏扫 bodyTemplate：SSML 里的音色/语速占位不进
  appSettingKeysUsed，换音色/语速串旧音。现扫 body 与
  speakSpeed token。
- 占位多遍替换：正文含 {{voice}}/@json:rate/{字段}
  字面量被二次替换；整值 "rate"/{rate} 固定值被当字段
  引用。改单遍正则替换，插入文本不重扫，App 键名不当
  parser 字段引用。阅读 {{speakSpeed/10}} 不再转
  {{rate}}（倍率会被发成带符号百分比），保留 token
  执行时换算。
- 导入链接 SSRF/资源：旧抓取带 shared cookie、全量下载
  后才查 2MB、可抓局域网。改无 cookie 会话、字面
  私网/loopback/link-local/*.local 主机拦截、重定向
  逐跳校验、流式超 2MB 断开、20 秒超时。自托管局域网
  配置链接因此不可用，改粘贴 JSON。公网域名 DNS
  rebinding 到内网无解析钉扎无法根除，记账。
- 音频链接异主机带配置凭据头外泄：仅同主机带 headers。
- 编辑器 headers 重复键 build 崩溃：校验拦截 + build
  安全合并。extraParser 按下标对齐删步串位：改随步携带。
- 试听静默打断正在朗读的整章（stop+清续章/睡眠回调）：
  先弹确认；试听失败原因回显编辑页。

中危已修：params 数组非请求体静默吞/多数组覆盖→明确
报错（只认 customFormatParams 指向或 text）；顶层
httpConfigs.useCookies 丢弃→作各步缺省；阅读 header
字典形态/id 字符串/contentType 丢弃→保留（contentType
落 Accept）；自有格式手写省略字段解码失败→给缺省，
version>1 明确报错；混合数组按首项误判→逐项解析，
同文件同 ID 重复报错，同 ID 覆盖已有配置导入提示明示；
编辑器 URL 含占位误判不合法、GET+body/params+body
静默不发送→校验拦截；新建草稿试听/保存 ID 不一致→
稳定 generatedID。

记账未修：legado concurrentRate 无模型字段丢弃；配置
响应体（音频）无大小上限（D-43 既有）；编辑器 params
数字/布尔按字符串编辑（POST JSON 类型变化，D-63 已
注明）；未知顶层字段导入后不保留（自有格式只表达
已知字段）。单测 Wave28 共 7 项，总计 300。未编译，
静态自查。真机清单：SSML 配置换音色不串音；正文含
占位字面量朗读原文；局域网导入链接被拒、公网链接
正常；编辑器重复 headers 提示；朗读中试听先确认。

### D-65 录屏帧阅读页四问题（2026-12-23）

srv 录屏帧实证，逐项根因与修法：
- 翻页新旧页文字透叠乱码：正文层透明（ScrollView 无底），
  覆盖滑动新页滑入时旧页文字透出。改单页层不透明主题底+
  背景图+正文一体 clipped，新页整层盖旧页。淡入改先淡出
  旧页再淡入（交叉淡入同样叠字）；仿真卷曲去掉 0.92
  半透明。缓存条底改不透明。
- 顶栏压状态栏/灵动岛：ignoresSafeArea 背景作 ZStack
  子层把整栈撑满全屏，顶栏/页眉被顶进状态栏区。背景改
  .background 修饰，各层回安全区内；正文首行靠页眉常驻
  占位不再被压。
- 页脚与正文叠字、进度久 0% 跳 1%：页眉页脚原纯 overlay
  无占位；改开启即常驻 26pt 占位（与菜单显隐无关）。
  进度改章+章内段合成（ReaderProgress），百分比一位小数
  （>=10% 取整），千章书前段不再假 0%。
- 点按菜单闪烁重排：菜单显隐改 safeAreaInset 高度挤压
  正文视口。菜单改纯 overlay 浮层（不透明栏底），显隐
  只淡入淡出，正文布局纹丝不动；代价是菜单显示时遮住
  首末几行（关菜单即全见，阅读主流做法）。
单测 Wave29 共 2 项，总计 302。未编译，静态自查。真机
清单：覆盖/淡入/卷曲翻页无叠字；顶栏在灵动岛下方；
页脚不压正文、进度平滑；点按菜单正文不位移。

### D-66 章末导航行与页脚双百分比（2026-12-23）

srv 截图实证两处：
- 章末正文下方浮「上一章/下一章」文字按钮，与底栏重复
  且位置突兀：去掉正文内这行（chapterNavButtons 定义与
  调用一并删），换章走底栏/滑动/点按，不做卡片式二选一
  （多一层与底栏功能重复的入口）。
- 页脚右下双「0% 0%」：非 D-65 常驻占位引入，根因是
  默认组合 footerContent=.progress 与 progressStyle=.percent
  同时渲染同一百分比（D-65 占位只是让它常驻可见）。
  FooterProgressDedup 去重：内容=进度且样式含百分比
  （百分比/百分比+进度条）只留样式那一个；样式为进度条/
  圆环与百分比文本互补保留两者；样式不显示靠内容文本。
  Aa 页脚区在去重组合下加说明文案。已存设置同组合一并
  去重，不改用户存储值。
单测 Wave30 共 2 项，总计 304。未编译，静态自查。真机
清单：章末正文下方无上一章/下一章行、底栏换章正常；
页脚只剩一个百分比；Aa 改页脚内容为章名后章名+百分比
并排正常。

### D-67 审计 D-65/D-66 阅读布局（2026-12-23）

高危已修：
- 悬浮球 z6 在 Aa 面板 z4 之上，Aa 打开时球+展开面板
  盖住面板右下控件并截点击。改 Aa 打开时球让位隐藏、
  展开态收起，关面板球按常显规则回来。
- 横屏高约 350pt，悬浮球展开面板（约 200）+球 52+
  默认底距 110 顶出屏幕上沿，关闭钮不可达。
  ReaderLayoutPolicy.ballBottomPadding 展开时按屏高
  收底距（竖屏不变）。
- 旋转后悬浮球旧偏移出屏无从拖回（竖屏拖顶部转
  横屏、横屏贴左边转竖屏）。viewWidth/viewHeight
  变化时 clampedBallOffset 重新夹取，拖拽落点同策略。
- 菜单隐藏+朗读中，缓存条贴顶覆盖照常显示的页眉
  文字。改菜单隐藏时缓存条下移页眉占位高。
- 图片页缺滑动换章手势（只挂文本页），滑动模式下
  图片章无法换章；图片页 viewWidth 只 onAppear，
  旋转后点按区按旧宽。两处与文本页对齐。
中危记账未修：点按三区全设非「显隐菜单」时菜单栏
无关闭路径（用户自设动作，强改违背自定义口径，
待 srv 定是否保底一区）；亮度遮罩压菜单栏不压
悬浮球（球 z6 在遮罩 z3 之上）明暗不一致；
页眉+页脚内容同设进度时上下双百分比（各自独立
设置，非 D-66 同行重复）；菜单 overlay 遮首末行
为 D-65 已述代价。
单测 Wave31 共 2 项，总计 306。未编译，静态自查。
真机清单：Aa 打开无球遮挡、关后球回来；横屏展开
悬浮球面板完整可见可关闭；旋转后球在屏内；
菜单隐藏朗读中缓存条不压页眉；图片章滑动换章、
横屏点按区正确。

### D-68 真仿真卷页（2026-12-23）

srv 录屏为参考 App 真仿真（页角跟手卷曲、背面透字），
旧 rotation3D 近似达不到且整页重绘+阴影不流畅。开源
对照：主流真仿真均为 UIPageViewController .pageCurl
（DZMeBookRead 双面背景页、omnibus PageCurlHost 快照页
+背面透字 0.14、legado-ios/novelia），参考机制独立
实现不抄代码（GPL 注意）。
实现：仿真模式（非滚动、非图片章）改 pageCurl 双面页
承载分页内容，isDoubleSided，背面为同页镜像 0.14 透明
透字页；左右滑动/点按边缘系统翻页跟手卷角，中央点按
显隐菜单。分页按屏高与当前排版测高切页（标题/段落/
内嵌图，长段按整页字数保守切块宁留白不裁字），当前章
±相邻章预分页卷过章界无缝，排版/尺寸/窗口变化重分页
锚回原段。衔接：翻页回调同步 chapterIndex/anchor，
进度/统计/书签口径不变；朗读高亮段不在当前页时锚点
跟随跳页，高亮靠刷新当前±1 页 rootView 不重建控制器；
悬浮球/菜单/Aa 仍 SwiftUI overlay 在卷页之上，Aa 内
点按翻页改按页步进。取舍：卷页下选词、自动滚动步进
不生效（切回覆盖/滚动恢复）；测高估算与真排版有差时
页底留白或极端溢出裁切，真机清单核；图片章仍原渲染
（rotation3D 回退已去高成本阴影）。覆盖/淡入同查：
动画期 drawingGroup 整页栅格化，只动 transform/
opacity 不逐帧重绘整章。
单测 Wave32 共 4 项（分页装箱/超页独占/长段切分/页
定位），总计 310。未编译，静态自查。
真机清单：仿真模式连翻十页跟手卷角流畅、背面透字；
卷过章界进下一章、回卷上一章；朗读高亮跨页跟随；
中央点按菜单、悬浮球/Aa 不被卷页吞点击；改字号/
横屏重分页锚点不丢；长段页不裁字。

### D-69 审计 D-68 卷页闭环（2026-12-23）

审计分页/锚点/高亮/手势/内存，高危与中危逐项修：
锚点身份段+切块（长段切块带 chunkIndex、翻页回调记页
首项身份、卷过章界 pending 消费，标题独占页锚段 -1
不被段 0 吸走）；朗读跟随已在页（含同段后续切块页）
不跳、动画期外部目标动画毕补跳不被落点回调覆盖；
宽高 body 层量测（卷页旋转不按旧宽测高）；背面透字
不刷 rootView（主题进 version 清缓存不旧色）。
分页按章缓存：排版签名（尺寸/字号/字体/间距/边距/
缩进/字距/简繁/页眉页脚）变化整表失效，跨章界只测
高新进窗口一章，缓存只留窗口三章；主题不进签名不
重测高。标题测高与 .title3.bold() 同字体 boundingRect
（长标题多行不低估）；图片测高按像素宽高比（预热图
或 ImageIO 只读尺寸、EXIF 5–8 互换），显示端同上限
（页高一半）限高；测高与渲染同口径（对齐/字距，后续
切块不缩进）；装箱安全边距 max(12, 0.6 行高) 防测高
与真排版差裁末行，宁留白。图片缓存：窗口±1 章内嵌
图限尺寸 1200 预热进 preloadedImages 有界，渲染未预热
回退限尺寸解码不再同步全解码。
单测 Wave33 共 5 项（切块/标题锚点、pageContains、
安全边距、图片测高），总计 315。未编译，静态自查。
真机清单：长段切块页改主题/字号不回跳首块页；标题
独占页回卷定位；长标题/高图页不裁切；连卷跨三章
无卡顿（只测一章）；内嵌图章朗读高亮刷新不卡。

### D-70 首页重排书架优先（2026-12-23）

srv 截图：统计四卡+目标卡+两行筛选+工具行把书架挤到
屏外。重排功能不减：统计四数并入目标卡一行小字
（藏书/在读/时长/已读字数），目标环 52→42；格式与
分组筛选合并一行横滑（分隔线相隔，管理分组在行尾）；
工具行紧凑（布局段宽 92、字号 footnote）；继续阅读卡
紧凑（封面 42×58）；最近听书移书架之后改紧凑横滑卡
（228 宽、封面 30×42、删说明文案、长按删/清除保留）；
区块间距 18→12、页边距 18→16、chip 与搜索框收紧。
估算书架顶位置：搜索~36+继续~78+目标统计~62+筛选~28
+工具~32+间距 60 ≈ 296pt（无继续阅读时 ~206），
一屏见书。浅深色沿用 D-41 双色（底/卡/chip 选中
前景黑白按外观），本次未改色值。未编译，静态自查
括号配平、旧区块引用清零。真机清单：浅/深色各看
一屏见书架首行、筛选横滑两类都可点、目标卡统计
一行不截断、最近听书横滑点按续播长按删除。

### D-71 阅读设置悬浮窗改版（2026-12-23）

srv 截图参考布局配置 + 要求：类似风格、顶部切换分区
不一页长划、每改动实时变化、保存生效。Aa 悬浮窗改
顶部五标签（常规/大标题/正文/页面/小部件）一区一屏，
底部取消/导出/保存。草稿模型 ReaderSettingsDraft：
ReaderView 持有草稿并注入渲染，改动只改草稿实时预览
正文（含卷页重分页），保存才写 store 持久化，取消/X/
拖拽/点外关闭丢弃草稿恢复原样；本书独立开关同为草稿
口径（保存时先定开关再写，关独立草稿切回全局不串写）。
背景图草稿期新图记账：保存删被替换旧图、取消删新图；
预设存删/字体导入删除为独立资产操作即时生效（明示）。
已有设置映射不丢：常规（名称 layoutName/字体/状态栏
常显/预设/主题颜色/背景图）、大标题（首页显示标题/
标题对齐/上边距/正文距/段间距，真接文本与卷页标题
渲染及测高）、正文（字号/加粗量 boldAmount 描边加粗
导入字体亦生效/字间距/行间距/段间距/缩进滑杆带数值
+字重/对齐/边距）、页面（排版方式单页双页/横屏自动
双页/双页线+页间距线宽线高深浅，双页真两栏：文本按
字数对半分栏、卷页容量按两栏测高分栏，左栏先读；
+翻页/点按/自动阅读）、小部件（小标题开关/字号/六
方位位置/水平垂直偏移/标题内容口径含「首页不显示，
其它章节名」，独立 overlay 不截点击；+页眉页脚原设置）。
状态栏常显关时菜单隐藏后状态栏隐藏。导出为草稿 JSON
分享。顺带修 D-68 curlKey 引不存在的 settings.fontName
（未编译批次遗留，改 font.rawValue）。
单测 Wave34（与 D-72 合计 9 项），总计 324。未编译，
静态自查括号配平。真机清单：五标签切换一区一屏；
拖滑杆正文实时变、取消恢复、保存重进仍在；横屏自动
双页两栏+双页线参数生效；大标题对齐/间距；小标题
位置偏移与首页不显示；状态栏常显开关。

### D-72 正文替换/多音字读音/词典（2026-12-23）

srv 追加：长按选字支持替换（全文替换）、校正多音字
合成、词典。选字真选区：开长按选词时段落改 UITextView
（SelectableParagraphView），系统编辑菜单加替换/读音/
词典/写笔记/收藏，选中文本直达；关选词/卷页走段落
长按菜单同入口（词在弹窗填写）。正文替换规则
TextReplacementRule（原文→替换，作用域本书/全文所有
书，启停/删除管理页，持久化 settings.json，删书清
本书规则）：display() 简繁后应用，阅读/卷页同口径；
朗读句计划对替换后章节构造（指纹吃替换文本，预加载
同路），与关键词过滤（只朗读合成前）明确区分。
多音字 PronunciationRule（字/词+拼音带声调+同音字
可选，作用域同上）：Azure SSML phoneme alphabet=sapi
ph=拼音注音（拼音白名单校验防注入，非法不注入）；
导入引擎无注音能力，有同音字换同音字、否则拼音文本
合成（弹窗明示可能逐字母读）；显示文本不变；命中句
读音进音频缓存键，朗读中改规则失效缓存后续句生效。
词典用系统 UIReferenceLibraryViewController，先查
dictionaryHasDefinition，无词条明确弹窗不假装。
取舍：搜索高亮按原文词匹配，替换后文本可能不高亮
命中词（段落跳转仍准）；朗读中改替换规则需重播才
换句计划（显示即时变）。
真机清单：选字替换本书/全文两书验证、取消规则恢复；
多音字 Azure 试听发音、导入引擎同音字；词典有/无
词条；规则管理启停删除；删书后本书规则清、全文保留。

### D-73 内容过滤器：按段跳过合成（2026-12-23）

srv 追加：内容过滤器长按选中过滤；正则按段跳过合成
（如章末最后一段作者有话要说），匹配方法为段前字句
+段后字句，符合整段跳过合成。ParagraphSkipRule
（段前/段后字句、正则开关、作用域本书/全文、启停、
阅读隐藏开关，持久化 settings.json，删书清本书规则）：
段前锚段落开头、段后锚段落结尾（首尾空白先裁），
可单填或同填（同填须都符合）；正则仍锚首尾、. 可跨
段内换行、坏正则无效永不命中且编辑器红字提示。
入口：长按选字菜单「过滤」选中文本预填段前字句；
段落长按「按段过滤…」段首 20 字预填。编辑器带本章
试匹配预览（命中段数/总段数，实时随输入变）；管理页
（替换/读音/过滤规则）启停/删除/点按编辑（先关管理
页再开编辑防双 sheet 串开）。
判定口径：阅读页按显示文本（简繁+替换后）算命中段
集合，阅读淡化+「跳过朗读」标记（隐藏开关开则零高
锚点隐藏、卷页分页剔除）与朗读句计划消费同一集合，
显示/朗读不打架；句计划韵律路置空段（段下标锚点不
移位）、非韵律路整段跳过，跳过集合进计划指纹（预
加载不误消费），规则增删改/启停清预加载与卷页缓存
（顺带卷页排版签名补正文替换指纹）。三者区分文案：
关键词过滤=句内删/换/跳句，正文替换=改显示文本，
按段过滤=整段不读不改文本。
单测 Wave35 5 项，总计 329。未编译（本地无工具链），
静态自查括号配平。真机清单：选字过滤预填保存后该
段朗读跳过、阅读淡化标记；段前+段后同填与正则各
验一例；试匹配命中数对；隐藏开关开段消失关恢复；
管理页启停/编辑/删除即时生效；全文规则另一本书
同样跳过。

### D-74 悬浮球交互：点按朗读/长按展开+收藏音色+定时关闭（2026-12-23）

srv 定：「语音悬浮点击就开始朗读，长按展开。展开这里
可以选择收藏音色支持定时关闭朗读」。

- 点球=开始/暂停（未朗读从待播句、暂停中继续、朗读中
  暂停，与面板朗读钮共用 toggleBallPlayback）；长按
  0.45s 展开/收起面板；拖拽 simultaneous 最小距离 8pt
  保留贴边，三手势不冲突。
- 收藏音色 FavoriteVoice（engine+configID+voiceName+
  display）存 TTSSettings.favoriteVoices，旧 JSON 取空、
  恢复默认保留。听书页 Azure 音色列表（旁白）与导入
  配置音色列表星标收藏/取消；面板横滑收藏项点选即时
  切换（切引擎+音色，updateSettings 指纹失效旧缓存，
  朗读中后续句新音色），当前项高亮；收藏的导入配置
  已删除时点选明确提示不静默失败。
- 面板定时关闭：分钟 15/30/45/60、章数 1/2/3/5 快捷
  档，与听书页同一 sleepMinutes/sleepChapters 设置，
  任一先到先停；显示剩余（播放器发布 sleepDeadline，
  TimelineView 20s 刷新；章数显示剩余章），取消清两路。
  分钟档朗读中 updateSettings 立即重排，未朗读下次
  开始计时；章数档经 onChange 以当前章重新计数。
- 面板变高（约 340）改 ScrollView 封顶
  max(220, 屏高-170)，ballPanelHeight 估算同步 340，
  横屏展开不顶出屏、关闭钮可达。

验证：Wave36 单测 5 项（收藏去重/应用两引擎/Codable
与旧 JSON/剩余文案/面板底距），总计 334。Swift 未编译
（本地无工具链），静态自查括号配平。
真机清单：点球开始/暂停、长按展开、拖拽贴边互不误触；
听书页星标收藏 Azure 与导入音色，面板横滑切换朗读中
后续句变声；定时分钟档显示剩余倒数、到时停，章数档
播完停，取消后不停；横屏展开面板可滚动关闭可达。

## D-75 卷页崩溃修复（0.10.1 (8)）

0.10.0(7) 真机崩溃：provided (2) doesn't match required (1)
for spineLocationMin。定案对照 omnibus PageCurl
（CurlLayout.shown/turn）：单页双面 spine .min 时，非动画
setViewControllers 只传正面 1 个 VC，背面由数据源供；
只有动画 turn 才传 [front, back]。原 sync/pending 两处
animated:false 传 [front, back] 必崩（进仿真模式即崩）。
修：两处只传 [front]，isDoubleSided 保留、数据源供背面
不变，透字效果不变。同类扫：全仓 setViewControllers
仅此两处。Wave37 单测 2 项，总计 336。
真机清单：仿真模式打开不崩、左右卷页背面透字、跨章卷、
朗读跟随跳页不崩。

## D-76 黄底红禁止符号占位图修复 + 悬浮面板/设置密度（0.10.2 (9)）

0.10.1(8) 真机：阅读正文整屏黄色底+巨大红色禁止符号，
无正文（顶栏/缓存条/底栏正常，朗读正常）。定案：这不是
应用元素，是系统占位图——SwiftUI drawingGroup/
ImageRenderer 栅格化画不了 UIKit 承载视图，在其位置画
黄方块+红禁止符号。pageLayer 挂了
.drawingGroup(opaque: isPageAnimating)（D-68 覆盖/淡入
性能优化），opaque:false 照样栅格化；正文层含卷页
UIPageViewController（UIViewControllerRepresentable）、
选字 UITextView、ScrollView，整层被一张占位图替代
（截图像素 #FFCC00/#FF383B 系统黄/红，单符号居中
整屏，与整层单占位一致；全仓无 nosign/黄底红圈元素）。
修：移除 drawingGroup，覆盖/淡入靠图层 transform/
opacity 合成。同类扫：全仓 drawingGroup 仅此一处，
ImageRenderer 无（UIGraphicsImageRenderer 画位图无关）。

并入 srv 追加三项：
- 悬浮面板展开后点外部自动收起：透明捕获层垫球/面板
  之下盖正文与菜单栏，首点只收起不误触翻页/菜单，
  面板内控件照常可点，拖球不受影响。
- 面板紧凑：原 ScrollView frame(maxHeight:340) 贪满
  上限恒 340 高大片空白；改内容实测高
  （ReaderLayoutPolicy.ballPanelHeight 纯逻辑封顶，
  横屏超上限才滚动），间距 10→6、内边距 12→10、
  按钮行距 18→14。
- 设置密度：denseSettingsForm 行高 34→30、行内边距
  上下 4→2、Section 间距 compact→8、顶部边距 6→4；
  Aa/TTS/设置/规则/音色共用，不删设置。

验证：Wave38 单测 3 项（面板高随内容/横屏封顶/未测
用封顶），总计 339。
真机清单：仿真卷页正文正常显示卷动背面透字；覆盖/
淡入翻页正文正常；选字长按菜单正常；悬浮面板展开
点外部收起、面板高度贴内容无大空白；设置页同屏
可见项变多。

## D-77 卷页页底空白 + Aa 面板拖拽残影（0.10.3 (10)，本地未推送）

0.10.2 真机截图：仿真卷页正文只占上部、下半大片空白。
定案：测高与渲染同字体同口径、页高公式无误；根因整段
装箱——下一段高于本页剩余高就整段挪下页，且只有超整页
的长段才按字数切块，页底空白可达近半页。修：跨页拆段
填满，段落按剩余高二分找最长可装前缀填本页、余下续
下页（续块不缩进、不加段距，段距逐项 spacingBefore 与
测高同口径，标题后首段不叠段距）；剩余不足两行整段下
页不拆孤行；图片/标题整项入页不变。页底空白至多一行
（加 D-69 安全边距）。同类扫：非卷页为 ScrollView 整章
滚动无此问题；双页容量 2 倍高同走拆段。

录屏追加：Aa 悬浮窗拖拽/滑动时面板重叠残影、内容错位。
定案：拖拽逐帧改 frame 高 + 松手 spring 钳制，Form 行
布局追赶动画帧高而压叠。修：拖拽改高与松手钳制均
withTransaction 禁动画逐帧直达，面板本体
.animation(nil, value: 高度)；开合 spring 不受影响。
面板高钳制抽 ReaderLayoutPolicy.aaPanelHeight。

验证：Wave39 单测 3 项（前缀二分/拆段填满/Aa 高钳制），
总计 342。Swift 未编译（本地无工具链），静态自查。
srv 改令「我说出包再出」：只本地提交，不推送不构建。
真机清单（出包后）：卷页每页正文填到近页底、跨页段续
排无段距无缩进、章标题页不满不异常；Aa 面板上下拖拽
行不重叠不残影、松手不跳、拖低收起照常。

## D-78 听书朗读设置页重设计（本地未推送）

参考爱阅记听书页（srv 截图）：管理/基本/高级分组。
管理四入口行推子页，右侧显当前值/条数：听书配置管理
（在线语音库列表按 group 分组 chips 筛选：全部+各组+
未分组，空白组名归未分组；点选引擎/左滑编辑/右滑
删除/四路导入不变）、符号停顿配置（自然听书韵律+
六档停顿）、关键词过滤（四动作组+过滤测试）、
替换/读音/过滤规则（三类规则启停/删除，新增与编辑
试匹配仍在阅读页长按）。基本：当前引擎名、Azure
密钥/区域/音色/语速倍速档/音调/音量/情感风格或
导入引擎音色列表/语速音调音量/导出/试听、后台播放
开关（设置页原开关保留同字段）、跨章连续/睡眠定时/
按章睡眠/淡出/朗读本章。高级：对话多音色、缓存
（提前缓存/保留/容量/清除）、SSML 预览、恢复默认。
现有设置全部映射不删功能；子页共用 denseSettingsForm；
呈现修饰符仍挂根表单，子页按钮触发 sheet/导入照常。

验证：Wave40 单测 2 项（分组顺序/未分组垫底/筛选），
总计 344。Swift 未编译（本地无工具链），静态自查
括号配平、无残留引用。srv「我说出包再出」：本地
提交不推送不出包。
真机清单（出包后）：管理四入口各进子页值/条数对；
配置分组 chips 筛选列表、点选引擎回基本页音色行
随引擎变；停顿/过滤子页改动生效；规则子页启停
删除即时；基本后台开关与设置页同步；高级三区齐。

## D-79 听书功能补全（本地未推送）

srv「全补」后更正：在线语音库登录不做（无入口无
订阅）。其余参考图逐项真实现，不做假开关：
独占音频（开不混音/关 mixWithOthers，朗读中切换
立即重配 session）；全屏听书界面（大字当前句+
上下句+进度+上下句/播放暂停/停止，阅读页顶栏
耳机钮手动进、「听书时进入全屏」手动起播自动进、
自动续章不重复弹、关闭不停止）+进入直接播放；
全屏常亮三档（与系统一致不干预/常亮/不常亮，
退出恢复自动锁屏）；系统控制界面显示三档
（书名+章名/章名+书名/当前句，朗读中改立即刷新
Now Playing）；仅 WiFi 在线合成（NWPathMonitor
判 WiFi，缓存命中先行可播，未缓存非 WiFi 暂停
合成明确报错，离线不受影响）；自动过滤全角符号
（合成前，全角字母数字转半角、装饰/运算符号删、
中文标点保留，句计划指纹含开关）；翻页自动从
当前页播放（朗读中用户翻页防抖 0.4 秒/翻章从
新页首段首句重播，朗读跟随与自动续章抑制不
触发）；后台动作三档（不操作跟随后台播放开关/
暂停/继续）；离线语音驱动（TTSEngine.offline，
AVSpeechSynthesizer 逐句直读共用句计划/过滤/
停顿间隙/跳句/暂停/高亮/历史，系统音色列表
中文优先点选+星标收藏+试听，语速音调音量映射，
多音字同音字/拼音口径，睡眠淡出对系统合成器
不生效已注明，缓存进度清零不误报）。
新设置字段旧 JSON 容错默认，恢复默认回默认、
离线音色选择保留。

验证：Wave41 单测 10 项（默认/旧 JSON/往返、
常亮/锁屏组装/后台/WiFi/离线映射/全角过滤/
句计划门控/离线收藏），总计 354。Swift 未编译
（本地无工具链），静态自查括号配平、engine
switch 全穷举。本地提交不推送不出包。
真机清单（出包后）：独占开关与其它音频混音
对比；顶栏耳机进全屏大字句跟随、控制可用、
常亮三档、进入直接播放；锁屏三档显示；蜂窝
开仅 WiFi 未缓存句明确提示、已缓存可播、切
WiFi 重试；全角符号句不读符号；朗读中翻页/
翻章从新页重播、自动跟随不重播；后台三档；
离线引擎断网朗读/暂停/跳句/换音色/收藏切换。

## D-78 Aa/悬浮面板残影根治（2026-12-23）
0.10.3 真机：Aa 拖拽仍残影、听书悬浮展开窗也残影。
D-77 只禁动画未去合成源。两面板共同形态：半透明底
（0.97/0.95/球 0.92）+ 大半径 shadow（18/12/8）+
frame 高逐帧变化（Aa 拖拽改高；悬浮窗 spring 展开
逐帧改高 + GeometryReader 测高回写反馈环）。半透明
与阴影在逐帧 resize 时离屏合成拖尾即残影。
修（同系统 sheet 不透明无自绘阴影口径）：两面板与
球底色改不透明、shadow 全删（描边保留）；悬浮窗
展开/收起改 0.18s 纯淡入淡出不 spring 布局，测高
回写加 >1pt 阈值断反馈环，面板高变化禁动画。
Aa 固定高+offset 方案否决：底部保存栏会被推屏外。
验证：Wave42 静态防回潮（ReaderView 无 shadow、
面板底无 opacity 半透明），总计 355。本地攒批。
真机清单：Aa 上下拖无残影、保存栏可见；长按展开
悬浮窗淡入无残影、点外部收起。

## D-79 页底仍空四分之一：测高含字体 leading（2026-12-23）

0.10.3 真机截图（楷体）：正文 19 行末行在约 707pt，
屏高 956，页底空约 157pt。逐项反推：左右边距
22.7/行宽 392 与测宽一致；每行 20 字→字号 19；
渲染行距 27=19+行距 8（默认值）；标题块/段距
与公式一致；页高 863−页脚 26−上下边距 48=789。
偏差只在行高：测高 boundingRect 带
.usesFontLeading，楷体 leading 约 0.35em/行算进
每行测高约 33.7，19 行多算约 130pt，与空白量
吻合。SwiftUI Text 自然行高只算 ascent+descent
不含 leading，测高/渲染口径不一致是根因（D-77
拆段填满按错误测高填，填不满真页）。
修：渲染与测高共用显式行高
ceil(ascender−descender)+lineSpacing，段落样式
min/max 锁定（不再另设 lineSpacing 防双算）；
测高去 .usesFontLeading（标题测高同类一并去）；
安全边距 max(12,0.6 行高)→6pt。截图页复算
同参数应装 22 行、页底余 11pt。
验证：Wave43 单测 3 项（行高公式/安全边距/
截图页填满复算），Wave33 安全边距断言同步新
口径，总计 358。Swift 未编译，静态自查。
本地攒批不推送。真机清单：楷体卷页每页填到
近页底（至多一行空白）、末行不裁、行距观感
不变；换宋体/系统字体同样填满。

## D-80 抖+页底空根因闭环（2026-12-23 录屏帧）

两修未愈逐行审计定案：SwiftUI Text 忽略
NSParagraphStyle（行高/首行缩进/对齐/行距全不
生效，外部文档核实），渲染行距=字体自然行高，
测高却按显式行高+行距算，每页多算约三成，
页底空三成（D-77 拆段、D-79 去 leading 都在
错误口径上修）。修：正文一律 UITextView 渲染
（选字开才 selectable），与 boundingRect 同
TextKit 引擎，测高=渲染，缩进/对齐/行距首次
真生效。Aa 抖：DragGesture 默认 local 坐标，
面板底锚定改高时拖拽条随之移动，translation
反馈振荡；改 .global，悬浮球拖拽同修。Aa 打开
双层：withAnimation spring + .animation(value:)
+ move/opacity transition 三重动画叠加，去后
两者只留 spring+move。悬浮窗抖：GeometryReader
实测高回写 frame 高反馈环，改确定估算高。
卷页背面镜像透字与正面叠成乱码（录屏），背面
只留纸色。Wave44 单测 1 项，总计 359。本地
攒批。真机清单：页底填满、首行缩进可见、Aa
拖拽/打开无抖无双层、悬浮窗展开稳、卷页无
叠字。

## D-81 自然听书关无法朗读/key 丢失（2026-12-23）

定案链：Azure key 已丢，合成必失败；播放器
.failed 只在全屏/听书页显示，阅读页无声失败。
自然听书开时句段命中落盘音频缓存（缓存查询在
key 检查之前）照常播，关后句计划换句、缓存不
命中需新合成才暴露，与韵律本身无关（非韵律
计划/SSML/各引擎路径审计无断点）。key 丢失
机制：保存先 SecItemDelete 再 SecItemAdd 且不
查状态，容器签名形态变化默认 access group 变、
Add 可失败（-34018），旧 key 已删新 key 没存
且界面无提示。修：保存 Update 优先、不存在才
Add、回读校验、失败状态码明示；读取跨全部
可达 access group 匹配，旧组条目可读回；阅读
页 .failed 弹窗明示原因（无 key/网络/配置全
覆盖）。Wave45 单测 2 项，总计 361。本地攒批。
真机清单：重填 key 保存成功提示、关自然听书
朗读正常；删 key 后朗读弹「未填 Azure 密钥」；
覆盖安装后 key 仍在。

## D-82 首页听书悬浮球（2026-12-23）

srv 定：朗读进行中在首页也要显示悬浮窗，不只
书内。播放器发布当前书/章身份（play 传入，
试听/停止清、暂停保留），书名/章名与 Now
Playing 共用。首页 overlay 复用书内球手势口径：
点球暂停/继续，长按展开面板（书名/章名/句位、
上下句/暂停继续/停止），展开点外部收起，不透明
底无阴影（D-78）。点书名以听书历史入口
isAutoReadLaunch 回书内只定位当前句不重播，
朗读不中断；段锚点取同书同章历史。显示条件
纯逻辑 HomeListeningBallPolicy：active（播放/
合成/暂停）且非试听且有书身份，停止即消失。
Wave46 单测 2 项，总计 363。本地攒批（与
D-81 同批）。真机清单：书内朗读回首页球在、
点球暂停继续、长按展开上下句/停止、点书名回
书内当前句且朗读不断、停止后球消失、试听不
出球。

## D-83 封面裁剪 sheet 空白根治（2026-12-23）

真机录屏：编辑书籍信息→网络搜索封面→点图后
整屏空白 sheet（无导航栏），下滑回编辑页封面
未变，再试同样空白。定案：空白无标题即裁剪
分支 if-let 落空渲染空视图——裁剪 sheet 内容
读另一个 @State cropSourceData，该值与关闭选图
sheet 同一事务写入，onDismiss 重弹裁剪时内容
按旧快照求值读到 nil。全仓 sheet(item:) 同类
扫：其余四处内容都用 item 本身传值，只有封面
裁剪读外部状态。修：CoverSheet.crop(Data)
数据随 item 携带，pendingCropData 同带数据，
「调整裁剪」同样传数据；解码失败分支明示
「图片无法读取」可关闭，永不空白 sheet。
三路（相册/文件/网络）共用 handlePickedCover，
一并根治。Wave47 单测 2 项，总计 365。
本地攒批（与 D-81/D-82 同批）。真机清单：
网络点图进裁剪页有图可拖缩放确认后封面变；
相册/文件选图同样；取消裁剪保留原封面。

## D-84 顶部缓存条取消/悬浮窗收小/页底填满（2026-12-23）

srv 定三项：阅读页顶部已缓存行+蓝条整行取消，
缓存/朗读进度条保留在悬浮窗展开面板内（书内
与首页展开面板同加 aheadFraction 进度条，听书
页/全屏听书原有不变）；展开面板下半空白——
内容高估算 298/306 比真内容高约 60，按
caption2/caption 实际行高逐行重算收紧至
244/249（含新增缓存条行），区宽 300→252、
间距 6→5、内边距 10→9，控件不删。页底仍空
约 15% 逐项对：textContainerInset/
lineFragmentPadding 均为 0，段距/页高扣减
（页眉页脚占位+上下边距）测高渲染同口径，
顶部缓存条本是 overlay 不占分页高；真偏差三
处叠加——拆段孤行阈值剩余 <1.5 行整段下页
（页底常空一至一行半）、测高逐段垫 +2（标题
同）、装箱余量 6。修：装得下一整行就拆
（canSplitLine 纯逻辑）、测高去垫高（同
TextKit 引擎 ceil 已够，溢出有上下边距区
兜底不裁字）、余量 6→2，页底空白至多一行。
Wave48 单测 3 项，总计 368。本地攒批（与
D-81/D-82/D-83 同批）。真机清单：阅读页顶部
无缓存条、展开悬浮窗有进度条且面板贴内容
无大空白、卷页每页填到近页底末行不裁。

## D-85 首页书籍快速朗读（2026-12-23）

srv 定：首页书籍上快速打开朗读。列表排列左滑
一段出现播放按钮、继续滑直接朗读；网格封面
右下角播放角标点按直接朗读+长按菜单「朗读」
（srv 选定）。实现：书架列表是 LazyVStack 无
系统 swipeActions，自实现 SwipeToListenRow——
左滑露 72pt 播放钮点按朗读，滑过 180pt 松手
直接朗读，纵向滚动不拦截（横向占优才接管），
多选模式不启用。网格角标放导航链接外层
overlay（点按只朗读不进书），正在朗读该书
角标变暂停、点按暂停，暂停中点按继续，长按
菜单同口径（朗读/暂停朗读）。起点
QuickListenPolicy：优先听书历史同书有效章句，
无历史/历史章越界从当前进度章首。起播复用
书内句计划全链（正文替换/按段跳过简繁判定/
过滤/读音/引擎/跨章连续/按章睡眠/历史记录），
不进书也续章；首页悬浮球随之出现（D-82）；
「听书时进入全屏」开时首页起播同样进全屏
听书。失败（无章节/本章无可朗读/无 key/网络）
首页弹窗明示，不无声。Wave49 单测 3 项，总计
371。本地攒批（与 D-81~D-84 同批）。真机
清单：列表左滑露钮点按朗读、全滑直接朗读、
纵滚不误触；网格角标朗读不进书、播放中变
暂停；长按菜单朗读；从历史句续读；悬浮球
出现可控。

## D-86 WiFi 传书页书架管理（2026-12-23）

srv 定：WiFi 传书支持管理 app 内的书籍。浏览器页
上传区保留，下方加书架管理：列全部书籍（自定义
封面图/无封面首字占位、书名、作者、格式、原书
大小、第 x/y 章与进度%），下载原书（书名净化+
原格式扩展名，Content-Disposition ASCII 回退+
RFC5987 UTF-8 名中文不乱码）、删除（POST +
浏览器 confirm 二次确认，明示连进度不可恢复）、
行内改书名/作者（走 D-58 updateBookInfo 校验，
分组保持不变）。删除/改名后 303 跳回书架页带
结果文案，刷新不重提表单。安全口径沿用：默认
关、离开页自动关、仅 WiFi 接口、无鉴权明示
（页内与 App 文案均写明局域网任何设备可上传/
下载/改名/删除）；浏览器只传书架 UUID，文件
路径由 bookDir+safeBasename 拼，不接受路径，
防穿越。服务层只渲染与回调，书库操作在视图注入。
Wave50 单测 3 项，总计 374。本地攒批（与
D-81~D-85 同批）。真机清单：浏览器开传书页见
书架列表封面/进度、下载原书中文名不乱码、
改名保存后 App 书架同步、删除二次确认取消不删
确认删净、上传仍可用。

## D-87 首次打开字体闪变（2026-12-23）

srv 真机：首次打开书籍字体从默认闪变到自设字体。
定案：设置同步加载、导入字体启动同步注册，均非
时序源；闪变来自可下载内置字体（宋/楷/圆）——
新进程首帧 UIFont(name:) 为 nil，旧实现只在正文
渲染 uiFont() 里异步触发 CoreText 下载/激活，首帧
回退系统字体、激活后状态变化重渲染换真字体。
修：LibraryStore 启动即预激活全局/每书/预设引用
的全部可下载面（FontFirstFramePolicy 收集去重，
黑体/自定义不入列）；阅读页 onAppear 触发激活
（uiFont 改纯取无副作用）；字体未就绪且未失败/
超时时 fontGateLayer 主题底门控正文出「正在准备
字体…」，不先画回退字体，激活完成自动撤门控
首帧即真字体；失败/超时终态放行回退、Aa 明示，
不无限遮挡；Aa 打开不门控（预览/状态可见）。
Wave51 单测 2 项，总计 376。本地攒批（与
D-81~D-86 同批）。真机清单：杀进程重开首次打开
书正文直接自设字体无闪变；换未下载字体保存后
准备提示后真字体，不先闪系统字体。

## D-88 屏幕方向锁定（2026-12-24）

srv：屏幕方向支持锁定。设置「外观」区加方向三档
（跟随系统/锁定竖屏/锁定横屏），默认跟随。
范围论证后定全局：方向是 window 级系统属性，
逐页锁会在进出阅读页反复旋转；全局覆盖首页/
阅读/全屏听书/设置，文案逐档明示范围，锁定
横屏阅读页自动双页（既有横屏逻辑）。
真实现：AppDelegate supportedInterfaceOrientations
按当前档答掩码（跟随=竖+左右横，与 Info.plist
一致不含倒置）；改档 OrientationLockApplier 镜像
UserDefaults（delegate 在 store 加载前查询）+
setNeedsUpdateOfSupportedInterfaceOrientations +
requestGeometryUpdate 当场转到目标方向，跟随档
只刷新不强转。持久化 settings.json（容错解码，
旧数据默认跟随）+ 备份清单同走。容器内最终
方向取决于宿主窗口，文案明示不假装。
Wave52 单测 4 项，总计 380。本地攒批（与
D-81~D-87 同批）。真机清单：锁竖屏转动不转、
锁横屏当场横过来阅读双页、回跟随恢复转动。

## D-89 首页跨书全文搜索（2026-12-24）

srv：全文搜索。书内已有（D-46/D-52/D-53），补
首页跨书：搜索框旁「全文」入口开搜索页，逐本
后台加载章节扫描（不把全库章节驻内存），复用
BookSearch（简繁变体、按该书显示形态、逐章
取消检查），结果按书分组（书名+处数、章名+
摘录），单本上限 50、总量 300 达限停扫明示。
点结果关搜索页导航进书，ReaderView 新增
searchJump 入口：初始章/段/高亮词即跳转目标，
章节异步加载完成不被进度章重置（pendingAnchor
防 onChange 清锚），听书续播不覆盖搜索定位。
新搜索取消旧任务旧结果不回填。Wave53 单测
4 项，总计 384。本地攒批（与 D-81~D-88 同批）。
真机清单：首页点全文搜词多书分组、点结果进书
定位段落高亮、搜不到明示、无书时入口禁用。

## D-90 底栏翻页/主题入口与主题页双亮度（2026-12-24）

srv：底部上一章/朗读/下一章改成翻页方式设置、
背景主题页面；页面支持自定义字体颜色/亮度、
背景颜色/亮度，颜色用选择器选。
底栏改 目录/翻页/主题/Aa：翻页直达 Aa「页面」
区（翻页模式/点按区/动作/动画），主题直达新增
Aa「主题」区（主题色板、跟随外观、自定义颜色、
背景图从常规区迁入）。翻章仍走底栏滑杆/点按/
滑动，朗读仍走悬浮球与顶栏喇叭/耳机，不丢功能。
主题区字体颜色/背景颜色 ColorPicker 常显：未启用
自定义时显示当前主题色，选色即写入并启用；开
自定义开关以当前主题色为起点不跳色。新增
textBrightness/backgroundBrightness（默认 1，
0.3...1 夹取，旧 JSON 缺省 1）：effectiveText/
effectiveBackground 按比例缩放 RGB，与整体亮度
遮罩叠加。草稿口径不变：实时预览、保存生效、
取消恢复。Wave54 单测 4 项，总计 388。本地攒批
（与 D-81~D-89 同批）。真机清单：底栏翻页/主题
直达对应区；选字体/背景色即时变、两亮度滑杆
分别压暗、取消恢复、保存重开保持。

## D-91 左滑第二段才朗读/首页起播不进书（2026-12-24）

srv 真机两项：首页列表左滑朗读要第二段才算
开始；首页开始朗读不用自动打开书籍。
左滑改两段判定 QuickListenPolicy.swipeOutcome：
第一段（滑过 36pt）只露出 72pt 指示钮停住，
指示钮不再是按钮——文案「全滑朗读/全滑暂停」，
点按只收起行不朗读防误触；继续滑到第二段
全滑阈值 180pt 松手才 onPlay（露出态再滑需
再过约 108pt）。纵滚不拦截/右滑回弹不变，
网格角标与长按菜单朗读不变。
首页起播进书感定案：startQuickListen 消费了
enterFullscreenOnPlay，起播后弹全屏听书
fullScreenCover。移除首页全屏状态与 cover，
首页起播只播+悬浮球（D-82），不进书不弹
全屏；该设置只管书内起播（ReaderView 不变），
听书页开关下加文案明示范围。悬浮球展开点
书名回书内仍是用户主动动作，保留。
Wave55 单测 3 项，总计 391。本地攒批不推送
不出包。真机清单：列表左滑一段露指示钮点按
不朗读只收起、滑满第二段松手朗读、露出后
再滑第二段朗读；首页角标/长按/全滑起播只
出悬浮球不进书不弹全屏（开「听书时进入
全屏」也一样），书内起播仍按设置进全屏。

## D-92 首页去最近听书/冷启动开关明示/底栏目录睡眠布局（2026-12-24）

srv 三项：去除首页最近听书；冷启动自动打开
上次阅读支持设置开关；底部目录/睡眠/布局。
首页最近听书区整区去除（调用与视图删除），
听书历史数据保留——冷启动定位、快速朗读续句、
悬浮球回书内仍用，不删记录。
冷启动开关已有（D-60，autoReadOnLaunch 默认
开、旧 JSON 缺省开、关时策略返回 nil 停首页、
绑定 didSet 持久化、冷启动一次性标记），核对
真生效；原埋在设置「在线听书」区不易找，挪到
外观后独立「启动」区，改名「冷启动自动打开
上次阅读」，文案明示默认开/关停首页/不自动
朗读。位置：设置 → 启动。
底栏改 目录/睡眠/布局/Aa（ReaderBottomBarAction
定序定图标）：睡眠直达定时关闭 sheet（当前
剩余/按分钟/按章数/渐弱淡出/取消，与悬浮窗
听书页同一字段，分钟朗读中立即重排）；布局
直达 Aa「页面」区；Aa 进常规区，行为不重复。
翻页/主题仍在 Aa 分区，翻章滑杆/点按/滑动、
朗读悬浮球/顶栏不变。Wave56 单测 4 项，
总计 395。本地攒批（与 14b1f8d 同批）不推送
不出包。真机清单：首页无最近听书区、冷启动
仍定位上次句；设置启动区关开关冷启动停首页、
开恢复；底栏四钮目录/睡眠 sheet 改档生效/
布局直达页面区/Aa 常规区。

## D-93 底栏去 Aa（2026-12-24）

srv：布局与 Aa 重复了不要 Aa。底栏只留
目录/睡眠/布局三钮（ReaderBottomBarAction 删
aa case，图标改非可选，barButton 纯文字分支
随之删除）；布局进 Aa 面板「页面」区，面板
内可切常规/主题等分区，阅读设置功能不丢，
只是入口合并到布局。D-92 底栏四钮口径作废，
其余（去最近听书/冷启动开关）不变。Wave56
底栏断言同步三钮，总计仍 395。本地攒批
（与 14b1f8d/d8bd357 同批）不推送不出包
（srv 叫停出包）。真机清单：底栏三钮目录/
睡眠/布局，点布局进 Aa 面板页面区、面板内
切常规/主题照常保存生效。

## D-94 首页左滑朗读不进书/露出按钮可点（2026-12-24）

srv 真机（0.10.7）：全滑第二段朗读会打开
书籍；一段按钮露出松手后不能点击朗读/暂停。
根因：左滑行内容是 NavigationLink，拖拽与
链接同时识别，全滑松手链接仍触发进书；露出
钮 D-91 改成指示钮点按只收起。修：列表行
内容去 NavigationLink，点行经 onOpen 程序化
导航（listReaderBookID），露出态点行只收起，
拖拽后点按不触发；露出钮恢复 Button，文案
朗读/暂停，点按收起并朗读/暂停，不进书
（与网格角标同口径），未露出不接点击防误触。
长按菜单保留在行内容。Wave57 +3 单测，总计
398。本地攒批不推送不出包。真机清单：全滑
朗读只出悬浮球不进书；一段露出点按钮朗读/
暂停；露出态点行收起不进书；未滑点行进书、
长按菜单照常。

## D-96 打开书籍定位上次阅读位置（2026-12-24）

srv 真机：打开不会自动定位至当前阅读位置。
定案：进度只持久化章号（Book.currentChapter，
updateProgress 只在换章时调用），段锚点
anchorParagraph 打开恒 0、卷页锚点恒 0，章内
读到哪页全丢，打开回章首；冷启动无听书历史
兜底 paragraphIndex=nil 同样回章首。修：Book
加 currentParagraph/currentParagraphChunk（旧
JSON 缺省 0），updateProgress 章+段+切块一起
落盘；保存时机换章/锚点变化（卷页翻页、点按
步进、朗读跟随）/同段切块翻页/滚动可见段
变化（取可见首段，2 秒节流，打开头 2 秒节流
防恢复滚动未落定把章首写回）/离页无条件落盘，
章节未就绪不保存防覆盖真位置。恢复：ReaderView
init 锚点与卷页段+切块取持久化值（搜索跳转
优先，听书续播章节就绪后覆盖），章节加载后
夹取到本章范围并经 pendingAnchor 防 chapterIndex
变更清零；滚动/点按靠既有 scrollTo(anchor)，
卷页靠 curlAnchorPara/Chunk 派生当前页。冷启动
兜底 entry 带 currentParagraph。Wave58 +4 单测。
本地攒批同批不推送不出包。真机清单：
卷页读到章中退出重开定位同页；滚动模式滚到
章中退出重开定位同段；冷启动自动打开定位
上次段（无听书历史也定位）；杀进程重开位置
仍在。

## D-97 自然听书停顿调短/防叠加（2026-12-24）

srv 真机反馈自然听书停顿太长不自然。审计叠加
口径：Hybrid 结构边界（段落 650/对话 300/场景
1000/章节 1500）是在引擎原生句末停顿之上再补
的播放器间隔，总停顿远超指南档；Manual+Azure
逗号/顿号/分号段 SSML exact silence 已写进音频，
播放器又等同一档，双倍。修：默认段落 450/
对话 220/章节 1000，标点表降到指南下限（逗号
140/顿号 70/分号 220/冒号 180/句号 320/问号
350/叹号 300/省略号 450/破折号 200），语义档
短语 50/意群 120/换气 160/句末 320/场景 700；
五预设同步调短（悬疑省略号 650/悬念 500，快
节奏段落 350，舒缓段落 600，科普句末 380）；
Manual+Azure 逗号类子句播放器间隔归零防双倍
（句末 Sentenceboundary 已置 0、结构边界仍播放
器等，导入/离线无 SSML 不受影响）。已存用户
滑杆值解码原样保留，新默认只影响新装/缺字段/
恢复默认；SSML silence 值变化自动进音频缓存键。
Wave10 +3 单测（新默认/已存不覆盖/防双倍）。
本地攒批不推送不出包。真机清单：Hybrid 段落/
对话间隔明显变短不拖沓；Manual 逗号处不停双倍；
章节切换约 1 秒；已调过滑杆的设置不被改回。

## D-98 Hybrid/Native 整段合并合成（2026-12-24）

srv 真机：Hybrid/紧凑、段落/对话/章节停顿全调
0 仍一顿一顿。定案：停顿值不是源头——Hybrid
仍逐句/逐意群送合成，每段段界韵律重置（句首
重音、句末收尾）加播放器逐段切换，间隔为 0
也顿挫。修：Hybrid/Native 合成单元合并
（ProsodyController.mergedForSynthesis），非结构
边界（句末/意群/短语）相邻段合并整段/多句一
次合成，引擎单元内自然连读；只在结构边界
（标题/段落/场景/章节）分段，播放器间隔只落
结构边界。对话边界：对话停顿 0（或 Native）
且无独立对话音色时跨界合并；停顿 >0 或对话
多音色开启保留分段（计划层传 mergeDialogue=
!dialogueVoiceIsDistinct）。单元上限 280 字防超
引擎单次长度，超限句界断开。Manual 逐段停顿
不合并。高亮/听书历史按段下标映射，合并段同
属一段不受影响；句数口径变为合成单元数（上
下句跳变为单元跳）。合成文本变化自动换音频
缓存键。Wave10 +3 单测（意群句合并/对话合并
规则/上限与 Manual 不合并），策略断言同步。
本地攒批同批不推送不出包。真机清单：Hybrid
停顿全 0 整段连读不顿挫；段落间仍有设定间
隔；对话停顿 >0 仍分段停顿；对话多音色仍换
声；长段不超限合成失败。

## D-99 多音字字+词条件与带调拼音（2026-12-25）

srv：多音字管理放阅读底栏；音调不用数字用
īíǐì 带调拼音；多音字在组词时有固定读法，
先填多音字再填词条件，字可在词前/中/后，
只识别此字在此词境读什么。模型改
character+contextWord：词条件命中只对该字
注音（词内多处同字全标），无词条件全书统一，
长词条件优先不重叠；旧整词规则兼容保留。
拼音存储/显示/输入带调（全元音
āáǎà ēéěè īíǐì ōóǒò ūúǔù ǖǘǚǜ），
旧数字调解码迁移，Azure sapi 内部转数字调，
导入引擎换同音字/带调拼音。底栏
目录/睡眠/布局/多音字，多音字直达管理页
添加/启停/删除；选一字预填多音字、选词
预填词条件。Wave59 +5 单测。本地攒批
不推送不出包（不混入进行中的包）。

## D-100 悬浮球与全屏听书抄参考样式（2026-12-25）

srv 两截图：①左侧圆形封面球+深色胶囊条（上一句/
蓝色圆形暂停/下一句）+×关闭，当前句蓝色高亮；
②点封面球展开全屏听书页：顶栏收起箭头+书名+
阅读图标，当前段蓝灰渐进高亮，底部大蓝色圆形
暂停居中突出、上下句两侧，底行音色名/定时/
语速/语调/音量。实现：共享组件
ListeningBallViews（CoverBallView 圆形封面裁圆、
ListeningCapsuleBar、ListeningControlPolicy 纯策略）。
书内/首页同口径：封面球默认左下（偏移夹取反向，
Wave31 断言同步），朗读中胶囊条伴随，点封面球
进全屏（首页不进书 D-91 不变），长按展开旧小
面板（收藏音色/定时/缓存进度不丢），×停止朗读
收球，拖动贴边保留。正文当前句高亮黄底改蓝底。
全屏页重写：当前段全文已读蓝/未读灰，比例按
合成单元句级渐进（引擎无字级时序不编造，首页
无段信息退化当前句蓝字）；底行五项各开 sheet
真生效——音色（当前名+收藏切换）、定时（分钟/
章数/取消）、语速（滑杆+倍速档）、语调、音量，
均写同一 TTSSettings 并 updateSettings 立即
生效于后续句。进度/缓存/睡眠剩余/失败明示/
常亮/进入直接播放/关闭不停止保留。Wave60 +4
单测。本地攒批不推送不出包（不混入进行中的包）。
真机清单：封面球+胶囊样式、上下句/暂停/×、
点封面进全屏、段蓝灰渐进、底行五项改动生效、
长按旧面板、首页同式不进书。

## D-101 浅色听书配色 + WiFi 传书常驻（2026-12-25）

srv 截图：浅色阅读主题下悬浮球胶囊/× 与全屏
听书页仍深色。根因 D-100 颜色写死深色。修：
ListeningPalette 双档——书内按阅读主题判
（displaySettings，自定义背景色按相对亮度含
背景亮度缩放，内置主题按 isDark），首页按外观
colorScheme；浅色浅底深字（胶囊/× 白底深字+
描边，全屏米白底/白面板/深字，未读黑 45%、
已读深蓝），深色保持 D-100 原值不变。旧长按
面板本已跟随主题，未动。全屏页与底行 sheet
preferredColorScheme 随 palette，状态栏对比
一致。

WiFi 传书不要固定窗口才生效：服务由传书页
@StateObject 改归 LibraryStore 常驻
（wifiServer，回调注入一次、弱引用防循环），
删离开页面自动关；首页启用后可继续操作其它，
服务运行/启动中首页搜索框下显示状态入口
（地址+查看二维码+直接关闭），点进二维码页
查看/关闭；手动关/杀进程才止。文案同步：
传书页/设置页明示离开不关 + 无鉴权仅限可信
局域网。上传结果区改「最近上传结果」（常驻后
跨页保留）。Wave61 +5 单测。本地攒批不推送
不出包。真机清单：浅色主题胶囊/×/全屏浅底
深字、深色不变；WiFi 开启后退出传书页回首页
操作其它、状态入口进二维码页、浏览器仍可
上传、手动关闭后入口消失。

## D-102 WiFi 图标呼吸灯（2026-12-25）

srv 追加并入 0.10.9 (16)：WiFi 服务启用时
首页状态入口与工具栏 WiFi 图标呼吸灯——绿色
透明度 1↔0.35、缩放与光晕阴影 1.1s 脉动；
停用恢复静态主色；减动效开启不脉动。
BreathingWiFiIcon/WiFiToolbarIcon（观察服务
isRunning/isStarting）。真机清单：开启传书首页
入口与工具栏图标呼吸，关闭后静态、入口消失。

## D-103 全文搜索点条目定位（2026-12-25）

srv 报全文搜索结果点条目不跳转指定行。
定案三处断点：①书内 jumpTo 同章只写
anchorParagraph，卷页当前页由 curlAnchorPara
派生，同章点结果页不走（书签/笔记同病）；
②跨书进书章节异步加载后 chapterIndex 同值
赋值不触发 onChange、anchor 同值不触发
scrollTo，滚动模式停章首；③首页 sheet 关闭
与 navigationDestination 同事务设置，导航
可被 SwiftUI 吞掉。修：ReaderJumpPlan 纯逻辑
同章写 anchor+curl 锚点+切块、跨章 pending
三件套，段下标夹取；滚动定位请求段+令牌
强制 scrollTo 命中段，消费后清防误滚；
跨书加载分支补卷页锚点+滚动请求；首页先存
pending route，sheet onDismiss 再导航。
高亮链不变（searchHighlightTerms 简繁变体）。
Wave62 +3 单测，本地 parse 检查过。本地
攒批不推送不出包。真机清单：书内搜索同章/
跨章点结果定位命中段高亮（卷页/滚动各验）、
首页跨书搜索点结果进书定位、书签/笔记同章
跳转定位。

## D-104 WiFi 图标点按直开直关（2026-12-25）

srv：图标点击就是开启关闭，不用再打开一个页面，
首页已有开启状态横条。工具栏 WiFi 图标改
WiFiToolbarButton：未启用点按直接开启、运行/
启动中点按直接关闭（WiFiTransferPolicy.
toggleAction + server.toggle），不打开传书页；
呼吸灯/静态口径不变（D-102），无障碍标签随
状态开启/关闭。开启前先
configureWiFiServerIfNeeded 注入上传/书架回调
（原只在传书页 onAppear 注入，直开不注入上传
无人处理）。开启状态横条保留：查看二维码进
传书页、关闭按钮、地址；直开等待网络/失败的
lastError 就地显示在横条红字，不进页也看得到。
设置页 WiFi 入口不变。Wave63 +3 单测，本地
攒批不推送不出包。真机清单：首页点图标直接
开启横条出现图标呼吸、再点直接关闭横条消失
图标静态、横条查看二维码照常、未连 WiFi 点
开启横条显示等待/错误。

## D-105 全屏听书五钮半屏紧凑重排（2026-12-25）

srv 截图：底部按钮展开半屏信息密度少、空白
很大（语速页滑杆+档位占上半、定时页八行
列表）。原 .medium detent + NavigationStack/
Form。重排：弃 Form，统一紧凑布局——标题+
当前值大字醒目+完成一行；定时分钟/章数两行
横排芯片+取消定时芯片；语速/语调/音量滑杆
减/加并排+快捷档芯片一行（语调/音量补标准档）；
音色收藏芯片流式横排、当前高亮。定高按内容
controlSheetHeight：滑杆页 196、定时 232、
音色按收藏数 168 起封顶 340 可滚；拖拽指示
保留。配色跟 palette 浅深。功能字段不变。
Wave64 +3 单测，本地攒批不推送不出包。真机
清单：五钮半屏高度贴内容无大空白、当前值
醒目、芯片/滑杆改动后续句生效、音色多收藏
可滚。

## D-106 阅读底栏三页半屏紧凑重排（2026-12-25）

srv 截图：睡眠 sheet .medium+Form 内容占上半、
下半大空白；多音字管理无 detent 全高大空白；
布局 Aa 面板默认 45% 内容区只露两行被截。
重排：睡眠弃 Form，标题+当前剩余+完成一行、
分钟/章数两行横排芯片、渐弱开关与取消定时
并排、定高 308；多音字按规则数定高（252 起、
每条 +56、封顶 520 列表可滚、左滑删除保留）；
Aa 默认高 45%→62%、下限 120→300，表单滚动
指示常显，内容完整可见可滚，拖拽调高/收起
不变。Wave65 +3 单测，本地攒批不推送不出包。
真机清单：睡眠/多音字半屏贴内容无大空白、
芯片改动生效、Aa 打开多行可见可滚不截行。

## D-107 全屏听书下拉关闭（2026-12-26）

srv 截图全屏听书页：支持下划关闭。页内加下拉
手势（书内/首页两入口共用）：只跟向下且纵向
占优拖动 1:1 跟手偏移+圆角+暗底渐显，上滑/
横滑不偏移不抢按钮；松手超 120pt 或已下拉超
40pt 且预测落点超 300pt（快速下甩）滑出收起，
未超阈值弹簧回弹。收起只退全屏不停朗读，与
左上收起箭头同效。全局坐标防偏移反馈抖动。
Wave66 +4 单测，本地攒批同批不推送不出包。
真机清单：下拉跟手、超阈值收起朗读不停、
小下拉回弹、快速下甩收起、底行按钮照常点。

## D-108 悬浮球展开面板夹回屏内（2026-12-26）

srv 截图：球贴右缘长按展开，面板大半超右屏。
根因：整栈（面板+球行）随球偏移，面板无独立
夹取。修：面板宽定值（书内 270、首页 260，窄屏
按屏宽扣边距收），ballPanelShift 独立偏移夹回
屏内——横向夹 [16, 屏宽-16-面板宽]，纵向默认
球上方、球靠顶放不下翻到球下方，再夹上下边距；
球本身位置不变。书内含拖动中偏移，首页同口径。
Wave67 +5 单测，本地攒批同批不推送不出包。
真机清单：球贴左/右/拖到顶长按展开面板完整
在屏内、靠顶面板在球下方、首页展开不超屏。

## D-109 长按从此处朗读（2026-12-26）

srv 追加并入 0.11.1 (18)：阅读页长按菜单第一项
「从此处朗读」。段落长按（关选词/卷页）从该段首句
开始，选字菜单同项从选中文本所在句开始
（ReadFromHerePolicy 在句计划内定位，匹配不到回退
段首句不猜）；该段被按段过滤跳过取其后第一句。
卷页相邻章页长按先切到该章锚点落目标段再播。
手动开始口径同悬浮球（睡眠初始化、进全屏设置
照常）。Wave68 +5 单测。
真机清单：段落长按/选字/卷页三处首项从此处朗读、
选第二句从第二句起、跳过段从下一段起。

## D-110 横屏双页截断/旋转重排（2026-12-26）

srv 追加并入 0.11.1 (18)：横屏自动双页左栏底行
半截、右栏顶截断；横屏转竖屏仍双页，翻一页才
恢复单页。定案两处：①双页分页按整页两倍高装箱、
渲染按字数对半分栏，字数半≠高度半，左栏超页高
被 clipped 截底行。修按栏分页（每栏可用高扣页眉
页脚/上下边距）两两配对，columnBreak 定死分栏。
②尺寸状态由背景 GeometryReader 随层栈测，旋转后
卷页 VC 旧 frame 撑住层栈尺寸不更新，双页判定
停横屏。修顶层 GeometryReader 测窗口尺寸+
方向变化通知读窗口 bounds（扣安全区同口径）双
保险，旋转即重排，锚点段+切块派生不丢。
Wave69 +3 单测。
真机清单：横屏双页左右栏底行完整不截、横转竖
立即单页同段、竖转横立即双页、旋转后锚点段不变。

## D-111 灵动岛/锁屏听书 Live Activity（2026-12-26）

srv 追加并入 0.11.1 (18)：后台播放支持灵动岛
显示封面+书名章名+播放状态，点进全屏听书，无
封面占位。新增 NovelReaderWidgets 小组件扩展
（ActivityKit，bundle id .widgets，Embed 进
PlugIns），锁屏横幅+灵动岛展开/紧凑/最小三态，
widgetURL novelreader://listening 点按进全屏
（书内阅读页接带段落高亮，未进书首页接）。
封面 54x72 JPEG 内嵌 Attributes 限 3000 字节，
不依赖 App Group（未签名侧载签名未必授予）；
无封面/超限按 coverSeed 色块+首字占位同书架
色板。播放器状态同步：朗读/暂停显示、停止收、
换书重建、试听不显示、未授权静默。实验结构：
未签名 IPA 含 appex，侧载签名工具须一并签名
扩展，真机以签名后灵动岛出现为准；冷启动点按
（进程已被杀）不进全屏，靠自动开书定位。
Wave70 +4 单测。
真机清单：朗读后锁屏/灵动岛封面书名章名状态、
暂停图标切换、点按进全屏、停止消失、无封面占位。

## D-112 底栏菜单 C 版渐变浮层 + 灵动岛封面判别（2026-12-26）

srv 选 C 版：目录/睡眠/布局 Aa/多音字等底栏弹出
菜单统一风格、无白底。定案白底来源：Aa 面板底已
是主题色，但 Form/List 行卡是系统白卡
（scrollContentBackground 只藏分组底不藏行卡），
睡眠/目录/多音字 sheet 更是系统白底。修：
ReaderMenuPalette 由阅读主题 effectiveBackground/
effectiveText 纯 hex 派生——纵向渐变（上浅下深）、
行卡主题色提亮同色系、芯片深一档、文字主题色；
深色主题/自动夜间/自定义色按亮度判深浅派生深色
渐变。目录/睡眠/多音字/搜索/规则/笔记编辑 sheet
presentationBackground 渐变+导航栏透明+行卡同色，
Aa 面板渐变底+行卡/标签/字体芯片同色，睡眠芯片
同色；弹层明暗跟阅读主题不再跟系统外观。听书/
设置页非底栏菜单未动。

同批灵动岛封面没生效（0.11.1 真机）：链路审计
启动/更新/扩展结构/Info.plist 均在，定不了案的
是三处全静默——未授权 return、request catch 吞
错误、封面超 3000 字节丢图占位。已修可定案的
一环：54x72 q0.55 细节封面常超上限，改五档
阶梯降质/缩小保真封面；去 400ms debounce，点
朗读当场在前台请求（Live Activity 只能前台
启动）。判别：听书页高级区新增「灵动岛/锁屏」
状态行，写明未授权/启动失败原文/已启动封面
字节或占位原因。结构边界明示：容器内运行系统
不注册小组件扩展、或签名工具未一并签名 appex，
灵动岛无法显示——状态行会停在未授权/启动失败，
须独立签名安装验。Wave71 +5 单测。
真机清单：四底栏菜单渐变无白卡、深色主题菜单
深色、Aa 改主题面板跟随；朗读后看听书页高级
状态行判别灵动岛卡点，有自定义封面书岛上真封面。

## D-113 底栏菜单白卡残留逐行修复（2026-12-26）

0.11.2 真机截图：睡眠已对（无 Form/List，芯片
同色），布局 Aa 行卡仍白、多音字行卡仍白。
定案：D-112 把 listRowBackground/
listRowSeparatorTint 挂在 Form/List/NavigationStack
容器上，行背景是行修饰符、不向行传播，
scrollContentBackground 只藏分组底，故渐变底
生效而行卡仍系统白。修：readerMenuList 只留
scrollContentBackground(.hidden)；新增
readerMenuRow（行卡色+分隔线同色）逐处挂——
Aa 全部 15 个 Section、ReaderView 全部 11 个
Section（笔记编辑/规则编辑/规则管理/多音字含
添加行），无 Section 的目录章行/书签 ForEach/
搜索结果行/笔记 ForEach 逐行挂，共 30 处；
全底栏扫同类，容器挂载零残留。Wave72 +3 单测
（各主题卡面非纯白、米黄暖色调、纯黑卡面深色），
总计约 463。
真机清单：布局六分区行卡米黄同色无白卡、
多音字行卡同色、目录/书签/笔记/搜索/规则/
笔记编辑行卡同色、深色主题行卡深色。

## D-114 悬浮球长按振动+面板去定时进配置（2026-12-26）

srv 截图定：长按展开加振动反馈；展开菜单删
定时相关，增加进入配置。实现：书内/首页长按
0.45s 触发瞬间 UIImpactFeedbackGenerator
.medium 振动（共用 ListeningBallHaptics）；
书内面板删定时关闭区（分钟/章数芯片/剩余/
取消，ballSleepTimer/sleepChip 删除，睡眠设置
字段与底栏睡眠 sheet/听书页/全屏定时不动），
原位加「进入配置」胶囊钮直达听书配置页
（showTTS）；首页面板本无定时区，同加进入
配置（sheet TTSView）。面板估算 244/249→
207/212，首页面板夹取高 160→196。Wave73
+3 单测，总计约 466。
真机清单：书内/首页长按球有振动且面板展开；
面板无定时区、进入配置进听书页；底栏睡眠
照常。

## D-115 底栏菜单高度统一+上拉展开（2026-12-26）

srv：高度不统一，全按睡眠调度但可临时往上拉
显示更多。定案四高不一：睡眠定高 308、目录
.medium/.large、布局 Aa 默认屏高 62%、多音字
按规则数 252–520。统一：打开同高 308
（bottomMenuCompactHeight，睡眠口径）；目录/
多音字两档 detent [.height(308), .large] 上拉
临时展开、下拉回紧凑（readerMenuDetents）；
布局 Aa 默认 308、拖拽条上拉至屏高 85%、
每次打开重置紧凑不记展开高；睡眠内容固定
单档 308 不加空展开。搜索/笔记编辑/规则等
非底栏 sheet 未动。Wave74 +3 单测，Wave65/
39/42 旧高度断言同步新口径，总计约 468。
真机清单：四菜单打开同高；目录/多音字上拉
展开、下拉回紧凑；布局上拉变高、关掉重开
回 308；横屏不超屏。

## D-116 底栏菜单点外收起不翻页（2026-12-26）

srv：点击弹出窗口外自动收起，如点上面露出的
文字菜单收起，但这次点击不要翻页到小说内容。
定案：目录/睡眠/多音字是系统 sheet，模态层
点外系统收起、点击到不了正文，本就统一；
缺口是布局 Aa 悬浮面板——D-38 面板外左右
点按照常翻页、中央才收起，卷页边缘点按同样
翻页。修：Aa 层加透明捕获层（面板之下、正文
之上），面板外点按只 closeAaPanel 且点击被
吞，卷页/滚动/点按翻页都到不了正文；performTap
同口径兜底（bottomMenuOutsideTap 纯判定，
菜单开=dismissOnly）。代价：面板打开时不能再
点外面翻页预览新排版，先收起再翻。Wave75
+2 单测，总计约 470。
真机清单：四菜单打开点上方露出正文都收起且
不翻页（布局左右边缘、卷页模式各验）；面板
内点按/拖拽调高照常；收起后点按翻页恢复。

## D-117 多音字规则点行修改（2026-12-26）

srv：已经添加的多音字规则支持修改。实现：
多音字管理/规则管理共用 pronunciationRulesSection
规则行改 Button，点行预填字/词条件/带调拼音/
同音字/作用域进既有读音校正编辑页（标题「修改
读音」），先关管理页再开编辑防双 sheet 串开
（同按段过滤编辑口径）；保存原位替换保留 ID
与启停状态，本书范围原归属不变（在别书改其它
书规则不搬家），全文改本书归当前书、改全文
清归属。新增入口（长按/选字/添加多音字）清
editingPronunciationRuleID 不误改旧规则，取消
同样清。保存后 store 变化经既有 onChange 同步
播放器 updatePronunciationRules 失效已合成缓存，
后续句按新读音合成，正在播的不受影响。
Wave76 +3 单测（保留 ID/启停/归属、范围转换、
改后命中新词条件旧词不再命中），总计约 473。
真机清单：点已有规则行进编辑预填正确、改拼音/
词条件/范围保存后列表更新、朗读后续句新读音、
停用规则改后仍停用、添加新规则不覆盖旧的。

## D-118 冷启动首帧直达阅读页（2026-12-26）

srv：冷启动先显示首页再自动打开上次阅读，
问没办法直接显示吗。定案旧链必然闪：首帧
HomeView + .task 等 300ms 再设 route 推入。
LibraryStore init 同步载入书库/设置/听书
历史，目标首帧前可算。改：App body 以
AutoReadOnLaunchPolicy.target 算目标注入
HomeView(initialAutoReadEntry:)，init 写入
autoReadRoute 初始 @State，NavigationStack
首帧即呈现阅读页定位（章节后台加载时为
阅读页加载态，不露首页）；删 .task/300ms
等待/一次性静态标记与抢导航守卫。关开关/
无历史无在读书传 nil 停首页。返回首页
route 清空且 @State 保留不重开，后台回
前台不重复；首页球回书内仍写同一 route。
Wave77 +3 单测，总计约 476。
真机清单：杀进程冷启动首帧即上次书阅读页
定位不闪首页；关开关冷启动停首页；返回
首页不自动重进；后台回前台不重开。

## D-119 长按选字浮动工具条（2026-12-26）

srv：长按不要整段、要选字，参考另一 App 截图
（选区高亮+双拖柄，浮动工具条复制/搜索/净化/
语音/词典/翻译/笔记，下划线/波浪线/高亮/虚线/
管理）。定案旧链：卷页 alreadyDisplayed 禁选字+
整段 contextMenu，滚动模式才真选字。改：卷页/
滚动统一 UITextView 真选区（蓝高亮+双拖柄），
整段菜单删除，系统编辑菜单抑制，选区变化回传
文本+窗口矩形，阅读页浮深色两行工具条（选区
下方优先、放不下上方、横向夹屏内，定位纯逻辑
SelectionToolbarPolicy）。映射：净化=按段过滤、
语音=从此处朗读、搜索=本书全文搜索预填选中词
即搜、翻译=iOS 17.4+ 系统翻译弹层（低版本明示
改用词典）、管理/更多=规则管理，更多另含替换/
读音校正/收藏，现有功能入口全保留。划线样式
下划线/波浪线/高亮/虚线只画选中范围（note 新增
style+selectedText，旧 JSON 默认高亮整段）；波浪线
系统无线型，单线+品红区分不假装真波浪。动作后
收工具条清选区；换章收工具条；卷页相邻章选字
笔记/收藏/朗读按选中章落，不落当前章。关「长按
选词」则不选字无菜单。Wave78 +5 单测，总计约 481。
真机清单：卷页/滚动长按出选区拖柄、拖柄扩选工具
条跟随、各按钮直达、划线只画选中串四样式、相邻
章选字写笔记落对章、点外/换章工具条收起。

## D-120 多音字管理/编辑同 sheet 同高（2026-12-26）

srv 真机视频：多音字管理与修改读音高度不一
致，点已有规则先收起再弹出。定案旧链：管理
sheet 308 紧凑高（D-115），点行先关管理 sheet、
延迟 0.35s 再开 .medium 编辑 sheet——高度跳
变且收起重弹，添加多音字、规则管理里的读音/
按段过滤编辑同病。改：编辑表单抽 ruleEditorForm
共用，管理页（多音字/规则管理）与编辑共用同
一 sheet，RuleManagerSheetState 在 sheet 内切
列表/编辑页，保存/取消回列表看更新，sheet 不
收起；detent 全程 readerMenuDetents（打开 308、
上拉 .large，上拉后进编辑同高不跳）。独立编辑
sheet（选字入口）同样改 readerMenuDetents 弃
.medium；规则管理补 detent（旧无 detent 全高）。
sheet 关闭 onDismiss 复位，下次打开回列表。
Wave79 +4 单测，总计约 485。
真机清单：多音字管理点已有规则不收起、原高切
修改读音；保存/取消回列表；添加同口径；上拉
展开后点规则高度不变；规则管理读音/过滤编辑
同口径；选字读音校正打开 308 可上拉。

## D-121 网络波动降级本地/恢复在线（2026-12-27）

srv：网络波动缓存接近最后几句，播最后一句缓存时
混音提醒；读完网络未恢复用本地语音合成；网络恢复
缓存至设置字数恢复在线合成，恢复前一句混音提醒；
恢复接着本地已读句的下一句在线读，不重复。
实现 NetworkFallbackPolicy 纯判定 + 播放器状态机：
在线句播放期间守望下一句，下一句未缓存且已有网络
类（可重试）失败记账时混音提醒一次（880→660 双音
+「网络不稳定，即将切换本地语音」，在线播放器压至
25% 混播后恢复；下一句赶在句末前缓存好不提醒）。
播到无缓存句且最终失败为网络类时本句起切本地系统
合成（不跳句、不重复上一句）；密钥/区域/配置类
失败仍明确报错不降级，试听不降级。降级期间每 3 秒
探活清失败记账重试补缓存，连续缓存补满 preCacheChars
规划窗口（与缓存进度同口径）后在当前本地句上混音
提醒（660→880+「网络已恢复，恢复在线语音」），
下一句起在线读。跨章连续保留降级状态；换引擎/音色
作废降级重判定；停止全清。悬浮球面板显示「本地语音
（网络恢复后自动切回）」。本地句系统合成器无中途
音量控制，恢复提醒直接混入不压低。Wave80 +4 单测，
总计约 489。混音试听音频已单独生成发 srv 试听
（朗读压低+双音+语音提醒两段）。
真机清单：断网播到最后一句缓存听混音提醒、随后
本地语音接读不中断；恢复网络等缓存补满听恢复
提醒、下一句在线音色且不重复本地已读句；配置
错误（错密钥）仍报错不降级。

## D-122 模拟断网测试开关 + 混音提醒调小（2026-12-27）

srv 难以手动造网络波动环境，出测试包：听书页
「高级 · 缓存」加「模拟断网（开发者测试）」开关，
不持久化、重启自动关、停播不清（状态可见防忘关）。
开：后续在线合成在落盘缓存之前强制网络类可重试
失败（已播落盘缓存也不读，否则绕过断网），重试
退避/最后一句缓存提醒/降级本地全走 D-121 同链；
内存缓存只留当前起 4 句（1000 字约 27 句等不起，
留 4 句让失败先记账再提醒），断网前发出的迟到
成功在保留窗口外丢弃按模拟失败记账。关：模拟
恢复，清失败记账立即补缓存（迟到模拟失败不记账
不挡补缓存），降级中探活补满 preCacheChars 窗口
后混音提醒、下一句恢复在线不重复本地已读句。
离线引擎不受模拟影响。混音提醒整体调小（srv
试听反馈提示语音须小于正文）：正文压至 60%
（原 25%），提示语音音量可设置（听书高级滑杆
promptVolumePercent，默认 50 小于正文，持久化、
恢复默认回 50、旧 JSON 缺字段取 50），提示音为
其一半；本地句提醒按设置音量混入。Wave81 +5 单测，
总计约 493。测试步骤：在线朗读等缓存有量→悬浮球
长按展开「进入配置」→高级·缓存开模拟断网→回
阅读页听约 4 句后最后一句缓存混音提醒、下一句
本地语音接读、面板显示本地语音→再进配置关开关
→等缓存补满听恢复提醒、下一句在线音色不重复。

## D-123 降级/恢复衔接句间停顿（2026-12-27）

srv 真机测模拟断网：中间衔接没有按正常停顿。
定案：韵律合并单元边界计划停顿常为 0（Hybrid
非结构边界靠同一引擎音频内自然停顿），在线↔
本地切换时新引擎没有上一引擎尾音停顿，下一句
直撞开播。修：播放器记上一句播完时刻/下标，
降级切本地与恢复切在线两处衔接，总间隔（上一
句播完→下一句开播）下限为正常句间停顿
settings.pauses.sentence；已等计划停顿（段落/
标题档）与合成重试耗时计入，超过下限不叠加；
用户句间设 0 尊重不强加。仅紧接上一句的切换
生效，跳句/重播/停播清记账，补等可被跳句打断。
Wave82 +2 单测，总计约 496。
真机清单：模拟断网最后一句缓存→本地首句间隔
约正常句间不停顿直撞；关模拟恢复本地末句→
在线首句同；段落边界衔接不双倍停顿。

## D-124 开发者模式单独位置（2026-12-27）

srv：开发者模式单独位置，版本号连点五次进入，
模拟断网等开发者项移入。实现：设置页「数据与
关于」版本行连点五次（间隔超 2 秒重新计数防误
触累计）开启并直达开发者模式页，开启状态
AppStorage 持久化、设置页常显「开发者模式」入口。
模拟断网开关/说明/状态行从听书页「高级·缓存」
移入开发者模式页「网络测试」区，行为不变（不
持久化、重启自动关）；提示音量是用户设置仍留
听书高级区。Wave83 +2 单测，总计约 498。
真机清单：设置连点版本五次进开发者模式、返回
设置入口常显；听书高级区无模拟断网；开发者页
开关模拟断网/恢复同 D-122 链。

## D-125 离线语音单独语速/音调/音量（2026-12-27）

srv：在线合成与本地语音默认语速不一样，共用同一
配置会快慢不一致，要单独设置。实现：TTSSettings
新增 offlineRate/offlinePitch/offlineVolume，与在线
rate/pitch/volume 分开；speakOffline（离线引擎与
网络降级本地句同一入口）吃离线组，恢复在线吃
在线组；旧 JSON 缺字段继承在线值迁移不跳速，之后
独立；恢复默认离线组回 0。听书页：离线引擎基本区
滑杆改绑离线组，在线引擎高级区常显「高级·离线
语音」三滑杆（降级前可先调）；全屏语速/语调/音量
与悬浮球语速按当前状态调对应组（降级/离线调离线
组，在线调在线组），显示同口径。Wave84 +4 单测，
总计约 502。
真机清单：在线调语速不影响离线组；模拟断网降级
本地句按离线语速读、恢复在线按在线语速；离线
引擎模式语速独立；旧设置升级首读速度不变。

## D-126 全局动画 120Hz（2026-12-27）

srv：全局动画 120Hz。主 App Info.plist（project.yml
生成）加 CADisableMinimumFrameDurationOnPhone=true，
解除 iPhone 上 Core Animation/SwiftUI 动画默认
60Hz 上限，ProMotion 机型（srv iPhone 17 Pro Max）
滚动/卷页/面板动画可跑满 120Hz；非 ProMotion 机型
无影响。代码内无 preferredFramesPerSecond 等 60
上限设置（全仓扫无 CADisplayLink 限帧）。小组件
扩展动画由系统托管，不加此键。Wave85 +1 单测
（Bundle.main 声明断言），总计约 503。
真机清单：滚动书架/阅读页、卷页翻页、底栏菜单
展开动画流畅度（120Hz 机型）；无动画异常/耗电
异常感知。

## D-127 悬浮球全局最上层（2026-12-27）

srv：悬浮球全局在第一层。定案旧层级：书内球 z6
低于选字工具条 z7，且 Aa 布局面板打开时球被隐藏
让位（D-67）；首页球 overlay 无显式层级。改：
ReaderLayoutPolicy 统一层级常量（菜单栏 2/亮度
遮罩 3/Aa 面板 4/选字工具条 7/悬浮球 100），
书内球撤 Aa 打开隐藏、恒最上层盖菜单面板与选字
工具条之上不被遮（Aa 打开时展开面板仍先收起，
球本身常显可长按再展开）；首页球 overlay 同
floatingBallZIndex，盖导入进度/批量栏等首页浮层。
边界明说：目录/睡眠/多音字/听书配置等系统 sheet
与全屏听书 fullScreenCover 是系统模态层，不在
页内 zIndex 体系内，打开时仍盖球。Wave86 +1
单测，总计约 504。
真机清单：书内开 Aa 布局/选字工具条/菜单栏时球
在最上层可见可点；首页朗读中球盖导入进度浮层；
球展开面板点外收起照常。

## D-128 衔接停顿可配置（2026-12-28）

srv：衔接停顿可配置。TTSSettings 新增
transitionPauseMs（Int?，nil=跟随正常句间停顿
pauses.sentence 为默认，句间改了默认衔接随之改；
滑杆调过后独立固定值 0...2000ms，0 不补停顿）。
听书页「高级·缓存」提示音量下加「衔接停顿」滑杆
+步进（50ms 步），文案明示默认跟随句间值。
播放器 waitTransitionGap 改吃
effectiveTransitionPauseMs，降级/恢复两处同口径，
已等计划停顿/重试不叠加口径不变。旧 JSON 无字段
nil，恢复默认回 nil。Wave87 +3 单测，总计约 507。
真机清单：默认衔接约句间停顿；调大/调小/0 后模拟
断网与恢复衔接按设置；改句间停顿未调衔接时跟随。

## D-129 开发者模式仅本次生命周期（2026-12-28）

srv：开发者模式连点打开后不会隐藏，这个打开只在
本次生命周期有效。改 D-124 持久化口径：开启状态
由 AppStorage 改进程内存静态标记
DeveloperModePolicy.isUnlockedThisLaunch，不落盘；
本次运行内设置页关掉再打开入口仍常显，杀进程/
重启后隐藏，须版本号连点五次重新开启。旧版
developerModeEnabled 残留键不再读取，设置页出现
时清掉。Wave88 +2 单测，总计约 509。
真机清单：连点五次开启进开发者页、返回设置入口
常显、关设置再开入口仍在；杀进程重启进设置入口
隐藏，连点五次重新开启。

## D-130 打开方式补全全部格式（2026-12-28）

审计 P1-5：CFBundleDocumentTypes 原只声明
TXT/EPUB/PDF/HTML 四类，且 onOpenURL 只认
novelreader://listening，文件 URL 送达也静默
丢弃——打开方式实际不可用。补全：全部 21 个
可导入扩展名（BookFormat.allImportable）声明
LSItemContentTypes，系统类型用系统标识
（docx/doc/rtf/zip/rar 等），无系统类型的
fb2/mobi/azw/azw3/prc/cbz/cbt/cbr/umd/chm/
djvu 用 UTImportedTypeDeclarations 声明
com.novelreader.* + 扩展名标签；
LSSupportsOpeningDocumentsInPlace=false 系统
拷贝进 Inbox。onOpenURL 文件 URL 经
.openDocumentImport 通知转首页 handleImport
现有导入确认队列（逐本编辑确认），不支持
扩展名由管线明确报错。映射表
BookFormat.documentTypeIdentifiers 与
project.yml 同步，Wave89 单测锁覆盖面。
真机清单：文件 App 长按 MOBI/AZW3/DOCX/CBZ
「用书房打开」进导入确认；微信文件同；冷启动
打开方式直达确认不闪退。

## D-131 整章/多章预合成下载（2026-12-28）

审计 P1-1：听书可提前合成下载本章/后续章节离线
听。入口两处：阅读页目录顶部「听书下载」栏
（下载本章/本章起 5 章/本章起 10 章，夹到书末）
+ 每行状态与下载/取消/续下/删除操作（左滑同）；
听书页「高级·离线下载」区同批量按钮+本章状态+
全部汇总/取消/删除。句计划与播放同源
（ChapterSentencePlanner：正文替换/按段跳过/
过滤/韵律/对话音色标记），合成走
AzureTTSPlayer.synthesize 同一入口（引擎 Azure/
.nrs、仅 WiFi 拦截、重试退避同口径），多音字
进 cache key 同播放，音频落现有 TTSAudioCache
目录同 key，播放直接命中不重合成。队列逐章、
章内未缓存句按 key 去重 2 并行；独立于页面，
离开目录/听书页与切后台继续（后台任务断言
争取时间，进程被系统挂起/杀掉重启显示
「上次下载中断」可续下，已合成句不重复合成）；
可取消单章/本书/全部，可删除单章/全部，删书
连带删下载。状态口径：未下载/排队中/下载中
x/y 句（等待 WiFi 单独标）/已下载/下载失败
（带句号与原因，配置类失败停整队同因明示，
网络类只失败本章续下一章）；过滤后无句明确
失败不静默。仅 WiFi 合成开时非 WiFi 暂停等待
不走蜂窝、不失败，连上自动继续，中途关开关
立即解除。离线引擎明示不适用（本机直读无需
下载，按钮禁用、文案说明）。持久化：状态记录
Application Support/TTSDownloads/records.json
（排除备份），重启可见已下载/失败；音频钉住
豁免保留天数过期、容量 LRU 淘汰与立即清除
缓存，保留 0 天也落盘可播，界面明示占用可超
容量上限、删除下载才释放；同句同音色跨章/跨书
共用键，删一章保留共用音频。换音色/引擎/读音
后已下载标「音色已变需重下」，不冒充播放可
命中，重下旧键仍钉住、删除一并释放。书内容
被替换后旧记录可能与新章不符（音频按文本键
不会串播，重下即刷新记录）。Wave90 +11 单测，
总计约 522。
真机清单：目录下载本章进度 x/y 走完变已下载，
飞行模式朗读本章不合成直接播；本章起 5 章
逐章下载、离开目录切后台回来进度继续；下载中
取消保留已下句数可续下、删除释放占用；仅
WiFi 开+蜂窝下载显示等待 WiFi、连 WiFi 自动
继续；离线引擎入口明示不可下载；无密钥下载
失败带原因且后续章同因停止；杀进程重启已
下载仍在、下载中变中断可续下；保留天数设 0
已下载章仍可播、立即清除缓存不删已下载；
换音色已下载标音色已变、重下后飞行模式命中。

## D-132 章节目录人工修正（2026-12-28）

审计 P2-8：TXT 自动分章识别错时 App 内修正。
目录页顶部「章节修正」栏 + 每章右侧 ⋯ 菜单：
改章节名、拆分章节（选段落，在该段之前拆出
新章，新章名可填、空为「原名（续）」）、与下一章
合并（正文全保留，下一章标题从目录消失，确认框
明示）；修正栏可撤销上次修正（回到操作前快照，
再点即重做）、恢复自动分章。图片章页面图无法
拆分拼接，拆/并禁用并注明（可改名）；末章无
下一章合并禁用；单段章不可拆。
实现选修正层不改原始解析缓存：Books/<id>/
chapter-overrides.json 只存标题+原始章段引用
（不复制正文），chapters.json 原始分章不动，
恢复=删修正文件不必重解析；加载章节统一套
修正，阅读/搜索/听书/下载下标一致。修正存
原始章名+各章段数校验锚，原书替换/重解析后
对不上则整份失效回自动分章、目录栏明示可删
失效修正或重新修正覆盖，绝不硬套错位段引用。
修正恰回原始形态（改回原名、合并后按原界拆回
填原名）自动删文件回自动分章。持久化重启保留，
随书目录进备份（恢复摘要明示同书修正以备份
为准；旧备份无修正文件时覆盖恢复清本机修正）。
下标引用按原始段身份精确映射：阅读进度章+段
（切块保留）、书签、笔记（含章名更新）、听书
历史章+段；听书句下标在内容未变章保留（含只
改名/移下标），被拆/被并章句序已变无法精确
换算（句计划含过滤/韵律），保守回所在章开头、
段位置保留，确认框明示。下载记录：内容未变章
移下标+更新章名保留已下载，被拆/被并章删记录
释放钉住（共用音频键保留）、需重下不冒充整章
已下载；本书有排队/下载中章节时结构修正拦截
明示先取消。结构修正停本书朗读（含首页起播，
防旧坐标续章/记历史），改名不停。内嵌图按段
归属跟随拆分/合并。Wave91 +11 单测，总计约 533。
真机清单：TXT 误分章目录 ⋯ 改名后重启仍在、
恢复自动分章找回原名；长章选中间段拆分，新章
名默认（续）/自定义各验，拆分点前后书签与进度
各落正确半章；误拆两章合并正文无缺、下一章
标题消失，撤销上次修正回到合并前、再撤销重做
合并；已下载章拆分后该章变未下载、相邻已下载
章仍已下载，下载中拆分被拦截提示先取消；听书
历史在被拆章时续播回所在半章开头、段锚点正确；
导出备份后恢复，修正随书回来；图片章拆/并
禁用有说明、改名可用。

## D-133 设置页与首页同风格（2026-12-29）

srv 定：设置 UI 与首页风格一致（三版预览未选，
以首页为准）。首页配色抽为共用 HomeStyle
（浅奶油纸面 0.97/0.95/0.91、白透 0.75 卡片、
墨绿强调 0.13/0.42/0.33；深色深绿灰底、白透
0.08、亮绿强调；卡片圆角 14、页边距 16、段
间距 12），首页改读同一出口数值不变，设置页
同读，改一处两页同步不漂移。设置页弃 Form
平铺，改首页同构 ScrollView 卡片流：顶部阅读
概览卡与首页每日目标卡同构（进度环+今日目标
+藏书/在读/时长/已读一行小字），其下外观/
启动/在线听书/每日目标/WiFi/数据备份/格式
支持/数据与关于八张分组卡（图标+墨绿粗体
标题+白透圆角卡），格式标签改首页 chip 口径
（墨绿淡底，未验证仍橙底带 *），控件 tint
墨绿。原八段全部设置项、说明文案、入口与
行为保留：外观/方向分段、冷启动、合成配置
入口现值、后台播放、睡眠分钟/按章、目标
步进、WiFi 入口、备份导出导入、格式标签、
书库/缓存清除/字体/统计/最近阅读、版本连点
五次开发者模式（仅本次生命周期 D-129 不变）。
Wave92 +2 单测锁定共用数值，总计约 535。
真机清单：设置页与首页同底色同卡片同强调色
（浅/深各验，外观模式切换设置页当场跟随）；
顶部概览环与首页目标一致；八组设置项逐项
可改可进、说明文案齐；版本连点五次进开发者
模式、重启隐藏。

## D-134 设置说明收进 ⓘ（2026-12-29）

srv 定：选项说明全放到选项旁 ⓘ 里点击查看，
页面不平铺说明。设置页原 11 处平铺说明
（外观模式/屏幕方向动态文案、冷启动、后台
播放开/关动态文案、睡眠定时、每日目标计
时口径、WiFi 传书、数据备份、格式支持、
朗读音频缓存、数据存放）全部改为对应选项
标签旁 ⓘ 按钮，点击 popover 显示原文案；
动态说明随当前选项值切换。今日已读等状态
数据不是说明，仍平铺。WiFi/备份/版本行
ⓘ 在按钮外独立排布，点 ⓘ 不触发行动作、
不计版本连点。说明文案集中 SettingsInfoText
目录，Wave93 +2 单测锁定无空文案与后台播
放两态，总计约 537。真机清单：设置页无平
铺说明段落；逐项点 ⓘ 弹出对应说明；外观/
方向/后台播放切换后 ⓘ 文案随值变；点 WiFi/
备份 ⓘ 不打开页面；版本连点五次仍进开发者
模式。

## D-135 目录搜索章节标题 + 分卷分组（2026-12-29）

srv 定：目录页支持搜索目录；目录分卷时默认按卷
分组显示，卷可展开/收起，当前卷默认展开，搜索
跨卷。目录页签顶部加搜索框，输入即过滤章名
（只搜标题不搜正文，正文走全文搜索），口径同
全文搜索：大小写不敏感、简繁变体双向认（D-52）；
空格多关键词须全命中；纯数字词认章序（标题没
写章号也能按号找）；原始标题与显示标题（简繁+
正文替换后）任一命中即算，替换改名新旧名都搜
得到。命中片段在行标题高亮，搜索框右侧显示
找到章数与清除钮，无结果明示；搜索中隐藏章节
修正/下载整栏（整栏按当前章起算，过滤列表里
易误读），每行修正/下载入口保留；点结果行仍
goChapter 跳章并关目录。关目录清空搜索。
分卷：卷信息只在章标题「卷名 · 章名」前缀
（TXT 分章 D-49 卷分级，EPUB 等无卷层级标题
无此形态）。前缀带卷标记（第X卷/篇/集/部、
卷X、上/下卷、上/下部、Volume/Part/Book N）
即成卷；无标记同前缀连续 ≥3 章也成卷（纯副题
卷名）；无卷章节归无标题组平铺，无卷书目录与
旧版一致。卷头显示卷名/章数/当前卷标记，点按
展开收起；默认只展开当前章所在卷，手动展开集
本次打开内有效，关目录重置回当前卷展开。组内
行只显示章名（卷名在卷头）。搜索在原分组内
过滤跨卷，卷头保留、搜索中全展开，按卷名搜
可整卷命中；过滤后章数变少不丢分组。Wave94
+11 单测，总计约 548。真机清单：目录搜章名/
章号/简繁/多关键词即时过滤高亮、点结果跳章；
分卷书按卷分组当前卷展开、其它卷点开收起、
组内章名无卷名前缀；搜索跨卷两卷结果都在
卷头下；无卷书目录平铺不变；关目录重开搜索
清空、当前卷展开。

## D-136 后台播放位置实时记录（2026-12-29）

srv 报：后台播放被打断后重进位置不对，后台听
很多章停止后冷启动回到前面。查证旧处理三处断点：
①句级记录只挂 ReaderView.onChange 句下标——后台
scene 不活跃 SwiftUI 视图更新不保证执行，退回
首页阅读页销毁更无从记；首页快速朗读根本没有
句级记录，只有起播/跨章章首一条。②历史落盘
5 秒尾随合并，每记一句取消重排，停播后进程
挂起/被杀尾随任务永不执行。③书籍阅读进度
（currentChapter/段）只靠阅读页锚点 onChange/
离页保存，后台跨章不更新。冷启动优先取听书
历史、无历史取书籍进度，两处都是旧位置。
修：记录移 App 层 ListeningPositionRecorder
订阅播放器（同灵动岛 bind 口径），每句变化同步
记历史章+句+段并更新书籍进度（段未变不重复
写），播放器 play 带入句段映射；落盘改前沿
节流（距上次 ≥2 秒立即写，间隔内尾随合并），
暂停/停止/失败/进后台强制 flush。视图层旧记录
三处删除，单一记录源。Wave95 +2 单测，总计
约 550。真机清单：书内朗读进后台听跨 2 章，
锁屏停止后杀进程冷启动落当前章句；首页快速
朗读后台跨章同验；睡眠定时停后冷启动位置；
暂停后杀进程位置不回退。

## D-137 多音字拼音五调轻声（2026-12-29）

srv 纠正：中文五调 āáǎàa，轻声不标调。核现状：
旧版无调拼音其实能填能存（de 合法），但界面文案
只说带调、Azure sapi 注音发无调 de，轻声标记丢
失。修：PinyinTone 口径改五调——全元音
āáǎàa ēéěèe īíǐìi ōóǒòo ūúǔùu ǖǘǚǜü，
存储/显示轻声无调，sapi 轻声统一标数字调 5
（无调/0 调输入归一 5，de5 输入存 de）；编辑器
占位/说明/报错文案改五调并举轻声 de 例。导入
引擎换拼音文本轻声无调不变。Wave96 +4 单测，
总计约 554。真机清单：多音字填「的」de 能保存、
规则行显示 de；Azure 朗读「好的」轻声；填 de5
保存后显示 de。

## D-138 已缓存音频重启进度探盘（2026-12-29）

srv 问：已缓存音频只在本生命周期有效吗，重启后
缓存进度为什么从 1 开始。查证：落盘缓存跨重启
有效（Application Support/TTSAudio，保留天数默认
7 天，整章下载钉住豁免），synthesizeOnce 先查
落盘才联网。断点在进度统计口径：cacheProgress
只数内存 audioCache 下标，重启后内存为空，窗口
句全排进合成队列（最多 2 并行），任务逐个跑到
synthesizeOnce 才命中磁盘进内存，进度从 1 慢慢
涨，看起来像重新合成。修：补缓存先探盘
（TTSAudioCache.isAvailable 与 load 同口径只探
不读：钉住豁免天数/过期，未钉住 0 天/超期/空
文件不认），探中句记 diskCachedIndices 计入
进度且不排合成队列，播到该句 audioData 直接
load，load 落空摘记账落回合成。有效已缓存 =
内存 ∪ 探盘，进度/最后一句提醒/降级恢复判定/
合成中状态同口径；模拟断网落盘不读（D-122）
探盘不计、盘上句照排模拟失败链。换设置/换章
clearCache 清探盘记账按新上下文重探；未探中
不记账，整章下载并发落盘后续探盘能认。Wave97
+4 单测，总计约 558。真机清单：朗读等缓存满
窗口后杀进程重启同章朗读，进度应直接接近满
格不从 1 涨；飞行模式重启朗读已缓存句可播；
模拟断网链不变。

## D-139 正音量播放端增益（2026-12-29）

srv 截图问音量 +100% 在线合成是否生效。查链：
滑杆→volume→pushSettings→指纹含 volume 清
缓存→SSML prosody volume="+100%"/导入配置
+100% 参数/缓存键含 volume，全通。断点在引擎
上限：Azure/Edge SSML volume 绝对值 0...100、
默认即 100，相对 +100% 钳到上限与 +0% 同响；
离线 utterance.volume 同样钳 1.0。正音量此前
实际不生效，负值有效。修：音量 >0 播放前
AudioGain 把合成音频解码 PCM 增益（+50%=1.5
倍、+100%=2 倍振幅，tanh 软限幅防削波）编码
WAV 播放；落盘缓存仍引擎原音不重复增益，解码
失败回原音频不丢句。音量 <=0 不走增益，负值
仍引擎降低旧口径。边界：导入服务若本身真放大
正音量（非 Azure/Edge 上限口径）会与播放增益
叠加；离线引擎正音量仍钳 1.0 不放大（系统
合成器无增益口）。Wave98 +4 单测，总计约 562。
真机清单：同一句音量 0/+50%/+100% 对比逐档
变响不破音；负值仍变小；换音量后续句生效。

## D-140 后台断网重试/提醒/降级链修复（2026-12-29）

srv 反馈：后台语音经常断，没有在缓存最后一句
混音提示，而是直接停一会再提示网络恢复；设计
本应提前缓存到目标、失败自动重试、间隔重置
重试、播到缓存最后一句才提示，避免频繁提示。
查证三处断点：(1) 预缓存合成入口内有 3 次尝试
退避（0.5/1.5s），整轮失败后 failedIndices
永久记账，refillCache 永不重排——窗口不再补，
只能等播到该句 audioData 再整轮重试（单请求
超时 20-30s×3 次），这就是直接停一会；后台
无声还可能被系统挂起。(2) 降级/提醒判定用
全局 lastSynthesisRetryable，其它句一次成功或
配置类失败即覆盖，播到失败句时判定失真，可
能不提醒、甚至不降级直接 failed 停播。(3) 提醒
守望只认下一句已失败记账，合成挂起无结果时
不提醒，句末直接进静默等待。
修：失败逐句记账（网络类/时刻/轮次）；网络类
失败句间隔重置重试（5/10/20/30s 封顶，守望
每秒到时 refillCache 重排补满提前缓存目标，
配置类不重置）；提醒改近句末口径（最后一句
缓存、剩余<=6s、下一句未缓存且网络问题已证
实——失败记账或合成挂起>=8s——才混音，句还
长先重试补上不提示）；播到未缓存句已证实网络
类失败 0 等待直接降级本地，连续边界合成中只
等 3s 宽限超时先本地接读任务后台继续，冷启
动/跳句首句与试听不限时；降级判定逐句口径；
探活不再无条件清记账，统一走间隔重置补满窗
口后混音恢复、下一句在线不重复。Wave99 +4
单测，总计约 566。真机清单：后台朗读断网，
缓存句继续播、最后一句缓存临近句末混音提示、
下一句本地接读不长静默；断网期间不频繁提示；
恢复网络后间隔重试补满窗口、混音提示、下一句
在线；短暂波动在缓存句内恢复则无提示无降级。

## D-141 Siri 通知播报中断自动恢复（2026-12-29）

srv 反馈：Siri 通知播报会打断现在的朗读。查旧
中断处理（D-40）：began 时暂停记账，ended 只认
系统 shouldResume 提示才续播。断点：shouldResume
只是提示、短播报 ended 常不带该标记，不带就一直
停在暂停态；且 configureAudioSession/resume 全吞
失败（try?、play() 返回值不看），会话重激活失败
时 state 置 playing 假播放无声、播放循环不推进；
中断期间用户手动暂停不记账，ended 还会擅自续；
离线合成器本句被系统取消（didCancel）直接放行
播放循环跳过本句剩余，在线播放器 finish
successfully=false 同理；委托回调不认身份，跳句/
停止后旧播放器迟到回调可放行新句等待。
修：AudioInterruptionPolicy 纯判定——中断前在播、
期间用户没手动暂停、其它非混音音频没占用时
ended 自动恢复（带 shouldResume 不限时长；不带
只认 <=180 秒短中断，长中断按其它音频接管不
抢播）；其它音频仍在播挂起延迟恢复，等
silenceSecondaryAudioHint 结束通知再续；恢复
有限次间隔重试（0/0.6/1.5/3 秒），全失败保持
暂停态可手动续；pause() 中断期间记手动暂停取消
自动恢复；暂停期间本句被取消不推进，resume
重读本句（离线重说、在线回句首）；委托回调认
当前播放器/utterance 身份。未证实：srv 设备上
Siri 播报 ended 实际带不带 shouldResume 无日志，
本修覆盖带/不带两分支，真机清单判别。Wave100
+4 单测，总计约 570。真机清单：朗读中 Siri
播报通知，播报完自动续读本句不跳句；来电接听
挂断后自动续；中断期间手动暂停，播报完不擅自
续；离线引擎朗读中播报打断后重读本句。

## D-142 降级恢复全链审计（2026-12-29）

srv 反馈：网络明明好，切离线后却离恢复在线
很远。重审计降级/恢复全链，五处断点：
1. 探活任务自退不清理句柄：宣布恢复/代际
作废后任务结束但 fallbackProbeTask 非空，
startFallbackProbe 被永久挡住；宣布后跳句
到未缓存句，恢复宣布不消费、探活已死，
再也起不了探活。
2. 恢复判定整窗全满：本地朗读推进使窗口
滑动，整窗全满是追赶目标；单句慢/失败
成洞，窗口永远差一句，网络已好也不恢复。
3. 提前缓存关（目标 0）或目标不大于当前
句长：规划窗口只含当前句，下一句永不排
合成，降级后永不探活。
4. 已播过句占合成队列：本地推进快，旧
队列 FIFO 先合成已过句，恢复窗口句排后。
5. 非网络类失败成洞永不重置：仅 WiFi
合成被拦记非可重试，回到 WiFi 失败句
仍被排除；服务端一时 400 同理卡整窗。
修：探活带令牌自退清理句柄、跳句作废
宣布并重起探活；恢复改连续缓冲口径
（下一句起连续缓存达 min(目标-当前句长,
500) 字即恢复，连续段后洞不卡，恢复后
在线补缓存继续按设置目标）；降级中补
缓存至少排到下一句；补缓存先清已过句
排队；仅 WiFi 被拦改记可重试暂态，
非网络类失败降级中 60 秒间隔重置探活。
Wave101 +3 单测，总计约 573。真机清单：
断网降级后恢复网络，连续缓存约 500 字
内混音恢复下一句在线；提前缓存关时
降级也能恢复；降级中跳句后仍能恢复；
仅 WiFi 开、蜂窝降级、回 WiFi 自动恢复。

## D-143 调试日志面包屑（2026-12-30）

srv 反馈：听书明明还有缓存却提示网络异常，
提示完停一下没用离线语音又继续在线。审计
可能链（未证实，需日志判别）：提醒判定只看
下一句未缓存 + 窗口内任一网络类失败记账
（>=下一句）或下一句合成挂起 >=8 秒——
窗口后面句已缓存、进度显示有缓存时，下一句
一个洞即可触发提醒；随后边界等待（连续边界
3 秒宽限）内失败句到间隔重置重排并合成成功，
或挂起合成迟到成功，即停顿一下继续在线、
不降级。探盘命中但播时 load 落空、设置变更
清缓存、网络路径切换也是同形候选。
修（只加观测不改判定）：DebugLog 调试日志，
开发者模式可开关（持久化，跨重启复现）、
可导出 .log 文件、可清空，文件封顶约 5MB
轮转保留尾部。面包屑覆盖：起播/暂停/恢复/
停止/跳句/句始句终/委托回调、补缓存窗口与
内存/探盘/失败/合成中/排队集合快照（区间串，
洞可见）、探盘命中、合成排队/尝试/重试退避/
请求/HTTP 状态/失败分类与轮次/间隔重置、
边界等待入口与出口原因（内存命中/落盘命中/
load 落空/失败记账/超时/跳句）、提醒近句末
评估与触发快照、降级进入/探活评估/恢复宣布
与消费、混音提醒、中断开始/结束判定输入/
延迟与恢复重试、网络路径变化、App 启动与
前后台。只记下标/集合/分类/耗时，不记正文、
书名、密钥、导入配置内容与请求头；缓存键
只留 8 位前缀。关日志时 autoclosure 不拼串。
Wave102 +5 单测，总计约 578。真机清单：
开发者模式开日志，复现后导出，核提醒触发行
nextCached 与失败集合、边界等待出口原因。

## D-144 AirPods 路由暂停/恢复（2026-12-30）

srv 追加：AirPods 听书取下一只自动暂停、
两只都戴上恢复。审计：旧实现无路由变化处理，
耳机断开后改走扬声器继续播。Apple 口径入耳
检测取下一只暂停、戴回恢复、两只都取下停止
不恢复；信号到 app 的形态（远程暂停/播放
命令、oldDeviceUnavailable、routeConfiguration
Change 声道变化）未真机证，全部记面包屑判别。
修：AudioRoutePolicy 纯判定——私密输出消失
（oldDeviceUnavailable）暂停等重连；蓝牙声道
2→1（疑似单耳）暂停；新设备私密输出回来或
声道 1→2 恢复；手动暂停/停止取消等待，远程
暂停保留等待（可能是入耳检测）。路由事件全
记 reason/前后端口与声道/action。Wave103
+4 单测，总计约 582。真机清单：双耳朗读取
下一只应暂停、戴回恢复；两只都取下暂停不走
扬声器；手动暂停后戴回不擅自续；日志 route
行核信号形态。

## D-145 AirPods 路由真机日志定案（2026-12-30）

srv 导出调试日志（0.11.12(29)，iOS 27.3.1）：
21:49:14 reason=1 Speaker→BluetoothA2DP
Output(ch=2) 戴上；21:49:28.197 reason=2
BluetoothA2DPOutput(ch=2)→Speaker 取下，
action=none，紧跟 interrupt began 才暂停；
21:49:29.990 reason=1 Speaker→Bluetooth
A2DPOutput(ch=2) 戴回，action=none awaiting
=false，21:49:32 靠手动 resume。全程无
reason=8、无声道 2→1，声道恒 2。根因：
isPrivateOutput 匹配表写 BluetoothA2DP，
AVAudioSession.Port.bluetoothA2DP 原始值实为
BluetoothA2DPOutput，私密输出永远判否，
D-144 暂停/恢复全失效，Wave103 单测用了
同一错误原始值故未拦住。修：匹配表改
BluetoothA2DPOutput；中断先到已暂停、路由
后到时凭中断前在播记账仍记等待重连，并
取消中断自动恢复（恢复归路由管），中断
ended 时耳机已回来才补续、没回来不走扬
声器；手动暂停不记等待口径不变。Wave104
+3 单测（真机原始值/日志序列/中断竞态），
总计约 585。真机清单：朗读取下耳机应自动
暂停不走扬声器、戴回自动恢复不需手动；
手动暂停后摘戴不擅自续；日志 route 行
action 应为 pauseAwaitReconnect/resume。

## D-146 正音量增益变色破音：tanh 整形改前瞻限幅（2026-12-30）

srv 反馈：在线合成放大音量声音变色、轻微
破音。根因在 D-139 的 tanh(sample*gain)：
这是全波形整形不是限幅——0.3 样本 x2 线性
应 0.6，tanh 给 0.537；0.5 应 1.0 给 0.762；
0.4 应 0.8 给 0.664。语音峰值常在 0.5...0.9，
每个周期峰部都被压扁，增益比在一个周期内
从近 2 掉到约 0.95，产生奇次谐波，即变色/
轻微破音；增益越大压得越狠。修：前瞻限幅
器（AudioGainPolicy.limited）——峰值包络反向
扫描，未来峰值影响按 4ms 时间常数向前衰减，
增益在峰值到达前平滑降到 ceiling/包络
（ceiling 0.92，约 -0.7dBFS 留峰间过冲余量）；
峰后增益 120ms 时间常数释放回升防抽吸；
增益恒 <= 目标，输出峰值恒 <= ceiling 无硬
削波（浮点舍入兜底钳制）。阈下严格线性：
峰值 0.4 正弦 x2 逐样本恰 2 倍。持续大信号
（峰值 0.8 正弦）增益一个周期内 1.150...
1.167 只变 1.4%，降的是整体增益不压波形。
多声道 linked 共用增益曲线不偏声像。代价
明示：已很响的句子峰值贴天花板，实际响度
增幅小于滑杆倍数（限幅本义），安静句/句内
安静段仍吃满增益。Wave105 +4 单测（阈下
严格线性/峰值限幅邻近小信号线性与释放/
声道 linked/持续大信号增益恒定），Wave98
旧 tanh 断言同步改限幅口径，总计约 589。
真机清单：同一句音量 0/+50%/+100% 对比，
逐档变响且不变色不破音；响句 +100% 不刺耳。

## D-147 听书页音色列表可手动折叠（2026-12-30）

srv 截图：Read Aloud 14 个音色在听书页基本区
平铺占满一屏，语速/音调/音量被推到屏外。
导入配置音色列表与离线系统音色列表同形，
统一加折叠头（VoiceListCollapsePolicy）：折叠
时一行显「音色 + 当前音色 · N 个 + 箭头」，
点按展开选音色/星标收藏，再点按手动折叠；
选中不自动折叠（可连续收藏多个）。默认口径：
音色 >3 默认折叠，<=3 默认展开省一次点击；
手动状态只记本次页面生命周期不落盘，每次进
听书页长列表不占屏。离线未选音色折叠头显
「系统中文默认」，与实际合成口径一致；导入
配置当前音色按 effectiveVoiceName（未选=首个）
显示。语速/音调/音量滑杆、试听、导出在折叠
区外始终可见。Azure 音色本就是选择页
（VoicePickerView）不平铺，不动。Wave106
+4 单测（多音色默认折叠/少音色默认展开/
手动覆盖默认/摘要显当前），总计约 593。
真机清单：14 音色配置进听书页只显当前一行、
语速滑杆同屏可见；点展开选音色/星标收藏
生效、再点折叠；离线引擎同验；少音色配置
默认展开。

## D-148 设置页滑动卡顿（2026-12-30）

srv：设置页划动有卡顿感。查证无阴影/模糊/
材质（卡片白透纯色），卡顿源在重绘与主线程
同步活：①设置页 @EnvironmentObject 订阅播放器，
朗读中逐句下标/缓存进度每次发布整页 body
重绘（设置页只调播放器方法不读其状态）；
②body 内每次重绘查 Keychain（SecItem IPC）
判 Azure 密钥有无；③ScrollView+VStack 非懒
加载，屏外卡片（格式标签云 FlowLayout 测量、
分段/开关等 UIKit 控件）全进层级；④打开页
onAppear 同步递归扫书库目录+枚举缓存目录
（可达上千文件）堵主线程。修法：播放器改
TTSPlayerReference 弱引用环境注入不订阅；
密钥有无查一次缓存、听书页关闭时刷新；
VStack 改 LazyVStack 只布局可见卡片；扫盘
抽 nonisolated 纯函数后台算回填（清除/导入
后同口径）。Wave107 +3 单测（弱引用不延长
生命周期/默认空/扫盘只计普通文件），总计
约 596。真机清单：朗读中开设置页上下划
不顿；停读划同样顺；书库/缓存数字稍后
回填正确；听书页填密钥返回显已填。

## D-149 孤立短句洞双提示（2026-12-30）

srv 导出调试日志（22:01，1855 行）定案
「有缓存却提示网络异常」：第 636 章 95 句
探盘命中 93 句，唯 idx64（2 字）与 idx83
（4 字）导入配置确定性返回空音频、分类可
重试，12 分钟重试 11 轮，暂停/后台也不停；
播到 63 句（65-94 全缓存、进度 30/32）仍
混音提示网络异常，64 句离线读完立刻又提
示网络恢复、65 句在线——双提示纯噪音，
网络本身无异常（其余句合成全成功）。
修法：孤立短句洞（下一句未缓存、再下一句
已缓存、洞句 <=20 字）静默离线不提示，没
发过降级提醒就不发恢复提醒（成对口径）；
真见底/洞句长仍原口径提醒。失败重置退避
后段拉长 60/120/300 秒封顶（原 30 封顶）；
暂停时重置守望停摆不锤请求，恢复播放主
动 refill 补到期重置。日志另见：21:54 调
合成设置滑杆 2 秒内 16 次 synthesisChanged
清缓存取消合成重排全章（未修，记账：滑杆
拖动应防抖/松手再生效）；耳机段与前份日志
同源，路由修复已在本地批 f365cce。
Wave108 +3 单测，总计约 599。真机清单：
同章播到 64 句无双提示、离线读完 65 在线；
真断网见底仍提示+恢复提示成对；暂停久置
日志无失败句反复请求、恢复后补重试。

## D-150 全屏定位当前句+纯标点句剔除（2026-12-30）

srv 截图两项。其一：全屏听书右上角书本图标
点击不能直接定位当前朗读句。查证：图标旧实现
只 dismiss，落点是进全屏前的阅读位置；滚动/
点按模式本无朗读跟随（跟随只有卷页 D-68），
跨章续播后阅读章与朗读章不同，首页全屏更只
回首页。修法：FullscreenListeningView 加
onLocate，宿主收起 cover 后（onDismiss）定位：
书内按朗读章+句计划实时段下标切章/锚点/卷页
锚点/滚动请求令牌一并写（D-103 口径），当前句
蓝底高亮本就按句文本匹配、落段即见，只定位
不重播朗读不中断；首页全屏进书定位，段锚点
取播放器实时段下标优先于听书历史旧锚点，
续播定位补滚动请求令牌防锚点同值不滚。
其二：洞句 srv 截图证实是单独一行省略号
「……」。分句两路径（韵律/普通）都把它成句
送引擎，导入配置确定性空音频成洞。修法：
SpeakableTextPolicy（含字母或数字才可合成），
ChapterSentencePlanner 收口剔除纯标点/符号句，
其句后停顿并入前句取较大，章首纯标点直接丢；
不请求引擎、不成洞，D-149 静默口径保留兜底
其它确定性失败。句下标因剔除前移，旧听书
历史句位可能差数句，段锚点/摘录定位兜底。
Wave109 +5 单测，总计约 604。真机清单：
全屏朗读中点右上角落当前句段且蓝底高亮、
跨章续播后点定位切到朗读章、首页全屏点
定位进书落当前句、朗读不中断不重播；
含「……」单独成段的章播过该处无提示无离线
短句、前后句停顿正常。

## D-151 手动恢复强制重试在线+手动回读复用落盘（2026-12-30）

srv 两项。其一：网络原因降级本地语音后手动
暂停、再播放，不尝试在线合成。查证链：失败句
退避后段最长 300 秒（D-149），手动恢复只做
普通 refill，未到期失败句仍被排除在合成队列
外（indicesNeedingSynthesis 排除 failed），下一
句是失败洞时 recoveryReady 永不就绪，网络已
好也长时间本地；且降级探活暂停期间仍每 3 秒
refill，绕过 D-149 暂停停摆口径。修法：降级中
手动恢复播放（中断自动恢复除外）当前句起网络
类失败句立即摘记账重排（轮次保留、再失败退避
继续拉长）、清边界超时记账、确保探活在跑；
探活暂停时停摆不 refill，任务保活。其二：已
朗读句手动回读是否复用落盘。查证在线状态复用：
跳句/从此处朗读后 refill 窗口从目标句起探盘
（D-138），播时 audioData load 落盘，合成入口
synthesizeOnce 也先 load；键=合成指纹（音色/
语速/音调/音量/风格/silence/区域/对话音色/
命中读音规则，.nrs 为配置指纹+实际用到的设置）
+句文本，改指纹字段或句计划文本即不命中（防
串音口径）；load 更新访问时间续命保留天数，
启动 prune 按天数+容量 LRU 清理，保留 0 天不
存不读（下载钉住豁免）。缺口：降级状态手动指定
到已缓存句仍读本地不看落盘，暂停中跳句取消回
调误记 resume 重读旧句。修法：手动指定句（跳句
目标/手动开始首句，自动续章不算）已缓存时播
缓存音频，期间探活接上宣布恢复；连续后续缓存
句仍走探活口径不跳音色；跳句清暂停取消记账、
回调带 pendingJump 守卫。Wave110 +4 单测，总计
约 608。真机清单：降级本地后暂停、恢复网络、
播放应立即尝试在线（日志 resume_force_retry）、
连续缓存够缓冲提示恢复下一句在线；暂停久置无
失败句请求；降级中上一句/从此处朗读回已读句
播在线缓存音（日志 manual_cached_replay）；
在线状态回读已读句不发合成请求（日志
probe_hit/audio_disk_hit）；暂停中跳句后播放
从目标句读不重读旧句。

## D-152 目录进页定位当前章+回当前章浮钮（2026-12-31）

srv：进目录默认展开当前卷是对的，但没自动定位
到当前章；滑动查看章节后要能一键返回当前章
目录行（不是跳当前章内容）。查证：tocGroupedList
是裸 List 无 ScrollViewReader、无行 id，打开停在
顶部，当前卷展开了也要在卷内划找当前章。修法：
TOCLocatePolicy 纯判定（行 id、定位前展开集、
浮钮显隐）+ 视图消费。列表套 ScrollViewReader，
每行 id=toc-chapter-<index>；onAppear（进目录/
切回目录页签/清搜索回完整目录）无动画 scrollTo
当前章行居中，搜索中不定位（进搜索重建列表不
拽搜索结果）；当前章行 onAppear/onDisappear 记账
可视性，划出可视区右下浮「回到当前章」胶囊钮，
点按先确保当前卷展开（手动收起过补入展开集，
其余卷状态不动，未手动操作过 nil 不钉手动集）
再令牌触发动画滚回目录行——只滚目录，不跳
正文、不关目录；搜索中浮钮不显。打开目录先按
当前行可见记账防浮钮在定位完成前闪现。Wave111
+4 单测，总计约 612。真机清单：深章进目录直接
停当前章行居中（紧凑高/上拉大高同验）；划走后
浮钮出现、点按动画滚回当前章行且不跳正文；
手动收起当前卷后点浮钮自动展开并定位；搜索
章节时无浮钮、清搜索回完整目录自动定位当前章；
无卷书进目录同样定位。

## D-153 长按选字菜单点外取消（2026-12-31）

srv 真机：长按选文菜单点菜单外区域不消失，
想取消没后悔药，只能选一个功能按钮，不对。
查证：选字工具条层（D-119）只有工具条本体，
无点外捕获层——Aa 面板（D-116）、悬浮球面板、
首页快听展开都有点外收起，目录/睡眠/布局/
多音字是系统 sheet、「更多」是系统 Menu、
设置 ⓘ 是系统 popover，均由系统收，唯独选字
工具条缺；且正文点按 simultaneous 手势照常
翻页/显隐菜单，选区高亮残留。修法：
SelectionToolbarPolicy 纯判定 captureHole（选区
外扩 28pt 拖柄余量夹屏，零矩形无洞全屏捕获）+
captureStrips（全屏减洞四条）；工具条层捕获条
在工具条之下，条上点按/拖动只收工具条清选区、
触摸被吞不翻页不触发正文，洞内放行拖柄调
选区照常；performTap 与卷页 onCenterTap 加
dismiss-only 兜底（洞内点选区文字只取消）；
dismissSelectionToolbar 统一收尾，换章一并清
选区（旧只收工具条高亮残留）。悬浮球 z100
全局最上层口径不变（D-127）。Wave112 +4 单测，
总计约 616。真机清单：长按出菜单点菜单外
任意处菜单消失选区清除、不翻页不显隐菜单；
拖动菜单外同样取消；拖选区拖柄仍可调选区、
菜单跟随；菜单按钮/划线样式/更多子菜单照常；
卷页与滚动模式同验；菜单开时点悬浮球照常。

## D-154 Siri 播报恢复根治+通知混音开关（2026-12-31）

srv 真机：Siri 语音播报时朗读暂停不能自动
恢复（D-141 修后仍复现）；另加开关支持通知
混音播放朗读不暂停。重查中断恢复链，三处
断点：1. 嵌套/重复 began 覆盖记账——第二次
began 时 state 已是中断暂停态，旧实现覆盖
wasPlaying=false 并重置 userPaused/开始时刻，
ended 判定恒不恢复。2. 远程 pause 误记手动
暂停——Siri 播报/入耳检测常以远程 pause
命令打断 Now Playing，pause() 一律记
userPausedDuringInterruption，ended 被自己记
的账挡住。3. 延迟恢复无看门狗——ended 时
其它音频提示位未消挂起 deferred，只等
silenceSecondaryAudioHint 结束通知，漏发/
形态不同永久挂起。修：mergeBegan 保留首次
记账；远程暂停不取消自动恢复（应用内手动
暂停仍取消）；延迟恢复 2 秒轮询提示位，
消失即恢复、120 秒超时放弃不抢播；恢复
重试延至 0/0.6/1.5/3/6 秒，已在播视为
达成清记账。面包屑新增 nested/mix/
remote_pause_keeps_auto_resume/
deferred_watchdog_*，下次日志可判别命中哪路。
通知混音开关 notificationMixPlayback（听书页
基本区，默认关，旧 JSON 缺字段回默认）：开=
会话 mixWithOthers+duckOthers（优先于独占
音频），中断 began 不暂停、朗读降音量至 1/4
与播报混音，ended/secondary 提示结束恢复
音量；会话重激活失败回落暂停+ended 自动
恢复不假装混音；播报中换句新播放器音量
同吃降音量口径，睡眠淡出叠加。离线合成器
无逐句音量调节，混音时靠会话 duckOthers，
不降本句音量（明示）。未证实：srv 设备 Siri
播报实际走中断/远程暂停/secondary 提示哪
一路无日志，本修三路全覆盖，真机判别。
Wave113 +5 单测，总计约 621。真机清单：
混音关朗读中 Siri 播报，播报完自动续读
不跳句；中断期间应用内手动暂停不擅自续；
混音开播报时朗读不暂停音量降低、播报完
恢复；混音开朗读中切换开关立即生效；
来电挂断自动续口径不变。

## D-155 冷启动首句合成挂起限时降级（2026-12-31）

srv 20:40 调试日志（0.11.14(31)，23 行）定案：
日志 20:40:01 刚开启、20:40:35 导出，全程无
Siri 中断/混音/耳机路由/降级事件——播放根本
没起来：第 650 章首句 state=synthesizing，
inFlight=[0-1]，用户 20:40:09–15 反复暂停/
恢复/停止，idx0/1 attempt=3 被取消时单次尝试
已耗时 35.7/33.0 秒（蜂窝 isWiFi=false，导入
配置第 1 步挂起）；20:40:23 重启朗读首句仍
audio_wait_start waitLimit=none。根因：D-140
冷启动/跳句首句不限时等合成，单请求超时
20 秒×3 次重试可静默逾分钟，无降级出口。
修法：非连续边界等待上限 12 秒，超时走既有
boundaryTimedOut→enter_offline 本地接读，合成
任务后台继续补缓存、探活连续缓冲够恢复在线
（与连续边界 3 秒同链）；试听仍不限时不降级，
已证实网络失败仍 0 等待。代价：慢但 12 秒后
会成功的首句先本地读数句再恢复在线。
Wave99 边界断言同步改口径。真机清单：蜂窝
冷启动朗读合成慢时 12 秒内本地接读不永久
「合成中」，网络恢复后混音提示回在线；正常
网络首句在线直读不变；试听慢合成仍等结果。

## D-156 慢合成提醒一次不逐句重复（2026-12-31）

srv 20:43 日志（271 行，上一份 23 行的延续，
0.11.14(31)）证据：仍无 interrupt/route/mix
事件，Siri 恢复与混音开关本日志判别不了；
20:42:35 一条 [remote] pause_command 暂停离线
idx13 后无恢复，来源（手动/耳机/Siri）日志
分不出，不猜。合成源蜂窝下极慢：单句
9–41 秒、多次 20 秒超时，冷启动首句等
33.3 秒（D-155 已修 12 秒限时），idx7 临近
句末混音提示网络不稳定，idx8 边界等 2.9 秒
迟到成功继续在线，idx8 又提示一次，idx9
边界超时降级本地 idx9–13，探活每轮
nextCached=false 永不就绪——合成慢于本地
朗读、下一句始终补不上，恢复判定本身无误。
真问题：同一慢合成逐句重复提示。修法：
warnEpisodeActive 占用，提醒一次后直到观察到
下一句已缓存才重新武装；降级/恢复成对提示
口径不变。Wave114 +2 单测。真机清单：慢合成
连续多句只提示一次；补上缓存后再慢可再提示；
真降级恢复提示成对不变。

## D-157 降级状态文案可点立即重试（2026-12-31）

srv 截图（首页悬浮球面板「本地语音（网络
恢复后自动切回）」）要求：点击立即尝试网络
恢复，不被动等自动切回。旧文案只是状态
文本，降级后只能等探活轮询/退避到期，或
手动暂停再播放触发 D-151 强制重试。
修法：强制重试抽共用 `forceOnlineRetry`
（摘当前句起网络类失败记账、清边界超时、
补缓存、确保探活在跑，轮次保留），手动
恢复（source=resume）与状态文案点按
（source=tap，日志 resume_force_retry 同行
判别）同口径；`retryOnlineNow()` 未降级/
离线引擎/试听不发起，暂停中点按也放行
（探活暂停停摆，恢复播放接上）。各处状态
显示同口径共用 `FallbackRetryStatusView`：
首页悬浮球面板、书内悬浮球面板（高度估算
降级 +20 不裁切）、全屏听书进度区、听书
配置页状态行；文案「本地语音（网络恢复后
自动切回）· 点此立即重试」整句可点下划线
加重试图标，未降级不显示不占位。
Wave115 +3 单测。真机清单：降级后点状态
文案立即发起合成（日志 source=tap），连续
缓冲够提示恢复、下一句在线；四处同验；
未降级无此行。

## D-158 合成队列句序优先（2026-12-31）

srv 调试日志（0.11.14(31)，20:40-20:50，
949 行）定案：蜂窝下导入配置单句合成
9-41 秒、多次 20 秒超时，idx9 降级本地，
探活恢复不就绪是合成追不上本地朗读，
判定无误。20:47:33 网络切 WiFi 后合成
1.5-3 秒一句，33-53 句迅速缓存，但强制
重试的 idx32 后追加进合成队列、FIFO 排在
45 句之后，cur31-32 仍本地读，恢复宣布
拖到 20:47:58 cur34。修法：refillCache
补队列后恒按下标升序重排
（prioritizedPendingQueue），离当前句最近
先合成，重置/强制重试的近句不被远处句
占用带宽。Wave116 +3 单测。真机清单：
降级后恢复网络，近句先补、恢复提示不
拖延；整章预缓存顺序不变。

## D-159 跨章续读上移 App 层/章末耳机续播（2026-12-31）

srv 完整日志（0.11.14(31)，20:40-20:54，
1262 行）定案：停止来源是第 651 章 71 句
20:52:18 自然播完（chapter_natural_finish）
后未续下一章——全程无中断结束、无远程
停止、无路由事件、无合成错误；耳机 play
20:53:27 确实到达（remote play_command），
但 resume_request state=idle，resume 只认
paused，命令到达也无动作；20:53:59 srv
应用内手动重播本章，耳机暂停/恢复随即
正常（20:54:14/15）。未续章根因：跨章
回调挂 ReaderView，onDisappear 作废 token
（D-46 旧口径「离开阅读页不自动跨章」），
退首页/后台听完整章即停；判定静默 return
无面包屑，日志判别不了停因。修法：
ContinuousChapterCoordinator 绑 App 层
（同 D-136 记录器形态），阅读页/首页起播
后 arm 登记书/章/按章睡眠剩余，章末判定
恒记 chapter_continue_decision 面包屑，
等待章节停顿后后台加载下一章同口径建
句计划续播并重新武装；阅读页在场经
currentChapterIndex 变化同步翻章+段映射。
章末停住（连续关/按章睡眠到章/最后一章）
保留武装：远程 play/toggle 经
RemoteResumePolicy 判定，idle+身份保留
续下一章（最后一章重播本章），手动停止
清身份不响应。Now Playing 章末不清信息
（旧实现 idle 即清，远程身份靠系统残留
投递不可靠）、playbackState 此前从未设置
一并补 playing/paused/stopped。Wave117
+4 单测。真机清单：退首页/锁屏听完整章
自动续下一章；阅读页在场续章同步翻章；
章末停住后耳机按压续下一章；手动停止后
耳机不擅自起播；按章睡眠到章停、耳机
可再续；日志看 chapter_continue_decision。

## D-160 停止后恢复位置（2026-12-31）

srv 报：停止朗读后恢复位置不对。查停止/恢复
全链：位置记录本身没坏——记录器逐句落历史
（章+句+段），首页快速朗读按历史恢复是对的；
断在阅读页恢复入口。待播句位 pendingResume
Sentence 只在冷启动定位时写入、点球用一次即
清，手动停止 stopPlayback 不捕获当前句，悬浮
球/书内全屏/听书页三个闲置播放入口各写
pending ?? 0，停止后重播恒回章首。首页全屏
onPlay 只认暂停续播，全屏内停止后点播放
idle 无动作。修法：ListeningPositionPolicy
.resumeSentence 待播优先、无待播回落听书历史
同书同章句位（不经阅读页的停止入口如听书页
直接停止由此覆盖）、历史别章/别书不套用回
章首；stopPlayback 停之前捕获本书当前阅读章
当前句作待播（结构修正停播后调用方显式清，
不受影响）；三入口统一 playFromResumeSentence；
首页全屏 idle 点播放按历史最新一条
startQuickListen 恢复。Wave118 +4 单测。
真机清单：章中停止后点球从停止句恢复不回
章首；听书页停止后「朗读本章」从停止句恢复；
全屏停止后点播放恢复；首页全屏停止后点播放
恢复；停止后翻到别章点球从该章章首、翻回
原章仍恢复停止句。
