# 第三波子任务 D 调研：DjVu TXTz 的 BZZ 解码与 RAR 压缩解码可行性

日期：2026-12-19。范围：只调研+结论，不写解码器。现状依据：DESIGN.md D-14/D-16、
`Sources/Parsers/ParsersWave2.swift` 中 `RARParser`（压缩条目抛
「RAR 压缩暂不支持（仅支持 stored 不压缩条目；可先解压后打包为 CBZ）」）与
`DJVUParser`（TXTz 抛「该 DJVU 文本层为 TXTz（BZZ 压缩），暂不支持（仅支持
TXTa 未压缩文本层）」；无文本层抛「DJVU 无文本层（纯图像，页面图像不渲染）」；
设置页文案「CBR/RAR（仅不压缩条目）· CHM（仅未压缩段）· DJVU（仅未压缩文本层）」）。

## 结论摘要

| 项 | 可做？ | 路线 | 量级（估计） | 主要缺口/风险 |
|---|---|---|---|---|
| BZZ（TXTz） | **可做，下一波首选** | 按 DjVu v3 公开规格附录 clean-room 自写 Swift 解码器，不抄 DjVuLibre 源码 | 约 400–700 行（含 ZP 概率表）+ 测试向量 | 规格有已知勘误，必须用 DjVuLibre 工具作黑盒 oracle 对照验证；无真实 TXTz 样本则不能宣称验证完成 |
| RAR5 压缩 | 有条件可做 | 自写只能参照 BSD 许可的 libarchive 行为/既有 clean-room 笔记（官方无压缩规格）；或引入 UnRAR | 自写约 800–1500 行 + 大量夹具；引入 UnRAR 是集成工程而非写解码器 | 无公开算法规格，正确性只能靠差分测试；solid/过滤器/大字典边界多 |
| RAR4 压缩（v29） | **不建议自写** | 要真支持就引入 UnRAR（自用解压许可明确允许）；否则保持 stored-only | 自写数千行（LZSS+Huffman+PPMd 变体 H+RarVM 过滤器+solid+块间切换） | 无公开规格、PPMd 与 VM 过滤器各自都是独立子系统，未经差分验证必然出错（与 D-14 判断一致） |
| JB2/IW44 页面图像 | 本波不做 | 未来分阶段 clean-room（先 JB2 灰度、后 IW44+合成），或引入 DjVuLibre（GPLv2 传染） | 两个解码器各数千行 + 渲染/合成管线 + 漫画页 UI 接入 | 与本 App「文本阅读+TTS」主线收益不匹配；像素级验证成本高 |

一句话：**BZZ 是唯一「规格完整、自写可验证、收益直接（大多数 DjVu 文本层是
TXTz 而非 TXTa）」的项；RAR 的正确解法是引入现成解码器而非自写；JB2/IW44
留待 DjVu 图像阅读成为明确需求时再立项。**

---

## 1. BZZ（DjVu TXTz）

### 1.1 算法构成（已核实）

BZZ 是 DjVu 的通用压缩，用于 `TXTz`/`ANTz`/`NAVM`/`DIRM` 等以 z 结尾或
目录类块：数据切成至多约 4 MB 的块，每块经 Burrows–Wheeler 变换（BWT，
即 bzip2 的块排序）+ move-to-front（MTF）编码，再用 ZP 自适应二进制算术
编码器编码；262 个上下文跨块保留，块大小 0 表示流结束。算法在 DjVu
Reference 附录中，DjVuLibre 实现为 `BSByteStream.cpp` + `ZPCodec.cpp`。
bzz 工具手册亦确认：BWT 后符号按运行频率估计排序、秩用固定树 + ZP 二进制
自适应编码，默认块 2048 KB、最大 4096 KB。

即三层：**ZP 解码（算术编码）→ 逆 MTF（频率排序的秩还原）→ 逆 BWT**。
解码不需要编码端的后缀排序（Karp-Miller-Rosenberg/Bentley-Sedgewick 只在
编码端），逆 BWT 是计数排序量级，这是解码器可控的关键。

### 1.2 公开规格完整程度

