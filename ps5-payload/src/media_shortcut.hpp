#pragma once

#include "cJSON.h"
#include "media_icon.hpp"

#include <cerrno>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#ifdef __PROSPERO__
#include <ps5/kernel.h>
extern "C" {
int sceAppInstUtilInitialize(void);
int sceAppInstUtilTerminate(void);
int sceAppInstUtilAppInstallAll(void *);

struct Ps5NotifyRequest {
    char reserved[45];
    char message[3075];
};
int sceKernelSendNotificationRequest(int device, Ps5NotifyRequest *req, size_t size, int blocking);
}
#endif

namespace trophy_viewer {

inline constexpr const char *kMediaTitleId = "TRPV00001";
inline constexpr const char *kMediaTitleName = "PS5 Trophy Viewer";

inline std::string build_media_param_json(int port,
                                          const std::string &title_id = kMediaTitleId,
                                          const std::string &title_name = kMediaTitleName) {
    std::string url = "http://127.0.0.1:" + std::to_string(port) + "/";
    cJSON *root = cJSON_CreateObject();
    cJSON_AddStringToObject(root, "titleId", title_id.c_str());
    cJSON_AddNumberToObject(root, "applicationCategoryType", 65536);
    cJSON_AddStringToObject(root, "deeplinkUri", url.c_str());

    cJSON *loc = cJSON_AddObjectToObject(root, "localizedParameters");
    cJSON_AddStringToObject(loc, "defaultLanguage", "en-US");
    cJSON *en = cJSON_AddObjectToObject(loc, "en-US");
    cJSON_AddStringToObject(en, "titleName", title_name.c_str());

    char *printed = cJSON_Print(root);
    std::string out = printed ? printed : "{}";
    if (printed) cJSON_free(printed);
    cJSON_Delete(root);
    return out;
}

namespace detail {

inline bool file_bytes_equal(const std::string &path, const uint8_t *data, size_t size) {
    struct stat st{};
    if (stat(path.c_str(), &st) != 0 || static_cast<size_t>(st.st_size) != size) {
        return false;
    }
    FILE *f = std::fopen(path.c_str(), "rb");
    if (!f) return false;
    std::vector<uint8_t> buf(size);
    size_t got = std::fread(buf.data(), 1, size, f);
    std::fclose(f);
    return got == size && std::memcmp(buf.data(), data, size) == 0;
}

inline bool write_file_mode644(const std::string &path, const uint8_t *data, size_t size) {
    int fd = open(path.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return false;
    size_t done = 0;
    while (done < size) {
        ssize_t n = write(fd, data + done, size - done);
        if (n <= 0) {
            close(fd);
            return false;
        }
        done += static_cast<size_t>(n);
    }
    fchmod(fd, 0644);
    return close(fd) == 0;
}

inline bool mkdir_mode755(const std::string &path) {
    if (mkdir(path.c_str(), 0755) != 0 && errno != EEXIST) {
        return false;
    }
    chmod(path.c_str(), 0755);
    return true;
}

} // namespace detail

struct MediaShortcutResult {
    bool files_ok = false;
    bool registered = false;
    bool already_existed = false;
    bool files_matched = false;
    int install_rc = 0;
    std::string status_message;
};

inline bool stage_media_shortcut_files(const std::string &root_prefix,
                                       int port,
                                       MediaShortcutResult &res) {
    const std::string user_app = root_prefix + "/user/app";
    const std::string app_dir = user_app + "/" + kMediaTitleId;
    const std::string sys_dir = app_dir + "/sce_sys";
    const std::string param_path = sys_dir + "/param.json";
    const std::string icon_path = sys_dir + "/icon0.png";

    std::string param = build_media_param_json(port);
    struct stat st{};
    res.already_existed = (stat(app_dir.c_str(), &st) == 0);
    res.files_matched =
        res.already_existed &&
        detail::file_bytes_equal(param_path, reinterpret_cast<const uint8_t *>(param.data()), param.size()) &&
        detail::file_bytes_equal(icon_path, kMediaIconPng, kMediaIconPngLen);

    if (!res.files_matched) {
        if (!detail::mkdir_mode755(user_app) ||
            !detail::mkdir_mode755(app_dir) ||
            !detail::mkdir_mode755(sys_dir) ||
            !detail::write_file_mode644(param_path, reinterpret_cast<const uint8_t *>(param.data()), param.size()) ||
            !detail::write_file_mode644(icon_path, kMediaIconPng, kMediaIconPngLen)) {
            if (!res.already_existed) {
                unlink(param_path.c_str());
                unlink(icon_path.c_str());
                rmdir(sys_dir.c_str());
                rmdir(app_dir.c_str());
            }
            res.status_message = "Could not write Media shortcut files (errno " + std::to_string(errno) + ")";
            return false;
        }
    }

    res.files_ok = true;
    return true;
}

inline void send_ps5_notification(const std::string &text) {
#ifdef __PROSPERO__
    Ps5NotifyRequest req{};
    std::snprintf(req.message, sizeof(req.message), "%s", text.c_str());
    sceKernelSendNotificationRequest(0, &req, sizeof(req), 0);
#else
    (void)text;
#endif
}

inline MediaShortcutResult register_ps5_media_shortcut(int port, const std::string &root_prefix = "") {
    MediaShortcutResult res;
    if (!stage_media_shortcut_files(root_prefix, port, res)) {
        return res;
    }

#ifdef __PROSPERO__
    int err = sceAppInstUtilInitialize();
    if (err != 0) {
        res.install_rc = err;
        char buf[128];
        std::snprintf(buf, sizeof(buf), "sceAppInstUtilInitialize failed (0x%08X)", static_cast<unsigned>(err));
        res.status_message = buf;
        return res;
    }

    using InstallTitleDirFn = int (*)(const char *, const char *, void *);
    InstallTitleDirFn install_title_dir = nullptr;
    uint32_t handle = 0;
    if (kernel_dynlib_handle(-1, "libSceAppInstUtil.sprx", &handle) == 0) {
        intptr_t fn = kernel_dynlib_resolve(-1, handle, "Wudg3Xe3heE");
        if (fn > 0) {
            install_title_dir = reinterpret_cast<InstallTitleDirFn>(fn);
        }
    }

    if (install_title_dir) {
        err = install_title_dir(kMediaTitleId, "/user/app/", nullptr);
    } else {
        err = sceAppInstUtilAppInstallAll(nullptr);
    }
    sceAppInstUtilTerminate();

    res.install_rc = err;
    if (err != 0) {
        if (!res.already_existed) {
            std::string app_dir = root_prefix + "/user/app/" + kMediaTitleId;
            std::string sys_dir = app_dir + "/sce_sys";
            unlink((sys_dir + "/param.json").c_str());
            unlink((sys_dir + "/icon0.png").c_str());
            rmdir(sys_dir.c_str());
            rmdir(app_dir.c_str());
        }
        char buf[128];
        std::snprintf(buf, sizeof(buf), "Could not add %s to Media (0x%08X)", kMediaTitleName, static_cast<unsigned>(err));
        res.status_message = buf;
        return res;
    }

    res.registered = true;
    if (res.files_matched) {
        res.status_message = std::string(kMediaTitleName) + " is in Media";
    } else if (res.already_existed) {
        res.status_message = std::string(kMediaTitleName) + " in Media was updated";
    } else {
        res.status_message = std::string(kMediaTitleName) + " was added to Media";
    }
#else
    res.registered = true;
    res.status_message = std::string(kMediaTitleName) + " staged (host)";
#endif
    return res;
}

} // namespace trophy_viewer
