#include "http_server.hpp"
#include "local_scanner.hpp"
#include "media_shortcut.hpp"
#include "psn_client.hpp"
#include "t2pd_reader.hpp"
#include "trophy_store.hpp"

#include <arpa/inet.h>
#include <cassert>
#include <cstdio>
#include <cstring>
#include <netinet/in.h>
#include <openssl/sha.h>
#include <sqlite3.h>
#include <string>
#include <sys/socket.h>
#include <sys/stat.h>
#include <thread>
#include <unistd.h>
#include <vector>

namespace {

void write_u32_be(uint8_t *dst, uint32_t v) {
    dst[0] = static_cast<uint8_t>((v >> 24) & 0xff);
    dst[1] = static_cast<uint8_t>((v >> 16) & 0xff);
    dst[2] = static_cast<uint8_t>((v >> 8) & 0xff);
    dst[3] = static_cast<uint8_t>(v & 0xff);
}

void write_u64_be(uint8_t *dst, uint64_t v) {
    for (int i = 0; i < 8; ++i) dst[i] = static_cast<uint8_t>((v >> (56 - i * 8)) & 0xff);
}

std::vector<uint8_t> build_synthetic_t2pd(const std::string &npwr) {
    // 2 logical blocks of 1024 bytes -> total 64 + 2 * 1056 = 2176 bytes
    constexpr size_t kBlocks = 2;
    std::vector<uint8_t> logical(kBlocks * 1024, 0);
    std::memcpy(logical.data(), "T2TD", 4);
    write_u32_be(&logical[4], 0x10000);
    write_u32_be(&logical[8], 9);

    // Section 0: type 0x800, size 80 (stride 96), count 2, off 0x300
    write_u32_be(&logical[0x30 + 0], 0x800);
    write_u32_be(&logical[0x30 + 4], 80);
    write_u32_be(&logical[0x30 + 12], 2);
    write_u64_be(&logical[0x30 + 16], 0x300);

    // Sections 1..8: dummy valid bounds
    for (int i = 1; i < 9; ++i) {
        size_t p = 0x30 + static_cast<size_t>(i) * 32;
        write_u32_be(&logical[p + 0], static_cast<uint32_t>(i));
        write_u32_be(&logical[p + 4], 4);
        write_u32_be(&logical[p + 12], 1);
        write_u64_be(&logical[p + 16], 0x280);
    }

    // Account hex 0123456789abcdef and uid 10000001 read from buf[0x200..0x20b] = logical[0x1C0..0x1Cb]
    const uint8_t acct[8] = {0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef};
    const uint8_t uidb[4] = {0x10, 0x00, 0x00, 0x01};
    std::memcpy(&logical[0x200 - 64], acct, 8);
    std::memcpy(&logical[0x208 - 64], uidb, 4);

    // NPWR at logical[0x260] with NUL at 0x26c
    std::memcpy(&logical[0x260], npwr.data(), std::min<size_t>(npwr.size(), 12));

    // Entry 0 unlocked at 2026-08-10T16:36:39Z
    const uint64_t t_us = (1786379799ULL + 62135596800ULL) * 1000000ULL;
    write_u32_be(&logical[0x300 + 16], 0);
    write_u32_be(&logical[0x300 + 20], 1);
    write_u64_be(&logical[0x300 + 32], t_us);

    // Entry 1 locked
    write_u32_be(&logical[0x300 + 96 + 16], 1);
    write_u32_be(&logical[0x300 + 96 + 20], 0);

    std::vector<uint8_t> buf(64 + kBlocks * 1056, 0);
    std::memcpy(buf.data(), "T2PD", 4);
    write_u32_be(&buf[4], 0x10000);
    write_u64_be(&buf[8], 1056);
    write_u64_be(&buf[32], kBlocks);

    for (size_t i = 0; i < kBlocks; ++i) {
        uint8_t *dst = &buf[64 + i * 1056];
        std::memcpy(dst, &logical[i * 1024], 1024);
        SHA256(dst, 1024, dst + 1024);
    }
    return buf;
}

void write_bytes(const std::string &path, const void *data, size_t len) {
    size_t slash = path.find_last_of('/');
    if (slash != std::string::npos) trophy_viewer::ensure_dir_recursive(path.substr(0, slash));
    FILE *f = std::fopen(path.c_str(), "wb");
    assert(f != nullptr);
    assert(std::fwrite(data, 1, len, f) == len);
    std::fclose(f);
}

std::vector<uint8_t> build_synthetic_ucp() {
    const std::string conf =
        "{\"trophyNpCommId\":\"NPWR21175_00\",\"trophySetVersion\":\"01.00\","
        "\"trophies\":[{\"id\":0,\"grade\":\"P\",\"hidden\":false},{\"id\":1,\"grade\":\"B\",\"hidden\":true}]}";
    const std::string meta =
        "{\"trophyTitleName\":\"Synthetic PS5 Game\","
        "\"metadata\":[{\"trophyId\":0,\"trophyName\":\"Master\",\"trophyDetail\":\"All done\"},"
        "{\"trophyId\":1,\"trophyName\":\"Secret\",\"trophyDetail\":\"Hidden step\"}]}";
    const uint8_t png_bytes[] = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00};