- **完整到可 clean-room 实现。** DjVu v3 规格（LizardTech，2005-11）公开，
  附录 3 描述 ZP（Z′）编码器（上下文、概率状态表 Table 9、pass-through
  位），附录 4 描述 BZZ（块结构、上下文选择、MTF 频率更新）。已有多个
  声称「只按 v3 规格、不用 GPL 代码」的独立实现（Rust djvu-rs/djvu-zp/
  djvu-bzz、Go go-djvu）作为可行性旁证；go-djvu 称与 DjVuLibre 像素级一致，
  且 BZZ/ZP 均标 Done。
- **但规格有实测勘误，照抄伪代码会错。** go-djvu 公开的 errata 中与 BZZ
  直接相关的有：
  - Z′ 编码器 Figure 1：MPS 判定为 `C ≥ Z` 而非 `C > Z`；MPS 状态迁移
    需同时满足 `A ≥ θ` 且新区间需重整化（`Z ≥ 0x8000`），只按图面条件
    解几个符号后即错位。
  - Figure 2 pass-through 分割点：BZZ 用 `0x8000 + A/2`，规格写的
    `0x8000 + 3A/8` 只在 A=0 时等价——照规格公式能解第一块、第二块起
    失败（注意 IW44 的 pass-through 反而用 3A/8，两编码器不同，不可混用）。
  - Table 9 有 9 格印刷错误（形如 "0x0SAD"），8 格可由孪生行恢复，
    状态 163 的一格须实测订正（孪生值会让 JB2 数百符号后出错；BZZ 同表）。
  - BZZ §13.2.1.2：上下文行文字 garbled（上下文 0/1 跟随索引 0/1、
    上下文 2 跟随其余）；`freq[j]` 是 `freq[k]` 的笔误；MTF 旋转对所有
    索引生效而非仅 >3 者；频率溢出右移 24 位（伪代码对、正文写的 28 错）。
  - 上下文个数规格自相矛盾（260 或 262），DjVuLibre 实际用 300 元数组
    （sndjvu 的 clean-room 实现注释指出此点并取 300）。自写时按 ≥262
    分配并以 oracle 向量验证实际触及范围，不要把 262 写死成断言。
- 结论：**规格 + 上述勘误 + 黑盒 oracle 三者齐备才算「可实现」**；缺
  oracle 验证时只能算「已实现未验证」，不得在设置页宣称支持 TXTz。

### 1.3 DjVuLibre 源码结构与专利/许可证

- DjVuLibre 是 GPLv2（Reference Library 3.5 由 LizardTech 以 GPLv2 发布，
  DjVuLibre 在其上开发，同为 GPLv2）。BZZ 相关文件：`libdjvu/ZPCodec.cpp`
  （ZP 编码器）、`libdjvu/BSByteStream.cpp`（BZZ 流）。ExifTool 的 BZZ.pm
  即基于这两文件移植，其说明明确标注源代码受 GNU GPL 约束——**抄/译
  DjVuLibre 代码 = GPL 衍生**，分发时整个 App 须按 GPL 提供源码等；
  纯自用不分发时 GPL 义务实际不触发，但一旦公开仓库/IPA 给他人即触发，
  且与 App Store 分发条款历来冲突。故本项目应走 clean-room：只读规格与
  勘误、只用 DjVuLibre 命令行工具（`bzz -d`、`djvutxt`）作黑盒对照，
  不读其解码源码逐行翻译。
- 专利：DjVu 官方许可页称专利覆盖 ZP 编码器的特定方面与 IW44 编码的
  背景掩码技术，多为 AT&T 持有；LizardTech 的专利授权只给「按 GPL 使用
  LizardTech Original Code 及其衍生程序」，clean-room 独立实现不在该授权
  文本覆盖内（源文件头亦标注 U.S. Pat. No. 6,058,214）。本调研未核实
  相关专利的当前有效期/地域状态；自用场景实际风险低，但若未来公开分发，
  专利状态需单独核实，不能引用 DjVuLibre 的 GPL 专利授权为 clean-room
  代码背书。此为风险提示，非法律意见。

### 1.4 实现要点清单（供下一波，解码方向）

