// NovelReader UnRAR C 封装（第九波 D-47）：只暴露解压入口给 Swift，
// 内部调用 vendored UnRAR DLL API（dll.hpp）。UnRAR 许可见
// 同目录 license.txt：源码可用于处理 RAR 档案，不得用于开发
// RAR 兼容压缩器/重建 RAR 压缩算法；本项目仅解压自用。
#ifndef NR_UNRAR_H
#define NR_UNRAR_H

#ifdef __cplusplus
extern "C" {
#endif

/// 解压 RAR 档案全部条目到 destDir（目录须已存在）。
/// 返回 0 成功；负数/ERAR_* 错误码失败（22=缺口令，24=口令错，
/// 13=坏档案，14=未知格式）。加密档案无口令直接报错，不猜口令。
int nr_unrar_extract_all(const char *archivePath, const char *destDir);

/// UnRAR DLL API 版本（RARGetDllVersion），诊断用。
int nr_unrar_dll_version(void);

#ifdef __cplusplus
}
#endif

#endif
