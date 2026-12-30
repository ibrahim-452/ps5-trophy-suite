#include "http_server.hpp"
#include "local_scanner.hpp"
#include "media_shortcut.hpp"
#include "psn_client.hpp"
#include "trophy_store.hpp"

#include <arpa/inet.h>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <string>
#include <sys/socket.h>
#include <unistd.h>

#ifdef CURL_STATICLIB
#include <curl/curl.h>
#endif

#ifdef __PROSPERO__
extern "C" {
int sceUserServiceInitialize(void *);
int sceUserServiceTerminate(void);
int sceUserServiceGetForegroundUser(int *out);
}
#endif

namespace {

trophy_viewer::HttpServer *g_server = nullptr;

void handle_sig(int) {
    if (g_server) g_server->stop();
}

std::string detect_lan_ip() {
    struct ifaddrs *ifap = nullptr;
    if (getifaddrs(&ifap) != 0 || !ifap) return "127.0.0.1";
    std::string chosen = "127.0.0.1";
    for (struct ifaddrs *ifa = ifap; ifa != nullptr; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_INET) continue;
        if (ifa->ifa_flags & IFF_LOOPBACK) continue;
        if (!(ifa->ifa_flags & IFF_UP)) continue;
        char buf[INET_ADDRSTRLEN] = {};
        auto *sin = reinterpret_cast<struct sockaddr_in *>(ifa->ifa_addr);
        if (inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf))) {
            std::string ip(buf);
            if (ip.rfind("169.254.", 0) == 0) continue;
            chosen = ip;
            break;
        }
    }
    freeifaddrs(ifap);
    return chosen;
}

void stop_previous_instance(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return;
    timeval tv{};
    tv.tv_sec = 0;
    tv.tv_usec = 300000;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(static_cast<uint16_t>(port));
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) == 0) {
        const char req[] = "POST /api/shutdown HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2\r\n\r\n{}";
        send(fd, req, sizeof(req) - 1, 0);
        char buf[256];
        recv(fd, buf, sizeof(buf), 0);
        close(fd);
        usleep(400000);
        return;
    }
    close(fd);
}

std::string detect_foreground_uid() {
#ifdef __PROSPERO__
    int init_rc = sceUserServiceInitialize(nullptr);
    int uid = 0;
    int rc = sceUserServiceGetForegroundUser(&uid);
    if (init_rc == 0) {
        sceUserServiceTerminate();
    }
    if (rc == 0 && uid != 0) {
        char buf[16];
        std::snprintf(buf, sizeof(buf), "%08x", static_cast<unsigned>(uid));
        return std::string(buf);
    }
#endif
    return "";
}

void send_ps5_toast(const std::string &title, const std::string &sub) {
    trophy_viewer::send_ps5_notification(title + "\n" + sub);
}

} // namespace

int main(int argc, char **argv) {
    std::signal(SIGPIPE, SIG_IGN);
    std::signal(SIGINT, handle_sig);
    std::signal(SIGTERM, handle_sig);

#ifdef CURL_STATICLIB
    curl_global_init(CURL_GLOBAL_DEFAULT);
#endif

    int port = 5912;
    std::string cache_path = "/data/psn-trophy-viewer/psn-trophies.json";
    std::string local_root = "";

    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--port") == 0 && i + 1 < argc) {
            port = std::atoi(argv[++i]);
        } else if (std::strcmp(argv[i], "--cache") == 0 && i + 1 < argc) {
            cache_path = argv[++i];
        } else if (std::strcmp(argv[i], "--root") == 0 && i + 1 < argc) {
            local_root = argv[++i];
        }
    }

    trophy_viewer::ensure_dir_recursive("/data/psn-trophy-viewer");

    trophy_viewer::TrophyStore store(cache_path, local_root);
    std::string fg = detect_foreground_uid();
    if (!fg.empty()) {
        store.set_foreground_uid(fg);
    }

    std::string cache_err;
    if (store.load_cached_psn(cache_err)) {
        std::printf("[ps5-trophy-viewer] Loaded cached PSN data from %s\n", cache_path.c_str());
    } else {
        std::printf("[ps5-trophy-viewer] No cached PSN JSON (%s)\n", cache_err.c_str());
    }

    store.rescan_local();

    trophy_viewer::HttpServer server(store, cache_path);
    g_server = &server;

    stop_previous_instance(port);

    bool bound = false;
    for (int p = port; p < port + 10; ++p) {
        if (server.bind_and_listen(p)) {
            bound = true;
            port = p;
            break;
        }
    }
    if (!bound) {
        std::fprintf(stderr, "[ps5-trophy-viewer] Failed to bind HTTP server on ports %d..%d\n", port, port + 9);
#ifdef CURL_STATICLIB
        curl_global_cleanup();
#endif
        return 1;
    }

    auto shortcut = trophy_viewer::register_ps5_media_shortcut(port, local_root);
    std::printf("[ps5-trophy-viewer] Media shortcut: %s\n", shortcut.status_message.c_str());

    auto rep = store.report_copy();
    std::string ip = detect_lan_ip();
    std::printf("[ps5-trophy-viewer] Listening at http://%s:%d/ (and http://127.0.0.1:%d/)\n",
                ip.c_str(), port, port);
    std::printf("[ps5-trophy-viewer] Local UID=%s earned=%d | PSN earned=%d | Combined=%d\n",
                rep.active_uid.empty() ? "none" : rep.active_uid.c_str(),
                rep.local.earned_trophies, rep.psn.earned_trophies, rep.combined.earned_trophies);

    std::string toast_title = shortcut.registered ? shortcut.status_message : "PS5 Trophy Viewer Ready";
    std::string toast_sub = "http://" + ip + ":" + std::to_string(port) +
                            " | Local:" + std::to_string(rep.local.earned_trophies) +
                            " PSN:" + std::to_string(rep.psn.earned_trophies) +
                            " Comb:" + std::to_string(rep.combined.earned_trophies);
    send_ps5_toast(toast_title, toast_sub);

    server.run_loop();
    g_server = nullptr;

#ifdef CURL_STATICLIB
    curl_global_cleanup();
#endif
    return 0;
}