ZP 解码器（状态机）：
1. 寄存器：区间宽 A、码值 C（各 16 位语义）、fence 缓存（min(C,0x7FFF)
   一类快速路径上界）；初始化读入流首 2 字节为 C；流尾之后按 0xFF
   填充续读（解码器会读过真实输入，必须用决策次数/输出上限防截断流
   无限解码）。
2. 每上下文 1 字节：低位 = 当前 MPS（最可能符号），其余位 = 概率状态
   索引；状态表（规格 Table 9，含 9 格勘误订正）给出概率 p、阈值 θ、
   MPS/LPS 下一状态。概率更新即查表迁移，无浮点公式——**表抄错一格
   即全流错位**，表须逐格校对并以向量验证。
3. 单步判定：由 A 与 p 算 Z（分割点），`C ≥ Z` 判 MPS（勘误），否则
   LPS 并翻转/迁移上下文；MPS 状态迁移条件为 `A ≥ θ` 且需重整化
   （勘误）；重整化时 A、C 同步左移并补入新位。
4. pass-through 位（无上下文、等概率）：BZZ 分割点 `0x8000 + A/2`
   （勘误），与 IW44 的 3A/8 严格区分，代码中命名区分防混用。

BZZ 块层：
5. 流 = 块序列；每块先以 pass-through 位解 24 位块大小（decode_raw
   语义：逐位拼 n=(n<<1)|b 后减 2^24），大小 0 = 流终止；块大小含
   BWT 结束标记符号，实际输出为大小−1。块上限约 4 MiB（4096 KB），
   超限即报错（防恶意块声明）。
6. 块大小之后是「估计速度」fshift 位：大小 <100000 → 0；<1000000 →
   位序列 1,0（fshift=1）；否则 1,1（fshift=2）。fshift 决定 MTF 频率
   更新步长，解码端必须同步复现。
7. 上下文数组跨块保留（不重置）；MTF 表与频率数组每块重新初始化
   （实现时以 oracle 多块向量验证此边界，不要假设）。
8. 符号解码：固定树编码 MTF 秩——首层上下文 0/1/2 按前一索引类别
   选择（勘误：上下文 0、1 跟随索引 0 或 1，上下文 2 跟随其余），
   其余位走二进制树上下文（上下文总数 262 量级，见 1.2 的 260/262/300
   差异处理）。
9. 逆 MTF：按频率排序维护符号表，解出秩 k 后取符号、更新 `freq[k]`
   （勘误笔误）、对所有索引做旋转（勘误）、频率溢出时整体右移 24 位
   （勘误）。任一步与编码端不同步，后续符号全错且无校验和兜底。
10. 逆 BWT：块内含一个结束标记符号（第 257 类符号），逆变换后定位
    标记、输出标记前/后的真实字节序列（大小−1 字节）；标记缺失或
    位置越界即报错。注意 BWT 逆变换的符号计数须含标记符号。
11. 安全上限：单块 ≤4 MiB、总输出设上限（如 256 MiB 量级或按 TXTz
    场景更小）、决策步数上限、截断流明确报错不产出半截文本。

TXTz 层（解出 BZZ 后与 TXTa 同构，现状代码未处理，须一并补）：
12. 解压后结构为 `[u24be textLength][UTF-8 文本][u8 version][zone 树]`
    （version 可缺失=只有文本无版面）。**现状 `DJVUParser` 把整个 TXTa
    块当纯文本 `TXTParser.decode`**，会把 3 字节长度头、version 与 zone
    二进制一并喂给分段逻辑——TXTa 路径本身就不精确。下一波应统一：
    TXTa/TXTz 都先按此结构取 text 段，再按分隔符分段：列 0x0B、区域
    0x1D、段落 0x1F、行 0x0A（词/字级无分隔或空格），zone 树可忽略
    （阅读/TTS 只需文本序），但须校验 textLength 不越界、文本为合法
    UTF-8，否则报错而非乱码成章。
13. 多页 DJVM：每页一个 TXTz，现状 walk 递归 FORM 的结构可复用；
    页序以 DIRM 为准的问题现状未处理（按块出现序），本项不扩大范围，
    但文案/注释应如实标注。