    struct Entry { std::string name; std::vector<uint8_t> data; };
    std::vector<Entry> entries = {
        {"tropconf.json", std::vector<uint8_t>(conf.begin(), conf.end())},
        {"tropmeta_en-US.json", std::vector<uint8_t>(meta.begin(), meta.end())},
        {"icon0.png", std::vector<uint8_t>(png_bytes, png_bytes + sizeof(png_bytes))},
        {"trop0000.png", std::vector<uint8_t>(png_bytes, png_bytes + sizeof(png_bytes))}
    };

    const uint32_t count = static_cast<uint32_t>(entries.size());
    const uint64_t data_start = 96ULL + uint64_t(count) * 64ULL;
    std::vector<uint8_t> out(data_start, 0);

    write_u32_be(&out[0], 0xb228c60aU);
    write_u32_be(&out[4], 1);
    write_u32_be(&out[16], count);
    write_u32_be(&out[20], 64);

    uint64_t cur_off = data_start;
    for (size_t i = 0; i < entries.size(); ++i) {
        size_t pos = 96 + i * 64;
        std::memcpy(&out[pos], entries[i].name.data(), std::min<size_t>(entries[i].name.size(), 32));
        write_u64_be(&out[pos + 32], cur_off);
        write_u64_be(&out[pos + 40], entries[i].data.size());
        out.insert(out.end(), entries[i].data.begin(), entries[i].data.end());
        cur_off += entries[i].data.size();
    }
    return out;
}

void create_synthetic_ps4_db(const std::string &db_path) {
    size_t slash = db_path.find_last_of('/');
    if (slash != std::string::npos) trophy_viewer::ensure_dir_recursive(db_path.substr(0, slash));
    std::remove(db_path.c_str());

    sqlite3 *db = nullptr;
    assert(sqlite3_open(db_path.c_str(), &db) == SQLITE_OK);
    const char *sql =
        "CREATE TABLE tbl_trophy_title (id INTEGER PRIMARY KEY, trophy_title_id TEXT, title TEXT, "
        "trophy_num INTEGER, unlocked_trophy_num INTEGER, platinum_num INTEGER, gold_num INTEGER, "
        "silver_num INTEGER, bronze_num INTEGER);"
        "CREATE TABLE tbl_trophy_flag (title_id INTEGER, trophyid INTEGER, grade INTEGER, "
        "unlocked INTEGER, time_unlocked TEXT, title TEXT, description TEXT);"
        "INSERT INTO tbl_trophy_title VALUES (1, 'NPWR88888_00', 'Local PS4 Exclusive', 2, 1, 0, 1, 0, 0);"
        "INSERT INTO tbl_trophy_flag VALUES (1, 0, 2, 1, '2026-09-01T12:00:00Z', 'Gold PS4', 'Beat boss');"
        "INSERT INTO tbl_trophy_flag VALUES (1, 1, 4, 0, '', 'Bronze PS4', 'Do extra');";
    char *err = nullptr;
    assert(sqlite3_exec(db, sql, nullptr, nullptr, &err) == SQLITE_OK);
    sqlite3_close(db);
}

