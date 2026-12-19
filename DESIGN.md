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

## 待 srv 定

1. 产品名（暂定「书房」）与 bundle ID（暂定 `com.novelreader.app`）。
2. GitHub 仓库账号与仓库名（本地源码已就绪，建仓/推送等指令）。
3. CI 出包路线（GitHub Actions 无签名先行；签名 IPA 用哪条额度线）。
4. Azure 区域与音色默认值是否按原型（eastasia / 晓晓）。