验证要求（缺一不可）：
14. 向量：用 DjVuLibre `bzz -e/-d` 黑盒生成/对照——空、1 字节、全字节
    值、中文 UTF-8 文本、跨 100000/1000000 两档 fshift 边界、跨多块
    （>块大小，验证上下文跨块保留与 pass-through 第二块）、真实 DjVu
    文件的 TXTz 与 `djvutxt` 输出逐字对照。本地无 Swift 工具链的现状
    下（D-18），向量先以夹具文件形式备好，CI/真机跑通前状态只能是
    「已实现未验证」。

量级估计：ZP 解码器约 150–250 行（含表）、BZZ 块层+逆 MTF+逆 BWT 约
200–300 行、TXTz 结构解析与分段约 50–100 行，合计约 400–700 行 Swift
+ 夹具测试。一波可完成，前提是 oracle 向量先行。

---

## 2. RAR 压缩（RAR4 / RAR5）

### 2.1 公开规格程度

- **官方只公开容器头，不公开压缩算法。** RARLAB 的 RAR 5.0 技术说明
  描述 RAR5 头布局（vint、压缩信息位段：算法版本、solid 位、method
  0–5、字典大小等），但明确不含压缩算法；多方资料一致指出 UnRAR 源码
  是压缩算法唯一完整的公开描述。RAR4 头格式亦无现行官方规格文档
  （靠旧技术说明与逆向实现）。
- 算法构成（由 UnRAR/libarchive 等实现归纳，非官方规格）：
  - RAR5：LZ77 + Huffman 分块编码，五张码表（字面/长度 306、距离槽
    64、距离低位 16、重复长度 44、20 符号预编码表），4 元距离缓存，
    块头带标志+校验，固定过滤器 delta / x86 E8 / E8E9 / ARM 分支，
    solid 时字典跨文件延续，字典 128 KB 起、RAR5 上限 1 GB 量级
    （RAR 7 算法版本 1 字典 >4 GB，须明确报错而非误解——现状
    `RARParser` 未检查压缩信息中的算法版本位，下一波无论做不做解压
    都应补此检查与文案）。
  - RAR4（unpack version 29，即 RAR 2.9/3.x/4.x 写入）：LZSS + Huffman
    （主表 299、偏移 60、低偏移 17、长度 28，20 符号预编码），且流内
    可切换到 PPMd 变体 H（文本压缩，`-mct`，自带 range coder、模型
    阶数与内存 1–256 MB 由流内声明、escape 符号引出块结束/过滤器/
    短匹配/切回 LZ），过滤器是 RarVM 字节码程序（WinRAR 实际只发
    标准程序：x86 E8/E8E9、delta、RGB 预测、音频预测，但格式允许
    任意 VM 程序），另有 solid、以及更老的 unpack version 15/20/26
    各自不同的 LZ 方案。若宣称「RAR4 压缩支持」而只做 v29 LZ 部分，
    PPMd/VM/solid 样本会静默出错或必须逐项报错分级。
- 独立实现先例：libarchive 有 BSD-2-Clause 的 RAR4/RAR5 独立读者
  （非基于 UnRAR 源码），处理压缩、过滤器与分卷，但不支持加密、
  不支持 solid RAR4；近年亦有 clean-room 的 Dart/Rust 实现，普遍以
  libarchive 行为为参照、以 UnRAR 输出做差分金标，并自述「无公开算法
  规格、只能靠差分验证」。这证明自写**可能**，但参照物是另一份实现
  的行为而非规格，工作量与验证成本即为下述量级。

### 2.2 UnRAR 许可证（自用 App 能否用）

UnRAR 源码许可证（随源码分发的 license.txt）要点：
- 「UnRAR source code may be used in any software to handle RAR archives
  without limitations free of charge」——**用于处理（解压）RAR 可免费用
  于任何软件**，自用 App 解压 CBR 明确在允许范围内，商业软件亦可。
- 禁止：用其开发 RAR(WinRAR) 兼容的压缩器、重建 RAR 压缩算法。
  本项目只解压不压缩，不触此条。
- 分发修改版源码（单独或作为其他软件一部分）允许，但须在许可证或
  文档及源码注释中包含该段全文。只自用不分发时义务更轻；若公开
  仓库，须保留该段文字与版权声明。
