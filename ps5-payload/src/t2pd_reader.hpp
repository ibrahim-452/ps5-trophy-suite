#pragma once

#include "cJSON.h"
#include <openssl/sha.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <fstream>
#include <map>
#include <string>
#include <vector>

namespace trophy_viewer {

inline uint32_t read_be32(const uint8_t *p) {
    return (uint32_t(p[0]) << 24) | (uint32_t(p[1]) << 16) |
           (uint32_t(p[2]) << 8) | uint32_t(p[3]);
}

inline uint64_t read_be64(const uint8_t *p) {
    return (uint64_t(read_be32(p)) << 32) | uint64_t(read_be32(p + 4));
}

inline std::string hex_lower(const uint8_t *p, size_t len) {
    static const char *kHex = "0123456789abcdef";
    std::string out;
    out.reserve(len * 2);
    for (size_t i = 0; i < len; ++i) {
        out.push_back(kHex[(p[i] >> 4) & 0xf]);
        out.push_back(kHex[p[i] & 0xf]);
    }
    return out;
}

inline bool is_valid_npwr(const std::string &s) {
    if (s.size() != 12) return false;
    if (s.compare(0, 4, "NPWR") != 0 || s[9] != '_') return false;
    for (size_t i = 4; i < 9; ++i) {
        if (s[i] < '0' || s[i] > '9') return false;
    }
    return (s[10] >= '0' && s[10] <= '9' && s[11] >= '0' && s[11] <= '9');
}

inline std::string iso_from_ps5_ticks(uint64_t ticks) {
    constexpr uint64_t kEpochOffsetUs = 62135596800000000ULL;
    if (ticks == 0 || ticks < kEpochOffsetUs) return "";
    uint64_t us = ticks - kEpochOffsetUs;
    time_t sec = static_cast<time_t>(us / 1000000ULL);
    uint32_t ms = static_cast<uint32_t>((us % 1000000ULL) / 1000ULL);
    struct tm tm_utc{};
    if (!gmtime_r(&sec, &tm_utc)) return "";
    char buf[40];
    if (ms > 0) {
        std::snprintf(buf, sizeof(buf), "%04d-%02d-%02dT%02d:%02d:%02d.%03uZ",
                      tm_utc.tm_year + 1900, tm_utc.tm_mon + 1, tm_utc.tm_mday,
                      tm_utc.tm_hour, tm_utc.tm_min, tm_utc.tm_sec, ms);
    } else {
        std::snprintf(buf, sizeof(buf), "%04d-%02d-%02dT%02d:%02d:%02dZ",
                      tm_utc.tm_year + 1900, tm_utc.tm_mon + 1, tm_utc.tm_mday,
                      tm_utc.tm_hour, tm_utc.tm_min, tm_utc.tm_sec);
    }
    return std::string(buf);
}

inline bool read_file_bounded(const std::string &path, size_t max_bytes, std::vector<uint8_t> &out) {
    out.clear();
    std::ifstream ifs(path, std::ios::binary | std::ios::ate);
    if (!ifs) return false;
    std::streamsize sz = ifs.tellg();
    if (sz <= 0 || static_cast<size_t>(sz) > max_bytes) return false;
    out.resize(static_cast<size_t>(sz));
    ifs.seekg(0, std::ios::beg);
    return static_cast<bool>(ifs.read(reinterpret_cast<char *>(out.data()), sz));
}

struct DatTrophy {
    int id = 0;
    bool earned = false;
    uint32_t flags = 0;
    uint64_t ticks = 0;
    std::string unlocked_at;
};

struct ParsedDat {
    std::string npwr;
    std::string uid;
    std::string account_hex;
    std::string catalog_hash;
    int blocks = 0;
    int total = 0;
    int earned = 0;
    std::vector<DatTrophy> trophies;
};

inline bool parse_trptitle_dat(const std::vector<uint8_t> &buf, ParsedDat &out, std::string &err) {
    constexpr size_t kMinDat = 1120;
    constexpr size_t kMaxDat = 1024 * 1024;
    if (buf.size() < kMinDat || buf.size() > kMaxDat) {
        err = "DAT size out of bounds";
        return false;
    }
    if (std::memcmp(buf.data(), "T2PD", 4) != 0 || read_be32(&buf[4]) != 0x10000) {
        err = "Not a T2PD v1 TRPTITLE.DAT";
        return false;
    }
    uint64_t stride = read_be64(&buf[8]);
    if (stride != 1056 || (buf.size() - 64) % 1056 != 0) {
        err = "Invalid T2PD block stride";
        return false;
    }
    size_t blocks = (buf.size() - 64) / 1056;
    if (read_be64(&buf[32]) != blocks) {
        err = "Inconsistent T2PD block count";
        return false;
    }

    std::vector<uint8_t> logical(blocks * 1024, 0);
    for (size_t i = 0; i < blocks; ++i) {
        const uint8_t *p = &buf[64 + i * 1056];
        uint8_t digest[SHA256_DIGEST_LENGTH];
        SHA256(p, 1024, digest);
        // Accept all-zero empty blocks if stored hash is also zero (matching PS5/Trophy Manager behavior),
        // or exact SHA-256 match.
        bool sha_ok = (std::memcmp(digest, p + 1024, 32) == 0);
        if (!sha_ok) {
            bool all_zero = true;
            for (size_t k = 0; k < 1056; ++k) {
                if (p[k] != 0) { all_zero = false; break; }
            }
            if (!all_zero) {
                err = "SHA-256 mismatch in T2PD block";
                return false;
            }
        }
        std::memcpy(&logical[i * 1024], p, 1024);
    }

    if (std::memcmp(logical.data(), "T2TD", 4) != 0 ||
        read_be32(&logical[4]) != 0x10000 ||
        read_be32(&logical[8]) != 9) {
        err = "Unsupported T2TD structure";
        return false;
    }

    uint32_t state_count = 0;
    size_t state_off = 0;
    bool found_state = false;
    for (int i = 0; i < 9; ++i) {
        size_t p = 0x30 + static_cast<size_t>(i) * 32;
        uint32_t type = read_be32(&logical[p]);
        uint32_t size = read_be32(&logical[p + 4]);
        uint32_t count = read_be32(&logical[p + 12]);
        uint64_t off = read_be64(&logical[p + 16]);
        if (size == 0 || count == 0 || count > 1024 ||
            off > logical.size() ||
            static_cast<uint64_t>(count) * (static_cast<uint64_t>(size) + 16ULL) > logical.size() - off) {
            err = "T2TD section out of bounds";
            return false;
        }
        if (type == 0x800 && size == 80) {
            found_state = true;
            state_count = count;
            state_off = static_cast<size_t>(off);
        }
    }

    if (!found_state) {
        err = "Missing 0x800 progress section";
        return false;
    }
    if (logical.size() < 0x26d || logical[0x26c] != 0) {
        err = "Invalid NPWR offset";
        return false;
    }
    std::string npwr(reinterpret_cast<const char *>(&logical[0x260]), 12);
    if (!is_valid_npwr(npwr)) {
        err = "Invalid NPWR string";
        return false;
    }

    out = ParsedDat{};
    out.npwr = npwr;
    out.account_hex = hex_lower(&buf[0x200], 8);
    out.uid = hex_lower(&buf[0x208], 4);
    out.catalog_hash = hex_lower(&buf[0x250], 20);
    out.blocks = static_cast<int>(blocks);
    out.total = static_cast<int>(state_count);

    for (uint32_t i = 0; i < state_count; ++i) {
        size_t p = state_off + static_cast<size_t>(i) * 96;
        uint32_t tid = read_be32(&logical[p + 16]);
        uint32_t flags = read_be32(&logical[p + 20]);
        uint64_t ticks = read_be64(&logical[p + 32]);
        DatTrophy t;
        t.id = static_cast<int>(tid);
        t.flags = flags;
        t.earned = (flags & 1U) != 0;
        t.ticks = ticks;
        if (t.earned && ticks > 0) {
            t.unlocked_at = iso_from_ps5_ticks(ticks);
        }
        if (t.earned) out.earned++;
        out.trophies.push_back(std::move(t));
    }
    return true;
}

struct UcpTrophyMeta {
    int id = 0;
    std::string grade = "B";
    bool hidden = false;
    std::string name;
    std::string detail;
};

struct UcpCatalog {
    std::string npwr;
    std::string sha1_hex;
    std::string title;
    std::string version;
    std::map<int, UcpTrophyMeta> trophies;
};

struct UcpIndexEntry {
    std::string name;
    uint64_t offset = 0;
    uint64_t size = 0;
};

inline bool read_ucp_index(const std::string &path, std::vector<UcpIndexEntry> &entries, std::string &sha1_hex) {
    entries.clear();
    sha1_hex.clear();
    std::ifstream ifs(path, std::ios::binary | std::ios::ate);
    if (!ifs) return false;
    std::streamsize total_size = ifs.tellg();
    if (total_size < 96 || total_size > 512LL * 1024 * 1024) return false;
    // Wait: sha1_hex already set for UCP above

    uint8_t hdr[96];
    ifs.seekg(0, std::ios::beg);
    if (!ifs.read(reinterpret_cast<char *>(hdr), 96)) return false;
    uint32_t magic = read_be32(&hdr[0]);
    if (magic == 0xb228c60aU) {
        if (read_be32(&hdr[4]) != 1) return false;
        sha1_hex = hex_lower(&hdr[28], 20);
    } else if (magic == 0xDCA24D00U) {
        sha1_hex.clear();
    } else {
        return false;
    }
    uint32_t count = read_be32(&hdr[16]);
    uint32_t esize = read_be32(&hdr[20]);
    if (count == 0 || count > 4096 || (esize != 64 && esize != 0x40)) return false;
    if (96ULL + uint64_t(count) * 64ULL > static_cast<uint64_t>(total_size)) return false;

    // For UCP (magic == 0xb228c60a), sha1_hex is already populated at +28; keep as-is.
    std::vector<uint8_t> dir(size_t(count) * 64);
    if (!ifs.read(reinterpret_cast<char *>(dir.data()), static_cast<std::streamsize>(dir.size()))) {
        return false;
    }

    for (uint32_t i = 0; i < count; ++i) {
        const uint8_t *e = &dir[size_t(i) * 64];
        size_t nlen = 0;
        while (nlen < 32 && e[nlen] != 0) nlen++;
        UcpIndexEntry item;
        item.name.assign(reinterpret_cast<const char *>(e), nlen);
        item.offset = read_be64(&e[32]);
        item.size = read_be64(&e[40]);
        if (item.offset + item.size <= static_cast<uint64_t>(total_size)) {
            entries.push_back(std::move(item));
        }
    }
    return true;
}

inline bool read_ucp_slice(const std::string &path, uint64_t offset, uint64_t size, std::vector<uint8_t> &out) {
    out.clear();
    if (size == 0 || size > 4 * 1024 * 1024) return false;
    std::ifstream ifs(path, std::ios::binary);
    if (!ifs) return false;
    ifs.seekg(static_cast<std::streamoff>(offset), std::ios::beg);
    out.resize(static_cast<size_t>(size));
    return static_cast<bool>(ifs.read(reinterpret_cast<char *>(out.data()), static_cast<std::streamsize>(size)));
}

inline bool parse_ucp_metadata(const std::string &path, UcpCatalog &out) {
    std::vector<UcpIndexEntry> entries;
    if (!read_ucp_index(path, entries, out.sha1_hex)) return false;

    auto find_entry = [&](const std::string &name) -> const UcpIndexEntry * {
        for (const auto &e : entries) {
            if (e.name == name) return &e;
        }
        return nullptr;
    };

    const UcpIndexEntry *conf_e = find_entry("tropconf.json");
    if (!conf_e) return false;
    std::vector<uint8_t> conf_raw;
    if (!read_ucp_slice(path, conf_e->offset, conf_e->size, conf_raw)) return false;
    conf_raw.push_back(0);
    cJSON *conf = cJSON_Parse(reinterpret_cast<const char *>(conf_raw.data()));
    if (!conf) return false;

    const cJSON *np_item = cJSON_GetObjectItemCaseSensitive(conf, "trophyNpCommId");
    const cJSON *ver_item = cJSON_GetObjectItemCaseSensitive(conf, "trophySetVersion");
    const cJSON *arr = cJSON_GetObjectItemCaseSensitive(conf, "trophies");
    if (!cJSON_IsString(np_item) || !is_valid_npwr(np_item->valuestring) || !cJSON_IsArray(arr)) {
        cJSON_Delete(conf);
        return false;
    }
    out.npwr = np_item->valuestring;
    out.title = out.npwr;
    out.version = cJSON_IsString(ver_item) ? ver_item->valuestring : "?";

    const cJSON *el = nullptr;
    cJSON_ArrayForEach(el, arr) {
        const cJSON *id_j = cJSON_GetObjectItemCaseSensitive(el, "id");
        const cJSON *gr_j = cJSON_GetObjectItemCaseSensitive(el, "grade");
        const cJSON *hd_j = cJSON_GetObjectItemCaseSensitive(el, "hidden");
        int tid = -1;
        if (cJSON_IsNumber(id_j)) tid = id_j->valueint;
        else if (cJSON_IsString(id_j)) tid = std::atoi(id_j->valuestring);
        if (tid < 0) continue;

        UcpTrophyMeta tm;
        tm.id = tid;
        tm.grade = cJSON_IsString(gr_j) ? gr_j->valuestring : "B";
        tm.hidden = cJSON_IsBool(hd_j) ? cJSON_IsTrue(hd_j) : false;
        tm.name = "Trophy #" + std::to_string(tid);
        out.trophies[tid] = std::move(tm);
    }
    cJSON_Delete(conf);

    // Load localized metadata if available
    const char *langs[] = {"tropmeta_en-US.json", "tropmeta_en-GB.json", "tropmeta_es-419.json"};
    const UcpIndexEntry *meta_e = nullptr;
    for (const char *cand : langs) {
        if ((meta_e = find_entry(cand)) != nullptr) break;
    }
    if (!meta_e) {
        for (const auto &e : entries) {
            if (e.name.rfind("tropmeta_", 0) == 0 && e.name.size() > 14 &&
                e.name.compare(e.name.size() - 5, 5, ".json") == 0) {
                meta_e = &e;
                break;
            }
        }
    }
    if (meta_e) {
        std::vector<uint8_t> meta_raw;
        if (read_ucp_slice(path, meta_e->offset, meta_e->size, meta_raw)) {
            meta_raw.push_back(0);
            cJSON *root = cJSON_Parse(reinterpret_cast<const char *>(meta_raw.data()));
            if (root) {
                const cJSON *md = cJSON_GetObjectItemCaseSensitive(root, "metadata");
                const cJSON *tm_obj = md ? cJSON_GetObjectItemCaseSensitive(md, "titleMetadata") : nullptr;
                const cJSON *tname = tm_obj ? cJSON_GetObjectItemCaseSensitive(tm_obj, "name") : nullptr;
                if (cJSON_IsString(tname) && tname->valuestring[0]) {
                    out.title = tname->valuestring;
                }
                const cJSON *tlist = md ? cJSON_GetObjectItemCaseSensitive(md, "trophyMetadata") : nullptr;
                const cJSON *item = nullptr;
                cJSON_ArrayForEach(item, tlist) {
                    const cJSON *id_j = cJSON_GetObjectItemCaseSensitive(item, "id");
                    int tid = -1;
                    if (cJSON_IsNumber(id_j)) tid = id_j->valueint;
                    else if (cJSON_IsString(id_j)) tid = std::atoi(id_j->valuestring);
                    auto it = out.trophies.find(tid);
                    if (it != out.trophies.end()) {
                        const cJSON *n = cJSON_GetObjectItemCaseSensitive(item, "name");
                        const cJSON *d = cJSON_GetObjectItemCaseSensitive(item, "detail");
                        if (cJSON_IsString(n)) it->second.name = n->valuestring;
                        if (cJSON_IsString(d)) it->second.detail = d->valuestring;
                    }
                }
                cJSON_Delete(root);
            }
        }
    }
    return true;
}

inline std::string ascii_lower_str(const std::string &s) {
    std::string out;
    out.reserve(s.size());
    for (unsigned char c : s) {
        out.push_back((c >= 'A' && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : static_cast<char>(c));
    }
    return out;
}

inline bool extract_ucp_png(const std::string &path, const std::string &wanted_name, std::vector<uint8_t> &out) {
    std::vector<UcpIndexEntry> entries;
    std::string sha1;
    if (!read_ucp_index(path, entries, sha1)) return false;

    auto find_ci = [&](const std::string &target_name) -> const UcpIndexEntry * {
        std::string tlow = ascii_lower_str(target_name);
        for (const auto &e : entries) {
            if (ascii_lower_str(e.name) == tlow) return &e;
        }
        return nullptr;
    };

    const UcpIndexEntry *target = nullptr;
    if (wanted_name == "icon0") {
        const char *cands[] = {"icon0_en-us.png", "icon0.png", "icon0_en-gb.png"};
        for (const char *c : cands) {
            if ((target = find_ci(c)) != nullptr) break;
        }
        if (!target) {
            for (const auto &e : entries) {
                std::string elow = ascii_lower_str(e.name);
                if (elow.rfind("icon0", 0) == 0 && elow.size() > 4 &&
                    elow.compare(elow.size() - 4, 4, ".png") == 0) {
                    target = &e;
                    break;
                }
            }
        }
    } else {
        target = find_ci(wanted_name);
    }
    if (!target) return false;
    if (!read_ucp_slice(path, target->offset, target->size, out)) return false;
    static const uint8_t kPng[8] = {0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a};
    return out.size() >= 8 && std::memcmp(out.data(), kPng, 8) == 0;
}

} // namespace trophy_viewer
