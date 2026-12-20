// NovelReader UnRAR C 封装实现（D-47）。许可见 license.txt。
#include "NRUnRAR.h"
#include "rar.hpp"  // dll.hpp 依赖 os.hpp 的 CALLBACK/HANDLE 等类型定义
#include "dll.hpp"

#include <cstring>
#include <string>

namespace {

// 回调：需要口令/换卷时一律拒绝（返回 -1），上层明确报错；
// 处理数据走 RARProcessFile 落盘，不在此拦截。
int CALLBACK nrCallback(UINT msg, LPARAM /*userData*/,
                        LPARAM /*p1*/, LPARAM /*p2*/) {
    if (msg == UCM_NEEDPASSWORD || msg == UCM_NEEDPASSWORDW ||
        msg == UCM_CHANGEVOLUME || msg == UCM_CHANGEVOLUMEW) {
        return -1;
    }
    return 0;
}

}  // namespace

extern "C" int nr_unrar_dll_version(void) {
    return RARGetDllVersion();
}

extern "C" int nr_unrar_extract_all(const char *archivePath,
                                    const char *destDir) {
    if (archivePath == nullptr || destDir == nullptr) return ERAR_UNKNOWN;
    RAROpenArchiveDataEx data;
    std::memset(&data, 0, sizeof(data));
    // ArcName 为 char*（非 const），复制一份可写缓冲
    std::string pathCopy(archivePath);
    data.ArcName = &pathCopy[0];
    data.OpenMode = RAR_OM_EXTRACT;
    HANDLE handle = RAROpenArchiveEx(&data);
    if (handle == nullptr) {
        return data.OpenResult != 0 ? static_cast<int>(data.OpenResult)
                                    : ERAR_BAD_ARCHIVE;
    }
    RARSetCallback(handle, nrCallback, 0);
    int result = ERAR_SUCCESS;
    while (true) {
        RARHeaderDataEx header;
        std::memset(&header, 0, sizeof(header));
        int readResult = RARReadHeaderEx(handle, &header);
        if (readResult == ERAR_END_ARCHIVE) break;
        if (readResult != ERAR_SUCCESS) { result = readResult; break; }
        if (header.Flags & RHDF_ENCRYPTED) {
            result = ERAR_MISSING_PASSWORD;
            break;
        }
        // DestPath 传目录，条目相对路径由 UnRAR 拼接；
        // UnRAR 自身拒绝绝对路径与 ../ 穿越（extract 安全检查）。
        std::string destCopy(destDir);
        int processResult = RARProcessFile(handle, RAR_EXTRACT,
                                           &destCopy[0], nullptr);
        if (processResult != ERAR_SUCCESS) { result = processResult; break; }
    }
    RARCloseArchive(handle);
    return result;
}