- 它不是 OSI 开源许可、与 GPL 不兼容（Fedora 因此将其列为不可用），
  但对本项目（自用、非 GPL 代码库）不构成障碍；障碍是工程性的：
  C++ 源码引入与 Swift 桥接、包体、与 D-09「依赖只用 ZIPFoundation」
  的既有决策冲突、安全更新跟随（解压不可信文件的解析器是高危面，
  UnRAR 历史上有 CVE 需跟版）。

### 2.3 三条路线与量级

| 路线 | 量级估计 | 覆盖 | 代价/风险 |
|---|---|---|---|
| A. 引入 UnRAR C++ 源码（解压专用） | 集成工程：桥接层数百行 + 构建配置；解码器本身零自写 | RAR4/RAR5 全量（solid、PPMd、VM 过滤器、分卷、加密均可） | 违 D-09 依赖极简；C++ 编译/签名/CI 成本；须跟安全更新；公开分发须附许可证段 |
| B. 引入/移植 libarchive RAR 读者（BSD-2） | 整库引入过重；只抽 rar/rar5+ppmd 相关文件仍是数千行 C 与依赖梳理 | RAR4/RAR5 压缩+过滤器；无加密、无 solid RAR4 | BSD 许可干净；但抽取式 vendoring 的维护与上游同步差 |
| C. Swift 自写 | RAR5-only 约 800–1500 行；RAR4 v29 再加数千行（PPMd 变体 H 本身即独立子系统，RarVM 通用解释器约 40 条指令） | 自定分级，罕见特性逐项报错 | 无规格可依，只能参照 libarchive 行为 + UnRAR 差分金标；夹具须覆盖 method 1–5、solid、delta 过滤器（真实 CBR 语料中出现过）、PPMd 切换、字典上限、截断/恶意流；验证成本数倍于编码成本 |

针对 CBR 场景的收窄观察：漫画页多为 JPEG/PNG，PPMd 文本模式与
x86/ARM/RGB/音频过滤器在图片数据上通常不出现，delta 过滤器在真实
CBR 语料中有出现记录。若走路线 C，可分级为「RAR5 LZ + delta/E8/E8E9/
ARM 过滤器 + solid」先行、RAR4 只做 v29 LZ + 标准过滤器、PPMd 与
非标准 VM 程序明确报错——但这仍是三项里验证负担最重的一项，且收益
只是「CBR 不必先转 CBZ」，替代办法成本低（D-14 原判断成立）。

**结论：不自写 RAR4；RAR5 自写排在 BZZ 之后且须 srv 明确要 CBR 直开
才立项；若要一次到位真支持 CBR，路线 A（UnRAR）是唯一量级与覆盖
都合理的选择，代价是推翻 D-09 并接受 C++ 依赖与跟版义务，需 srv 拍板。**
在此之前保持 stored-only 与现有报错文案（微调见 §4）。

---

## 3. DJVU 页面图像 JB2 / IW44

### 3.1 规格与构成

- 页面是 MRC 三层模型：高分辨率二值掩码（文字/线条）用 JB2 压缩
  （`Sjbz` 块，共享形状字典 `Djbz`），低分辨率前景色/背景色用 IW44
  小波压缩（`FG44`/`BG44`，可多块渐进细化），前景亦可为调色板形式
  `FGbz`（其索引本身 BZZ 压缩）；另有 JPEG 层（`BGjp` 等）与 G4 传真
  掩码（`Smmr`）等变体。合成时掩码决定像素取前景还是背景，再叠
  gamma/旋转（INFO 块）。
- JB2：类 JBIG2 的形状匹配——连通域切成字符形、建形状库、相同形状
  只存一次并记录放置位置，近似形状存差分精修或（有损模式）直接
  替代；全部符号经 ZP 编码，含记录类型、整数编码多阶段、像素模板
  上下文等，规格附录 2 描述，同样有勘误（如整数编码 phase 2 的
  0/1 语义、首行放置列号）。
- IW44：Dubuc–Deslauriers–Lemire (4,4) 插值小波，32×32 块 1024 系数、
  64 桶、10 个频带，系数按重要性分 slice 渐进发送，上下文表与量化
  在规格 §10.3/10.4；勘误涉及 pass-through 分割点（与 BZZ 不同）、
  桶上下文计数方向、激活系数初值、精修区间中点、预测公式符号与
  权重、行尾样本外推、16 位溢出回绕、YUV→RGB 公式等——即规格可实现
  但多处须靠与 DjVuLibre 像素差分订正，clean-room 先例（go-djvu、
  djvu-rs）均以此法完成。

