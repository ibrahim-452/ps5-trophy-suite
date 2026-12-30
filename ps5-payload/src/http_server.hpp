#pragma once

#include "cJSON.h"
#include "psn_client.hpp"
#include "t2pd_reader.hpp"
#include "trophy_store.hpp"
#include "web_ui.hpp"

#include <arpa/inet.h>
#include <atomic>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <netinet/in.h>
#include <poll.h>
#include <string>
#include <sys/socket.h>
#include <thread>
#include <unistd.h>
#include <vector>

namespace trophy_viewer {

class HttpServer {
public:
    explicit HttpServer(TrophyStore &store, std::string cache_path = "/data/psn-trophy-viewer/psn-trophies.json")
        : store_(store), cache_path_(std::move(cache_path)) {}

    ~HttpServer() {
        stop();
        if (fetch_thread_.joinable()) {
            fetch_thread_.join();
        }
    }

    bool bind_and_listen(int port = 5912) {
        port_ = port;
        listen_fd_ = socket(AF_INET, SOCK_STREAM, 0);
        if (listen_fd_ < 0) return false;

        int yes = 1;
        setsockopt(listen_fd_, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

        sockaddr_in addr{};
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_ANY);
        addr.sin_port = htons(static_cast<uint16_t>(port_));

        if (bind(listen_fd_, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) < 0) {
            close(listen_fd_);
            listen_fd_ = -1;
            return false;
        }
        if (listen(listen_fd_, 32) < 0) {
            close(listen_fd_);
            listen_fd_ = -1;
            return false;
        }
        running_.store(true);
        return true;
    }

    int bound_port() const {
        if (listen_fd_ < 0) return port_;
        sockaddr_in addr{};
        socklen_t len = sizeof(addr);
        if (getsockname(listen_fd_, reinterpret_cast<sockaddr *>(&addr), &len) == 0) {
            return ntohs(addr.sin_port);
        }
        return port_;
    }