std::string http_request_local(int port, const std::string &raw_req) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    assert(fd >= 0);
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(static_cast<uint16_t>(port));
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    assert(connect(fd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) == 0);

    size_t sent = 0;
    while (sent < raw_req.size()) {
        ssize_t n = send(fd, raw_req.data() + sent, raw_req.size() - sent, 0);
        assert(n > 0);
        sent += static_cast<size_t>(n);
    }
    std::string resp;
    char buf[4096];
    for (;;) {
        ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n <= 0) break;
        resp.append(buf, static_cast<size_t>(n));
    }
    close(fd);
    return resp;
}

} // namespace

int main() {
    std::printf("[test] 1. Synthetic T2PD & UCP & PS4 DB local scanner test...\n");
    std::string root = "/tmp/ps5_tv_test_" + std::to_string(getpid());
    auto dat = build_synthetic_t2pd("NPWR21175_00");
    auto ucp = build_synthetic_ucp();

    std::string err;
    trophy_viewer::ParsedDat parsed;
    assert(trophy_viewer::parse_trptitle_dat(dat, parsed, err));
    assert(parsed.npwr == "NPWR21175_00");
    assert(parsed.account_hex == "0123456789abcdef");
    assert(parsed.uid == "10000001");
    assert(parsed.trophies.size() == 2);
    assert(parsed.trophies[0].earned);
    assert(!parsed.trophies[1].earned);
    assert(parsed.trophies[0].unlocked_at == "2026-08-10T16:36:39Z");

    write_bytes(root + "/user/home/10000001/trophy2/nobackup/data/NPWR21175_00/TRPTITLE.DAT", dat.data(), dat.size());
    std::string ucp_path = root + "/user/trophy2/nobackup/conf/NPWR21175_00/TROPHY.UCP";
    write_bytes(ucp_path, ucp.data(), ucp.size());
    create_synthetic_ps4_db(root + "/user/home/10000001/trophy/db/trophy_local.db");

    // Synthetic PS4 TROPHY.TRP with magic 0xDCA24D00 and uppercase ICON0.PNG
    auto trp = ucp;
    write_u32_be(&trp[0], 0xDCA24D00U);
    write_u32_be(&trp[4], 3);
    std::string trp_path = root + "/user/trophy/conf/NPWR88888_00/TROPHY.TRP";
    write_bytes(trp_path, trp.data(), trp.size());

    std::vector<uint8_t> png_out;
    assert(trophy_viewer::extract_ucp_png(ucp_path, "icon0", png_out));
    assert(png_out.size() > 4 && png_out[0] == 0x89 && png_out[1] == 'P');
    assert(trophy_viewer::extract_ucp_png(ucp_path, "trop0000.png", png_out));
    assert(trophy_viewer::extract_ucp_png(trp_path, "icon0", png_out));

    auto scan = trophy_viewer::scan_local_ps5(root);
    assert(scan.ucp_paths_by_npwr.count("NPWR88888_00") == 1);
    assert(scan.profiles.size() == 1);
    assert(scan.profiles[0].uid == "10000001");
    assert(scan.profiles[0].ps5_games == 1);
    assert(scan.profiles[0].ps4_games == 1);
    assert(scan.profiles[0].total_earned == 2); // 1 PS5 P + 1 PS4 G
    assert(scan.profiles[0].platinum == 1 && scan.profiles[0].gold == 1);

    std::printf("[test] 2. Multi-platform PSN JSON export parsing test...\n");
    const std::string sample_psn_json = R"JSON({
      "account": {"accountHex": "0123456789abcdef", "accountId": "81985529216486895", "onlineId": "SamplePlayer"},
      "exportedAt": "2026-08-15T12:00:00Z",
      "schema": "ps5-trophy-sync.psn-export",
      "version": 1,
      "titles": [
        {
          "schema": "kik-trophy.psn-backup",
          "title": {"name": "Sample PS5 Title", "npCommunicationId": "NPWR21175_00", "npServiceName": "trophy2", "platform": "PS5,PSPC", "trophySetVersion": "01.00", "iconUrl": "https://image.api.playstation.com/ps5.png"},
          "trophies": [
            {"id": 0, "grade": "P", "hidden": false, "earned": false, "name": "Master", "description": "Collect all"},
            {"id": 1, "grade": "B", "hidden": false, "earned": true, "earnedDateTime": "2026-08-10T16:36:39Z", "name": "First", "description": "Start"}
          ]
        },
        {
          "schema": "kik-trophy.psn-backup",
          "title": {"name": "Sample PS4 Title", "npCommunicationId": "NPWR33333_00", "npServiceName": "trophy", "platform": "PS4", "trophySetVersion": "01.00"},
          "trophies": [
            {"id": 0, "grade": "G", "hidden": false, "earned": true, "earnedDateTime": "2026-07-01T10:00:00Z", "name": "Gold", "description": "Win"},
            {"id": 1, "grade": "S", "hidden": false, "earned": true, "earnedDateTime": "2026-07-02T10:00:00Z", "name": "Silver", "description": "Clear"}
          ]
        },
        {
          "schema": "kik-trophy.psn-backup",
          "title": {"name": "Sample PS3 Title", "npCommunicationId": "NPWR44444_00", "npServiceName": "trophy", "platform": "PS3", "trophySetVersion": "01.00"},
          "trophies": [
            {"id": 0, "grade": "B", "hidden": false, "earned": true, "earnedDateTime": "2025-01-01T00:00:00Z", "name": "Old", "description": "Play"}
          ]
        }
      ]
    })JSON";

    trophy_viewer::PsnLibrary real_psn;
    assert(trophy_viewer::parse_psn_export_json(sample_psn_json, real_psn, err, "fixture"));
    assert(real_psn.loaded);
    assert(real_psn.account.online_id == "SamplePlayer");
    assert(real_psn.account.account_hex == "0123456789abcdef");
    assert(real_psn.titles.size() == 3);
    assert(real_psn.titles[0].icon_url == "https://image.api.playstation.com/ps5.png");

    trophy_viewer::TrophyStore store(root + "/cache/psn-trophies.json", root);
    store.rescan_local();
    store.set_psn_library(real_psn, true);

    auto rep = store.report_copy();
    std::printf("[test]    PSN=%d (P=%d G=%d S=%d B=%d) | Local=%d | Combined=%d (overlap=%d)\n",
                rep.psn.earned_trophies, rep.psn.platinum, rep.psn.gold, rep.psn.silver, rep.psn.bronze,
                rep.local.earned_trophies, rep.combined.earned_trophies, rep.both_trophies);
    assert(rep.psn.earned_trophies == 4);
    assert(rep.psn.platinum == 0 && rep.psn.gold == 1 && rep.psn.silver == 1 && rep.psn.bronze == 2);
    assert(rep.local.earned_trophies == 2);
    // NPWR21175_00 trophy 0 (P) is false on PSN & true locally (+1), plus local NPWR88888_00 G (+1) -> 4 + 2 = 6
    assert(rep.combined.earned_trophies == 6);
    assert(rep.local_only_trophies == 2);

    std::printf("[test] 3. Deduplication overlap check (same trophy earned on BOTH PSN and Local)...\n");
    // Mark trophy 1 of NPWR21175_00 (earned on PSN!) as also earned locally in a custom library
    trophy_viewer::PsnLibrary tiny_psn;
    tiny_psn.loaded = true;
    tiny_psn.account = real_psn.account;
    trophy_viewer::PsnGameRecord pg;
    pg.npwr = "NPWR21175_00";
    pg.platform = "PS5";
    pg.name = "Sample PS5 Title";
    pg.trophies = {
        {0, "P", false, true, "2026-08-10T16:36:39Z", "T0", "", ""},
        {1, "B", false, true, "2026-08-10T16:37:00Z", "T1", "", ""}
    };
    pg.earned_total = 2; pg.defined_total = 2; pg.platinum = 1; pg.bronze = 1;
    tiny_psn.titles.push_back(pg);
    auto comb2 = trophy_viewer::build_combined_report(scan, tiny_psn, "10000001");
    // PSN=2 (P+B), Local=2 (P in NPWR21175_00 + G in NPWR88888_00), Overlap=1 (P id=0) -> Combined = 3 (P+B+G)
    assert(comb2.psn.earned_trophies == 2);
    assert(comb2.local.earned_trophies == 2);
    assert(comb2.both_trophies == 1);
    assert(comb2.psn_only_trophies == 1);
    assert(comb2.local_only_trophies == 1);
    assert(comb2.combined.earned_trophies == 3);

    std::printf("[test] 4. Live HTTP server endpoints test...\n");
    trophy_viewer::HttpServer srv(store, root + "/cache/psn-trophies.json");
    assert(srv.bind_and_listen(0));
    int port = srv.bound_port();
    std::thread srv_thr([&]() { srv.run_loop(); });

    std::string r_home = http_request_local(port, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n");
    assert(r_home.find("200 OK") != std::string::npos);
    assert(r_home.find("PS5 Trophy Viewer") != std::string::npos);
    assert(r_home.find("targetOnlineIdInput") != std::string::npos);

    std::string fetch_body = "{\"npsso\":\"1234567890abcdef1234567890abcdef\",\"targetOnlineId\":\"SamplePlayer\"}";
    std::string r_fetch = http_request_local(
        port, "POST /api/psn/fetch HTTP/1.1\r\nHost: localhost\r\nContent-Length: " +
                  std::to_string(fetch_body.size()) + "\r\n\r\n" + fetch_body);
    assert(r_fetch.find("\"started\":true") != std::string::npos);

    std::string r_sum = http_request_local(port, "GET /api/summary HTTP/1.1\r\nHost: localhost\r\n\r\n");
    assert(r_sum.find("\"earnedTrophies\":4") != std::string::npos);
    assert(r_sum.find("\"earnedTrophies\":6") != std::string::npos);

    std::string r_games = http_request_local(port, "GET /api/games?filter=local_only HTTP/1.1\r\nHost: localhost\r\n\r\n");
    assert(r_games.find("NPWR88888_00") != std::string::npos);

    std::string r_det = http_request_local(port, "GET /api/game?npwr=NPWR21175_00 HTTP/1.1\r\nHost: localhost\r\n\r\n");
    assert(r_det.find("Sample PS5 Title") != std::string::npos);

    // Cache a PNG icon for a PSN-only NPWR and verify GET /api/icon serves it offline
    const std::string tiny_png("\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR", 16);
    std::string r_put_ico = http_request_local(
        port, "POST /api/icon?npwr=NPWR77777_00 HTTP/1.1\r\nHost: localhost\r\nContent-Length: " +
                  std::to_string(tiny_png.size()) + "\r\n\r\n" + tiny_png);
    assert(r_put_ico.find("\"ok\":true") != std::string::npos);
    std::string r_get_ico = http_request_local(port, "GET /api/icon?npwr=NPWR77777_00 HTTP/1.1\r\nHost: localhost\r\n\r\n");
    assert(r_get_ico.find("200 OK") != std::string::npos && r_get_ico.find("image/png") != std::string::npos);

    std::string r_stop = http_request_local(port, "POST /api/shutdown HTTP/1.1\r\nHost: localhost\r\nContent-Length: 2\r\n\r\n{}");
    assert(r_stop.find("\"ok\":true") != std::string::npos);

    srv_thr.join();

    assert(trophy_viewer::normalize_npsso_input("  {\"npsso\":\"abcd1234\"} \n") == "abcd1234");
    assert(trophy_viewer::normalize_npsso_input(" \"abcd1234\" ") == "abcd1234");

    auto shortcut1 = trophy_viewer::register_ps5_media_shortcut(5912, root);
    assert(shortcut1.files_ok && !shortcut1.files_matched);
    auto shortcut2 = trophy_viewer::register_ps5_media_shortcut(5912, root);
    assert(shortcut2.files_ok && shortcut2.already_existed && shortcut2.files_matched);

    // Cleanup /tmp test dir
    std::string rm_cmd = "rm -rf " + root;
    std::system(rm_cmd.c_str());

    std::printf("[test] ALL HOST TESTS PASSED!\n");
    return 0;
}