### 3.2 量级与本波不做的原因

- 量级估计：JB2 解码器数千行、IW44 解码器数千行，外加 MRC 合成、
  缩放渲染、以及把 DJVU 接入现有漫画页管线（现状 DJVU 输出文本
  `[Chapter]`，图像页需走 CBZ 式图片序路径并处理逐页懒解码/缓存），
  合计是本波三项中最大的一项，且验证标准是像素级（与 `ddjvu` 输出
  差分），不是文本逐字对照。
- 收益不匹配：本 App 主线是小说文本阅读 + Azure TTS；有文本层的
  DjVu 靠 BZZ（§1）即可读可听；纯图像 DjVu 即使渲染出来也不可听、
  不可重排，与 PDF/CBZ 图像阅读重复。替代办法现成：外部工具转
  PDF/CBZ 后导入（PDF 已真支持）。
- 引入 DjVuLibre 的许可影响：GPLv2 + 专利授权仅及于 GPL 衍生（§1.3），
  静态/动态链接进 App 分发即要求整个 App 按 GPL 提供对应源码，
  与自用 sideload 现状虽不冲突，但封死未来公开分发/App Store 路线，
  且 C++ 库体积与构建集成远超 BZZ 单项。clean-room 移植既有 MIT
  实现（如 go-djvu）许可上可行，但其成熟度/出处须逐项审查（项目很新），
  不宜未经审查整包搬入。

### 3.3 未来路线（若 srv 明确要 DjVu 图像阅读）

1. 先 BZZ（§1）——同时解锁 TXTz 文本与 FGbz 调色板索引。
2. JB2 掩码灰度渲染（黑白页可读）——oracle 用 `ddjvu` 逐像素差分，
   共享字典 Djbz/INCL 跨页引用一并处理。
3. IW44 BG/FG + MRC 合成 + gamma/旋转——彩色页完整还原；BGjp/Smmr
   变体明确报错分级，不假装全支持。
每阶段独立验收，不合并出包。

---

## 4. 分级建议文案（设置页 / 错误提示）

原则不变：「暂不支持 + 原因 + 替代办法」，不写「即将支持」类承诺。

现状文案评估：RAR 与 DJVU 的现有报错已含原因与（RAR 的）替代办法，
基本合格；DJVU 的 TXTz 报错缺替代办法、纯图像报错缺替代办法，
设置页一行式分级可保留但建议展开为逐项（与 CHM 的「大多数为压缩型」
同级标注风格一致）。建议文案如下（供整合者取舍，本文件不改源码）：

设置页「格式支持」建议：
- 真支持：TXT / EPUB / FB2 / HTML / PDF / CBZ / CBT / DOCX / RTF /
  MOBI·AZW·AZW3·PRC（HUFF/CDIC 除外）/ UMD 文本型 / ZIP 容器。
- 部分支持：CBR·RAR（仅不压缩 stored 条目，压缩包请先解压转 CBZ）；
  CHM（仅未压缩段，大多数 CHM 为 LZX 压缩型、暂打不开）；
  DJVU（仅未压缩 TXTa 文本层，TXTz 压缩文本层与页面图像暂不支持）。
- 不支持：DOC（请另存 DOCX）、漫画型 UMD、DRM 书。

错误提示建议（在现状基础上补替代办法）：
- TXTz：「该 DJVU 文本层为 TXTz（BZZ 压缩），暂不支持（仅支持 TXTa
  未压缩文本层；可先用 DjVu 工具导出文本或转 PDF 后导入）」
- 无文本层：「该 DJVU 无文本层（纯图像），页面图像暂不渲染（可先转
  PDF 或 CBZ 后导入）」
- RAR 压缩：保留现状「该 RAR/CBR 内图片为压缩存储，RAR 压缩暂不支持
  （仅支持 stored 不压缩条目；可先解压后打包为 CBZ）」；若补算法版本
  检查，新增：「该 RAR 使用 RAR 7 大字典算法，暂不支持（可先解压后
  打包为 CBZ）」；加密头保留现状并补替代：「该 RAR 带加密头，暂不
  支持（请先解密解压后打包为 CBZ）」。