    void run_loop() {
        while (running_.load()) {
            pollfd pfd{};
            pfd.fd = listen_fd_;
            pfd.events = POLLIN;
            int rc = poll(&pfd, 1, 250);
            if (rc < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (rc == 0) continue;

            sockaddr_in cli{};
            socklen_t clilen = sizeof(cli);
            int cfd = accept(listen_fd_, reinterpret_cast<sockaddr *>(&cli), &clilen);
            if (cfd < 0) {
                if (errno == EINTR || errno == EAGAIN) continue;
                break;
            }

            std::thread([this, cfd]() {
                handle_client(cfd);
                close(cfd);
            }).detach();
        }
    }

    void stop() {
        running_.store(false);
        if (listen_fd_ >= 0) {
            shutdown(listen_fd_, SHUT_RDWR);
            close(listen_fd_);
            listen_fd_ = -1;
        }
    }

private:
    struct HttpRequest {
        std::string method;
        std::string path;
        std::map<std::string, std::string> query;
        std::string body;
    };

    static std::string url_decode(const std::string &in) {
        std::string out;
        out.reserve(in.size());
        for (size_t i = 0; i < in.size(); ++i) {
            if (in[i] == '%' && i + 2 < in.size()) {
                char hex[3] = {in[i + 1], in[i + 2], '\0'};
                char *endp = nullptr;
                long v = std::strtol(hex, &endp, 16);
                if (endp == hex + 2) {
                    out.push_back(static_cast<char>(v));
                    i += 2;
                    continue;
                }
            } else if (in[i] == '+') {
                out.push_back(' ');
                continue;
            }
            out.push_back(in[i]);
        }
        return out;
    }

    static bool read_http_request(int fd, HttpRequest &req) {
        std::string raw;
        raw.reserve(4096);
        char buf[4096];
        size_t hdr_end = std::string::npos;

        while (hdr_end == std::string::npos) {
            ssize_t n = recv(fd, buf, sizeof(buf), 0);
            if (n <= 0) return false;
            raw.append(buf, static_cast<size_t>(n));
            hdr_end = raw.find("\r\n\r\n");
            if (raw.size() > 65536 && hdr_end == std::string::npos) return false;
        }

        std::string hdrs = raw.substr(0, hdr_end);
        std::string leftover = raw.substr(hdr_end + 4);

        size_t line_end = hdrs.find("\r\n");
        std::string first_line = (line_end == std::string::npos) ? hdrs : hdrs.substr(0, line_end);
        size_t sp1 = first_line.find(' ');
        size_t sp2 = (sp1 == std::string::npos) ? std::string::npos : first_line.find(' ', sp1 + 1);
        if (sp1 == std::string::npos || sp2 == std::string::npos) return false;

        req.method = first_line.substr(0, sp1);
        std::string target = first_line.substr(sp1 + 1, sp2 - sp1 - 1);

        size_t qpos = target.find('?');
        if (qpos == std::string::npos) {
            req.path = target;
        } else {
            req.path = target.substr(0, qpos);
            std::string qs = target.substr(qpos + 1);
            size_t p = 0;
            while (p < qs.size()) {
                size_t amp = qs.find('&', p);
                std::string kv = (amp == std::string::npos) ? qs.substr(p) : qs.substr(p, amp - p);
                size_t eq = kv.find('=');
                if (eq != std::string::npos) {
                    req.query[url_decode(kv.substr(0, eq))] = url_decode(kv.substr(eq + 1));
                }
                if (amp == std::string::npos) break;
                p = amp + 1;
            }
        }

        size_t content_length = 0;
        size_t cur = (line_end == std::string::npos) ? hdrs.size() : line_end + 2;
        while (cur < hdrs.size()) {
            size_t nxt = hdrs.find("\r\n", cur);
            std::string hl = (nxt == std::string::npos) ? hdrs.substr(cur) : hdrs.substr(cur, nxt - cur);
            size_t colon = hl.find(':');
            if (colon != std::string::npos) {
                std::string k = hl.substr(0, colon);
                for (char &c : k) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
                if (k == "content-length") {
                    content_length = static_cast<size_t>(std::strtoull(hl.substr(colon + 1).c_str(), nullptr, 10));
                }
            }
            if (nxt == std::string::npos) break;
            cur = nxt + 2;
        }

        constexpr size_t kMaxBody = 32u * 1024u * 1024u;
        if (content_length > kMaxBody) return false;

        req.body = std::move(leftover);
        if (req.body.size() < content_length) {
            req.body.reserve(content_length);
            while (req.body.size() < content_length) {
                ssize_t n = recv(fd, buf, sizeof(buf), 0);
                if (n <= 0) break;
                size_t need = content_length - req.body.size();
                size_t take = std::min(need, static_cast<size_t>(n));
                req.body.append(buf, take);
            }
        } else if (req.body.size() > content_length) {
            req.body.resize(content_length);
        }
        return true;
    }

    static void send_all(int fd, const char *data, size_t len) {
        size_t sent = 0;
        while (sent < len) {
            ssize_t n = send(fd, data + sent, len - sent, 0);
            if (n < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (n == 0) break;
            sent += static_cast<size_t>(n);
        }
    }

    static void send_response(int fd, int status, const char *status_text,
                              const char *content_type, const char *body, size_t body_len,
                              const std::string &extra_headers = "") {
        char hdr[1024];
        int hlen = std::snprintf(
            hdr, sizeof(hdr),
            "HTTP/1.1 %d %s\r\n"
            "Content-Type: %s\r\n"
            "Content-Length: %zu\r\n"
            "Cache-Control: no-store\r\n"
            "Connection: close\r\n%s\r\n",
            status, status_text, content_type, body_len, extra_headers.c_str());
        if (hlen > 0) send_all(fd, hdr, static_cast<size_t>(hlen));
        if (body && body_len > 0) send_all(fd, body, body_len);
    }

    static void send_json(int fd, int status, const std::string &json) {
        send_response(fd, status, status == 200 ? "OK" : "Bad Request",
                      "application/json; charset=utf-8", json.data(), json.size());
    }

    static void send_json_error(int fd, int status, const std::string &msg) {
        detail::JsonPtr obj(cJSON_CreateObject());
        cJSON_AddStringToObject(obj.get(), "error", msg.c_str());
        char *p = cJSON_PrintUnformatted(obj.get());
        std::string s = p ? p : "{\"error\":\"internal\"}";
        if (p) cJSON_free(p);
        send_json(fd, status, s);
    }

    void handle_client(int fd) {
        HttpRequest req;
        if (!read_http_request(fd, req)) return;

        if (req.method == "GET" && req.path == "/") {
            send_response(fd, 200, "OK", "text/html; charset=utf-8", kWebUiHtml, sizeof(kWebUiHtml) - 1);
            return;
        }
        if (req.method == "GET" && req.path == "/api/summary") {
            send_json(fd, 200, store_.summary_json());
            return;
        }
        if (req.method == "GET" && req.path == "/api/games") {
            std::string filter = req.query.count("filter") ? req.query["filter"] : "all";
            std::string q = req.query.count("q") ? req.query["q"] : "";
            int offset = req.query.count("offset") ? std::atoi(req.query["offset"].c_str()) : 0;
            int limit = req.query.count("limit") ? std::atoi(req.query["limit"].c_str()) : 200;
            send_json(fd, 200, store_.games_json(filter, q, offset, limit));
            return;
        }
        if (req.method == "GET" && req.path == "/api/game") {
            std::string npwr = req.query.count("npwr") ? req.query["npwr"] : "";
            if (!is_valid_npwr(npwr)) {
                send_json_error(fd, 400, "Invalid NPWR");
                return;
            }
            std::string out;
            if (!store_.game_detail_json(npwr, out)) {
                send_json_error(fd, 404, "Title not found");
                return;
            }
            send_json(fd, 200, out);
            return;
        }
        if (req.method == "GET" && req.path == "/api/icon") {
            std::string npwr = req.query.count("npwr") ? req.query["npwr"] : "";
            std::string ucp;
            std::vector<uint8_t> img;
            std::string mime;
            if (is_valid_npwr(npwr) && store_.find_ucp_path(npwr, ucp) && extract_ucp_png(ucp, "icon0", img)) {
                send_response(fd, 200, "OK", "image/png",
                              reinterpret_cast<const char *>(img.data()), img.size());
            } else if (is_valid_npwr(npwr) && store_.load_cached_icon(npwr, img, mime)) {
                send_response(fd, 200, "OK", mime.c_str(),
                              reinterpret_cast<const char *>(img.data()), img.size());
            } else {
                send_response(fd, 404, "Not Found", "text/plain", "not found", 9);
            }
            return;
        }
        if (req.method == "POST" && req.path == "/api/icon") {
            std::string npwr = req.query.count("npwr") ? req.query["npwr"] : "";
            std::string err;
            if (!store_.save_cached_icon(npwr, req.body, err)) {
                send_json_error(fd, 400, err);
                return;
            }
            send_json(fd, 200, "{\"ok\":true}");
            return;
        }
        if (req.method == "GET" && req.path == "/api/tropicon") {
            std::string npwr = req.query.count("npwr") ? req.query["npwr"] : "";
            int id = req.query.count("id") ? std::atoi(req.query["id"].c_str()) : -1;
            std::string ucp;
            if (id >= 0 && is_valid_npwr(npwr) && store_.find_ucp_path(npwr, ucp)) {
                char buf4[32], buf3[32];
                std::snprintf(buf4, sizeof(buf4), "trop%04d.png", id);
                std::snprintf(buf3, sizeof(buf3), "trop%03d.png", id);
                std::vector<uint8_t> png;
                if (extract_ucp_png(ucp, buf4, png) || extract_ucp_png(ucp, buf3, png)) {
                    send_response(fd, 200, "OK", "image/png",
                                  reinterpret_cast<const char *>(png.data()), png.size());
                    return;
                }
            }
            send_response(fd, 404, "Not Found", "text/plain", "not found", 9);
            return;
        }
        if (req.method == "GET" && req.path == "/api/psn/export") {
            std::string data = store_.export_psn_json();
            send_response(fd, 200, "OK", "application/json; charset=utf-8", data.data(), data.size(),
                          "Content-Disposition: attachment; filename=\"psn-trophies.json\"\r\n");
            return;
        }
        if (req.method == "POST" && req.path == "/api/profile") {
            detail::JsonPtr j(cJSON_ParseWithLength(req.body.data(), req.body.size()));
            std::string uid = detail::jstr(j.get(), "uid");
            store_.set_active_uid(uid);
            send_json(fd, 200, "{\"ok\":true}");
            return;
        }
        if (req.method == "POST" && req.path == "/api/rescan") {
            store_.rescan_local();
            send_json(fd, 200, "{\"ok\":true}");
            return;
        }
        if (req.method == "POST" && req.path == "/api/psn/upload") {
            std::string err;
            if (!store_.apply_psn_json_upload(req.body, err, true)) {
                send_json_error(fd, 400, err);
                return;
            }
            send_json(fd, 200, "{\"ok\":true}");
            return;
        }
        if (req.method == "POST" && req.path == "/api/psn/fetch") {
            detail::JsonPtr j(cJSON_ParseWithLength(req.body.data(), req.body.size()));
            std::string npsso = detail::jstr(j.get(), "npsso");
            std::string target_online_id = detail::jstr(j.get(), "targetOnlineId");
            if (npsso.empty()) {
                send_json_error(fd, 400, "Missing 'npsso' field");
                return;
            }
            std::lock_guard<std::mutex> lk(fetch_mu_);
            if (store_.is_fetch_active()) {
                send_json_error(fd, 409, "A PSN import is already running");
                return;
            }
            if (fetch_thread_.joinable()) {
                fetch_thread_.join();
            }
            store_.update_fetch_progress(
                PsnFetchProgress{true, false, "auth", "Starting Sony PSN fetch...", 0, 0, ""});
            fetch_thread_ = std::thread([this, npsso, target_online_id]() {
                PsnLibrary lib;
                std::string err;
                bool ok = fetch_psn_live_with_npsso(
                    npsso, lib, err,
                    [this](const PsnFetchProgress &p) { store_.update_fetch_progress(p); },
                    target_online_id);
                if (ok) {
                    store_.set_psn_library(std::move(lib), true);
                }
            });
            send_json(fd, 200, "{\"ok\":true,\"started\":true}");
            return;
        }
        if (req.method == "POST" && req.path == "/api/shutdown") {
            send_json(fd, 200, "{\"ok\":true}");
            stop();
            return;
        }

        send_response(fd, 404, "Not Found", "text/plain", "Not Found", 9);
    }

    TrophyStore &store_;
    std::string cache_path_;
    int port_ = 5912;
    int listen_fd_ = -1;
    std::atomic<bool> running_{false};
    std::mutex fetch_mu_;
    std::thread fetch_thread_;
};

} // namespace trophy_viewer