- BZZ 落地后（下一波验收通过才改）：设置页 DJVU 改为「DJVU（文本层
  TXTa/TXTz；页面图像暂不支持）」，TXTz 报错删除、无文本层文案不变。
  未通过 §1.4 向量验证前不得提前改文案。

---

## 5. 附带发现（供整合者，非本子任务范围）

1. TXTa 现状按整块纯文本解码，未剥 `[u24be 长度][文本][version][zone]`
   结构（§1.4 第 12 条），真实 TXTa 文件会带入长度头与 zone 二进制
   噪声；与 BZZ 同波修复最顺。
2. RAR5 现状未检查压缩信息中的算法版本位（RAR 7 大字典）与文件级
   加密 extra，stored 条目若带加密会把密文当图片抽出；补检查与文案
   成本低，建议随下一波顺手做（仍属报错分级，不扩大解压范围）。
3. DJVM 页序现状按块出现序，未读 DIRM 目录序；多数文件块序即页序，
   但不保证，注释/文案应如实标注或在 BZZ 波一并核实。

## 来源

DjVu / BZZ / ZP：
- DjVu v3 规格（LizardTech 2005）PDF：https://ia803101.us.archive.org/35/items/DjVu3Spec/DjVu3Spec.pdf
- BZZ 块结构与 262 上下文概述：https://fileformats.org/document/page-description/djvu/info-dirm/
- TXTa/TXTz 解压后结构与 zone/分隔符：https://fileformats.org/document/page-description/djvu/annotations-text/
- JB2/IW44 块与算法概述：https://fileformats.org/document/page-description/djvu/image-chunks/
- bzz 手册（块大小、MTF+固定树+ZP）：http://djvu.sourceforge.net/doc/man/bzz.html
- DjVuLibre 许可与专利授权说明：http://djvu.sourceforge.net/licensing.html
- LizardTech 许可声明（GPL 发布 Reference Library）：https://djvu.sourceforge.net/lti-licensing.html
- GPL-2.0 with DjVu Patent Grant 文本（含专利号）：https://scancode-licensedb.aboutcode.org/gpl-2.0-djvu.html
- ExifTool BZZ 基于 DjVuLibre ZPCodec/BSByteStream 且受 GPL 约束：https://man.archlinux.org/man/Image::ExifTool::BZZ.3pm.en
- clean-room 先例与规格勘误（ZP/BZZ/JB2/IW44 errata）：https://github.com/obulat/go-djvu
- clean-room Rust 实现（ZP/BZZ，声称源于 v3 规格）：https://docs.rs/djvu-zp/0.40.3/src/djvu_zp/lib.rs.html ；https://docs.rs/djvu-rs/0.2.1/djvu_rs/bzz_new/index.html
- 上下文数 260/262 与 DjVuLibre 300 数组的差异注释：https://www.sndjvu.org/rustdoc/src/sndjvu_codec/bzz/mod.rs.html

RAR / UnRAR / libarchive：
- RAR 格式总览（官方规格不含压缩算法、UnRAR 为唯一完整描述）：https://fileformats.dev/rar
- RAR5 头与压缩信息位段、算法未公开：https://fileformats.org/data/archive/rar/rar5/headers/
- UnRAR 许可证全文（解压任意软件免费、禁造压缩器、分发须附段）：https://scancode-licensedb.aboutcode.org/unrar.html
- UnRAR 许可非自由/GPL 不兼容的 Fedora 评估：http://fedoraproject.org/wiki/Licensing/Unrar
- libarchive RAR 读者（BSD-2、独立实现、无加密/无 solid RAR4）：https://fileformats.dev/rar/libraries/cpp/libarchive
- RAR4 v29/PPMd 变体 H/RarVM/solid 的 clean-room 实现笔记与真实 CBR 语料观察：https://github.com/zenbaku/koni_archive/blob/HEAD/koni_rar/doc/notes.md
- RAR5 LZ+Huffman 五表/过滤器/solid 的实现归纳：https://lyra-website.avrame.workers.dev/reference/std-rar/
