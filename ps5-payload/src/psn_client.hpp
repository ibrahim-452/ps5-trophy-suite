#pragma once

#include "cJSON.h"
#include "ca_certs.hpp"
#include "t2pd_reader.hpp"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <sys/stat.h>
#include <vector>

#ifdef CURL_STATICLIB
#include <curl/curl.h>
#endif

namespace trophy_viewer {

struct PsnAccountInfo {
    std::string online_id;
    std::string account_id;
    std::string account_hex;
};

struct PsnTrophyEntry {
    int id = 0;
    std::string grade = "B"; // P, G, S, B
    bool hidden = false;
    bool earned = false;
    std::string earned_at;
    std::string name;
    std::string description;
    std::string icon_url;
};

struct PsnGameRecord {
    std::string npwr;
    std::string np_service_name; // "trophy2" (PS5) or "trophy" (PS4/PS3/Vita)
    std::string platform;        // "PS5", "PS4", "PS5,PSPC", "PS3", "PSVITA", etc.
    std::string name;
    std::string trophy_set_version = "01.00";
    std::string icon_url;
    std::string downloaded_at;
    int defined_total = 0;
    int earned_total = 0;
    int platinum = 0;
    int gold = 0;
    int silver = 0;
    int bronze = 0;
    std::vector<PsnTrophyEntry> trophies;
};

struct PsnLibrary {
    PsnAccountInfo account;
    std::string exported_at;
    std::string source; // "psn-live", "json-upload", "cache", etc.
    std::vector<PsnGameRecord> titles;
    std::vector<std::string> warnings;
    bool loaded = false;
};

struct PsnFetchProgress {
    bool active = false;
    bool ok = false;
    std::string phase = "idle";
    std::string message;
    int current = 0;
    int total = 0;
    std::string current_title;
};

inline std::string normalize_grade_str(const std::string &raw) {
    std::string lower;
    lower.reserve(raw.size());
    for (unsigned char c : raw) {
        lower.push_back(static_cast<char>(std::tolower(c)));
    }
    if (lower == "p" || lower == "platinum") return "P";
    if (lower == "g" || lower == "gold") return "G";
    if (lower == "s" || lower == "silver") return "S";
    return "B";
}

inline std::string account_id_to_hex(const std::string &dec_id) {
    if (dec_id.empty()) return "";
    char *endptr = nullptr;
    unsigned long long val = std::strtoull(dec_id.c_str(), &endptr, 10);
    if (endptr == dec_id.c_str() || *endptr != '\0') return "";
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%016llx", val);
    return std::string(buf);
}

inline std::string current_iso8601_utc() {
    std::time_t now = std::time(nullptr);
    std::tm utc{};
    gmtime_r(&now, &utc);
    char buf[32];
    std::strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", &utc);
    return std::string(buf);
}

inline std::string platform_bucket(const std::string &platform) {
    std::string up;
    up.reserve(platform.size());
    for (unsigned char c : platform) {
        up.push_back(static_cast<char>(std::toupper(c)));
    }
    if (up.find("PS5") != std::string::npos) return "PS5";
    if (up.find("PS4") != std::string::npos) return "PS4";
    if (up.find("PS3") != std::string::npos || up.find("VITA") != std::string::npos || up.find("PSP") != std::string::npos) {
        return "LEGACY";
    }
    return "OTHER";
}

inline void ensure_dir_recursive(const std::string &dir) {
    if (dir.empty()) return;
    std::string cur;
    for (size_t i = 0; i < dir.size(); ++i) {
        cur.push_back(dir[i]);
        if (dir[i] == '/' && cur.size() > 1) {
            mkdir(cur.c_str(), 0755);
        }
    }
    mkdir(dir.c_str(), 0755);
}

namespace detail {

struct CJsonDeleter {
    void operator()(cJSON *p) const {
        if (p) cJSON_Delete(p);
    }
};
using JsonPtr = std::unique_ptr<cJSON, CJsonDeleter>;

inline std::string jstr(const cJSON *obj, const char *key, const char *fallback = "") {
    if (!obj) return fallback;
    const cJSON *item = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (cJSON_IsString(item) && item->valuestring) return std::string(item->valuestring);
    if (cJSON_IsNumber(item)) {
        char buf[64];
        std::snprintf(buf, sizeof(buf), "%.0f", item->valuedouble);
        return std::string(buf);
    }
    return fallback;
}

inline int jint(const cJSON *obj, const char *key, int fallback = 0) {
    if (!obj) return fallback;
    const cJSON *item = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (cJSON_IsNumber(item)) return item->valueint;
    if (cJSON_IsString(item) && item->valuestring) return std::atoi(item->valuestring);
    return fallback;
}

inline bool jbool(const cJSON *obj, const char *key, bool fallback = false) {
    if (!obj) return fallback;
    const cJSON *item = cJSON_GetObjectItemCaseSensitive(obj, key);
    if (cJSON_IsBool(item)) return cJSON_IsTrue(item);
    if (cJSON_IsNumber(item)) return item->valueint != 0;
    return fallback;
}

inline void recompute_psn_game_counts(PsnGameRecord &g) {
    g.platinum = 0;
    g.gold = 0;
    g.silver = 0;
    g.bronze = 0;
    g.earned_total = 0;
    if (!g.trophies.empty()) {
        g.defined_total = static_cast<int>(g.trophies.size());
        for (const auto &t : g.trophies) {
            if (!t.earned) continue;
            g.earned_total++;
            if (t.grade == "P") g.platinum++;
            else if (t.grade == "G") g.gold++;
            else if (t.grade == "S") g.silver++;
            else g.bronze++;
        }
    }
}

inline PsnGameRecord parse_single_psn_title_obj(const cJSON *entry, PsnAccountInfo &fallback_acct) {
    PsnGameRecord g;
    const cJSON *acct_obj = cJSON_GetObjectItemCaseSensitive(entry, "account");
    if (acct_obj && cJSON_IsObject(acct_obj)) {
        if (fallback_acct.online_id.empty()) fallback_acct.online_id = jstr(acct_obj, "onlineId");
        if (fallback_acct.account_id.empty()) fallback_acct.account_id = jstr(acct_obj, "accountId");
        if (fallback_acct.account_hex.empty()) fallback_acct.account_hex = jstr(acct_obj, "accountHex");
    }

    g.downloaded_at = jstr(entry, "downloadedAt");
    const cJSON *title_obj = cJSON_GetObjectItemCaseSensitive(entry, "title");
    const cJSON *src_meta = (title_obj && cJSON_IsObject(title_obj)) ? title_obj : entry;

    g.npwr = jstr(src_meta, "npCommunicationId");
    if (g.npwr.empty()) g.npwr = jstr(src_meta, "npwr");
    g.np_service_name = jstr(src_meta, "npServiceName");
    g.platform = jstr(src_meta, "platform");
    if (g.platform.empty()) g.platform = jstr(src_meta, "trophyTitlePlatform");
    g.name = jstr(src_meta, "name");
    if (g.name.empty()) g.name = jstr(src_meta, "trophyTitleName");
    g.trophy_set_version = jstr(src_meta, "trophySetVersion", "01.00");
    g.icon_url = jstr(src_meta, "iconUrl");
    if (g.icon_url.empty()) g.icon_url = jstr(src_meta, "trophyTitleIconUrl");

    if (g.platform.empty()) {
        g.platform = (g.np_service_name == "trophy2") ? "PS5" : "PS4";
    }
    if (g.np_service_name.empty()) {
        g.np_service_name = (g.platform.find("PS5") != std::string::npos) ? "trophy2" : "trophy";
    }

    const cJSON *trophies_arr = cJSON_GetObjectItemCaseSensitive(entry, "trophies");
    if (cJSON_IsArray(trophies_arr)) {
        const cJSON *t_item = nullptr;
        cJSON_ArrayForEach(t_item, trophies_arr) {
            if (!cJSON_IsObject(t_item)) continue;
            PsnTrophyEntry tr;
            tr.id = jint(t_item, "id", jint(t_item, "trophyId", 0));
            std::string gr = jstr(t_item, "grade");
            if (gr.empty()) gr = jstr(t_item, "trophyType", "B");
            tr.grade = normalize_grade_str(gr);
            tr.hidden = jbool(t_item, "hidden", jbool(t_item, "trophyHidden", false));
            tr.earned = jbool(t_item, "earned", false);
            tr.earned_at = jstr(t_item, "earnedDateTime");
            if (tr.earned_at.empty()) tr.earned_at = jstr(t_item, "earned_at");
            if (!tr.earned_at.empty() && !cJSON_GetObjectItemCaseSensitive(t_item, "earned")) {
                tr.earned = true;
            }
            tr.name = jstr(t_item, "name");
            if (tr.name.empty()) tr.name = jstr(t_item, "trophyName");
            tr.description = jstr(t_item, "description");
            if (tr.description.empty()) tr.description = jstr(t_item, "trophyDetail");
            tr.icon_url = jstr(t_item, "iconUrl");
            if (tr.icon_url.empty()) tr.icon_url = jstr(t_item, "trophyIconUrl");
            g.trophies.push_back(std::move(tr));
        }
        std::sort(g.trophies.begin(), g.trophies.end(),
                  [](const PsnTrophyEntry &a, const PsnTrophyEntry &b) { return a.id < b.id; });
    }

    recompute_psn_game_counts(g);
    return g;
}

} // namespace detail

inline std::string normalize_npsso_input(const std::string &raw) {
    std::string trimmed = raw;
    while (!trimmed.empty() && std::isspace(static_cast<unsigned char>(trimmed.front()))) {
        trimmed.erase(trimmed.begin());
    }
    while (!trimmed.empty() && std::isspace(static_cast<unsigned char>(trimmed.back()))) {
        trimmed.pop_back();
    }
    if (!trimmed.empty() && trimmed.front() == '{') {
        detail::JsonPtr j(cJSON_ParseWithLength(trimmed.data(), trimmed.size()));
        std::string extracted = detail::jstr(j.get(), "npsso");
        if (!extracted.empty()) {
            trimmed = std::move(extracted);
        }
    }
    std::string out;
    out.reserve(trimmed.size());
    for (char c : trimmed) {
        if (!std::isspace(static_cast<unsigned char>(c)) && c != '"' && c != '\'') {
            out.push_back(c);
        }
    }
    return out;
}

inline bool parse_psn_export_json(const std::string &json_text, PsnLibrary &out, std::string &err,
                                  const std::string &source_label = "json") {
    detail::JsonPtr root(cJSON_ParseWithLength(json_text.data(), json_text.size()));
    if (!root || !cJSON_IsObject(root.get())) {
        err = "Invalid JSON payload (expected object)";
        return false;
    }

    PsnLibrary lib;
    lib.source = source_label;
    lib.exported_at = detail::jstr(root.get(), "exportedAt");
    if (lib.exported_at.empty()) lib.exported_at = detail::jstr(root.get(), "downloadedAt");

    const cJSON *acct = cJSON_GetObjectItemCaseSensitive(root.get(), "account");
    if (acct && cJSON_IsObject(acct)) {
        lib.account.online_id = detail::jstr(acct, "onlineId");
        lib.account.account_id = detail::jstr(acct, "accountId");
        lib.account.account_hex = detail::jstr(acct, "accountHex");
    }

    const cJSON *titles = cJSON_GetObjectItemCaseSensitive(root.get(), "titles");
    if (titles && cJSON_IsArray(titles)) {
        const cJSON *entry = nullptr;
        cJSON_ArrayForEach(entry, titles) {
            if (!cJSON_IsObject(entry)) continue;
            PsnGameRecord g = detail::parse_single_psn_title_obj(entry, lib.account);
            if (is_valid_npwr(g.npwr)) {
                lib.titles.push_back(std::move(g));
            } else {
                lib.warnings.push_back("Skipped PSN title entry with invalid npCommunicationId");
            }
        }
    } else if (cJSON_GetObjectItemCaseSensitive(root.get(), "title") &&
               cJSON_GetObjectItemCaseSensitive(root.get(), "trophies")) {
        // Single-title kik-trophy.psn-backup format
        PsnGameRecord g = detail::parse_single_psn_title_obj(root.get(), lib.account);
        if (!is_valid_npwr(g.npwr)) {
            err = "Single-title PSN backup missing valid npCommunicationId";
            return false;
        }
        lib.titles.push_back(std::move(g));
    } else {
        err = "JSON is neither ps5-trophy-sync.psn-export ('titles' array) nor kik-trophy.psn-backup";
        return false;
    }

    if (lib.account.account_hex.empty() && !lib.account.account_id.empty()) {
        lib.account.account_hex = account_id_to_hex(lib.account.account_id);
    }

    lib.loaded = true;
    out = std::move(lib);
    return true;
}

inline std::string serialize_psn_export_json(const PsnLibrary &lib) {
    detail::JsonPtr root(cJSON_CreateObject());
    cJSON *acct = cJSON_AddObjectToObject(root.get(), "account");
    cJSON_AddStringToObject(acct, "accountHex", lib.account.account_hex.c_str());
    cJSON_AddStringToObject(acct, "accountId", lib.account.account_id.c_str());
    cJSON_AddStringToObject(acct, "onlineId", lib.account.online_id.c_str());

    std::string exp_at = lib.exported_at.empty() ? current_iso8601_utc() : lib.exported_at;
    cJSON_AddStringToObject(root.get(), "exportedAt", exp_at.c_str());
    cJSON_AddStringToObject(root.get(), "schema", "ps5-trophy-sync.psn-export");
    cJSON_AddNumberToObject(root.get(), "version", 1);

    cJSON *titles_arr = cJSON_AddArrayToObject(root.get(), "titles");
    for (const auto &g : lib.titles) {
        cJSON *entry = cJSON_CreateObject();
        cJSON_AddItemToArray(titles_arr, entry);

        cJSON *entry_acct = cJSON_AddObjectToObject(entry, "account");
        cJSON_AddStringToObject(entry_acct, "accountHex", lib.account.account_hex.c_str());
        cJSON_AddStringToObject(entry_acct, "accountId", lib.account.account_id.c_str());
        cJSON_AddStringToObject(entry_acct, "onlineId", lib.account.online_id.c_str());

        std::string dl_at = g.downloaded_at.empty() ? exp_at : g.downloaded_at;
        cJSON_AddStringToObject(entry, "downloadedAt", dl_at.c_str());
        cJSON_AddStringToObject(entry, "schema", "kik-trophy.psn-backup");

        cJSON *title_obj = cJSON_AddObjectToObject(entry, "title");
        cJSON_AddStringToObject(title_obj, "name", g.name.c_str());
        cJSON_AddStringToObject(title_obj, "npCommunicationId", g.npwr.c_str());
        cJSON_AddStringToObject(title_obj, "npServiceName", g.np_service_name.c_str());
        cJSON_AddStringToObject(title_obj, "platform", g.platform.c_str());
        cJSON_AddStringToObject(title_obj, "trophySetVersion", g.trophy_set_version.c_str());
        if (!g.icon_url.empty()) {
            cJSON_AddStringToObject(title_obj, "iconUrl", g.icon_url.c_str());
        }

        cJSON *tr_arr = cJSON_AddArrayToObject(entry, "trophies");
        for (const auto &t : g.trophies) {
            cJSON *tobj = cJSON_CreateObject();
            cJSON_AddItemToArray(tr_arr, tobj);
            cJSON_AddStringToObject(tobj, "description", t.description.c_str());
            cJSON_AddBoolToObject(tobj, "earned", t.earned ? 1 : 0);
            if (t.earned && !t.earned_at.empty()) {
                cJSON_AddStringToObject(tobj, "earnedDateTime", t.earned_at.c_str());
            }
            cJSON_AddStringToObject(tobj, "grade", t.grade.c_str());
            cJSON_AddBoolToObject(tobj, "hidden", t.hidden ? 1 : 0);
            cJSON_AddNumberToObject(tobj, "id", t.id);
            cJSON_AddStringToObject(tobj, "name", t.name.c_str());
            if (!t.icon_url.empty()) {
                cJSON_AddStringToObject(tobj, "iconUrl", t.icon_url.c_str());
            }
        }
    }

    char *printed = cJSON_PrintUnformatted(root.get());
    std::string out_str = printed ? printed : "{}";
    if (printed) cJSON_free(printed);
    return out_str;
}

inline bool save_psn_cache_file(const std::string &path, const PsnLibrary &lib, std::string &err) {
    size_t slash = path.find_last_of('/');
    if (slash != std::string::npos) {
        ensure_dir_recursive(path.substr(0, slash));
    }
    std::string json_text = serialize_psn_export_json(lib);
    std::string tmp = path + ".tmp";
    FILE *f = std::fopen(tmp.c_str(), "wb");
    if (!f) {
        err = "Cannot open cache file for write: " + tmp;
        return false;
    }
    size_t written = std::fwrite(json_text.data(), 1, json_text.size(), f);
    std::fclose(f);
    if (written != json_text.size()) {
        std::remove(tmp.c_str());
        err = "Short write saving PSN cache file";
        return false;
    }
    if (std::rename(tmp.c_str(), path.c_str()) != 0) {
        std::remove(tmp.c_str());
        err = "Failed to rename temp PSN cache file";
        return false;
    }
    return true;
}

inline bool load_psn_cache_file(const std::string &path, PsnLibrary &out, std::string &err) {
    std::vector<uint8_t> buf;
    if (!read_file_bounded(path, 64u * 1024u * 1024u, buf)) {
        err = "Cannot read PSN cache file: " + path;
        return false;
    }
    std::string text(reinterpret_cast<const char *>(buf.data()), buf.size());
    return parse_psn_export_json(text, out, err, "cache:" + path);
}

#ifdef CURL_STATICLIB

namespace detail {

struct CurlResp {
    long http_code = 0;
    std::string body;
    std::string location;
    std::string curl_error;
};

inline size_t curl_write_cb(void *ptr, size_t size, size_t nmemb, void *userdata) {
    auto *str = static_cast<std::string *>(userdata);
    size_t bytes = size * nmemb;
    if (str->size() + bytes > 32u * 1024u * 1024u) return 0;
    str->append(static_cast<const char *>(ptr), bytes);
    return bytes;
}

inline size_t curl_header_cb(char *buffer, size_t size, size_t nitems, void *userdata) {
    size_t bytes = size * nitems;
    auto *loc = static_cast<std::string *>(userdata);
    std::string line(buffer, bytes);
    std::string lower;
    lower.reserve(line.size());
    for (unsigned char c : line) lower.push_back(static_cast<char>(std::tolower(c)));
    if (lower.rfind("location:", 0) == 0) {
        std::string val = line.substr(9);
        while (!val.empty() && (val.front() == ' ' || val.front() == '\t')) val.erase(val.begin());
        while (!val.empty() && (val.back() == '\r' || val.back() == '\n' || val.back() == ' ')) val.pop_back();
        *loc = std::move(val);
    }
    return bytes;
}

inline CurlResp curl_request(CURL *curl, const std::string &url,
                             const std::vector<std::string> &headers,
                             const std::string *post_body = nullptr,
                             bool follow_redirects = true) {
    CurlResp resp;
    curl_easy_reset(curl);

    curl_easy_setopt(curl, CURLOPT_URL, url.c_str());
    curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT, 15L);
    curl_easy_setopt(curl, CURLOPT_TIMEOUT, 30L);
    curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, follow_redirects ? 1L : 0L);
    curl_easy_setopt(curl, CURLOPT_ACCEPT_ENCODING, "");
    curl_easy_setopt(curl, CURLOPT_USERAGENT, "com.scee.psxandroid/26.2.0");

    curl_blob ca_blob{};
    ca_blob.data = const_cast<char *>(kEmbeddedCaPem);
    ca_blob.len = kEmbeddedCaPemLen;
    ca_blob.flags = CURL_BLOB_NOCOPY;
    curl_easy_setopt(curl, CURLOPT_CAINFO_BLOB, &ca_blob);
    curl_easy_setopt(curl, CURLOPT_SSL_VERIFYPEER, 1L);
    curl_easy_setopt(curl, CURLOPT_SSL_VERIFYHOST, 2L);

    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, curl_write_cb);
    curl_easy_setopt(curl, CURLOPT_WRITEDATA, &resp.body);
    curl_easy_setopt(curl, CURLOPT_HEADERFUNCTION, curl_header_cb);
    curl_easy_setopt(curl, CURLOPT_HEADERDATA, &resp.location);

    struct curl_slist *hdr_list = nullptr;
    for (const auto &h : headers) {
        hdr_list = curl_slist_append(hdr_list, h.c_str());
    }
    if (hdr_list) {
        curl_easy_setopt(curl, CURLOPT_HTTPHEADER, hdr_list);
    }

    if (post_body != nullptr) {
        curl_easy_setopt(curl, CURLOPT_POST, 1L);
        curl_easy_setopt(curl, CURLOPT_POSTFIELDS, post_body->data());
        curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE, static_cast<long>(post_body->size()));
    }

    CURLcode rc = curl_easy_perform(curl);
    if (rc != CURLE_OK) {
        resp.curl_error = curl_easy_strerror(rc);
    }
    curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &resp.http_code);
    if (hdr_list) curl_slist_free_all(hdr_list);
    return resp;
}

inline std::string extract_query_param(const std::string &url, const std::string &param) {
    size_t q = url.find('?');
    if (q == std::string::npos) return "";
    std::string query = url.substr(q + 1);
    std::string prefix = param + "=";
    size_t pos = 0;
    while (pos < query.size()) {
        size_t amp = query.find('&', pos);
        std::string part = (amp == std::string::npos) ? query.substr(pos) : query.substr(pos, amp - pos);
        if (part.rfind(prefix, 0) == 0) {
            return part.substr(prefix.size());
        }
        if (amp == std::string::npos) break;
        pos = amp + 1;
    }
    return "";
}

} // namespace detail

inline bool resolve_account_id_by_online_id(CURL *curl,
                                              const std::vector<std::string> &bearer_hdr,
                                              const std::string &online_id,
                                              std::string &out_account_id,
                                              std::string &out_online_id,
                                              std::string &out_err) {
    char *esc = curl_easy_escape(curl, online_id.c_str(), static_cast<int>(online_id.size()));
    std::string safe_id = esc ? std::string(esc) : online_id;
    if (esc) curl_free(esc);

    // 1) Legacy userProfile profile2 endpoint (used by psn-api getProfileFromUserName)
    std::string prof_url =
        "https://us-prof.np.community.playstation.net/userProfile/v1/users/" +
        safe_id + "/profile2?fields=npId,onlineId,accountId";
    auto pr = detail::curl_request(curl, prof_url, bearer_hdr);
    if (pr.curl_error.empty() && pr.http_code >= 200 && pr.http_code < 300) {
        detail::JsonPtr pj(cJSON_ParseWithLength(pr.body.data(), pr.body.size()));
        const cJSON *pobj = cJSON_GetObjectItemCaseSensitive(pj.get(), "profile");
        const cJSON *src = (pobj && cJSON_IsObject(pobj)) ? pobj : pj.get();
        std::string aid = detail::jstr(src, "accountId");
        std::string oid = detail::jstr(src, "onlineId");
        if (!aid.empty()) {
            out_account_id = std::move(aid);
            out_online_id = oid.empty() ? online_id : std::move(oid);
            return true;
        }
    }

    // 2) Fallback to m.np.playstation.com universalSearch (SocialAllAccounts)
    detail::JsonPtr sreq(cJSON_CreateObject());
    cJSON_AddStringToObject(sreq.get(), "searchTerm", online_id.c_str());
    cJSON *domains = cJSON_AddArrayToObject(sreq.get(), "domainRequests");
    cJSON *dom = cJSON_CreateObject();
    cJSON_AddItemToArray(domains, dom);
    cJSON_AddStringToObject(dom, "domain", "SocialAllAccounts");
    char *sbody_raw = cJSON_PrintUnformatted(sreq.get());
    std::string sbody = sbody_raw ? sbody_raw : "{}";
    if (sbody_raw) cJSON_free(sbody_raw);

    std::vector<std::string> json_hdr = bearer_hdr;
    json_hdr.push_back("Content-Type: application/json");
    auto sr = detail::curl_request(
        curl, "https://m.np.playstation.com/api/search/v1/universalSearch", json_hdr, &sbody);
    if (sr.curl_error.empty() && sr.http_code >= 200 && sr.http_code < 300) {
        detail::JsonPtr sj(cJSON_ParseWithLength(sr.body.data(), sr.body.size()));
        const cJSON *dres = cJSON_GetObjectItemCaseSensitive(sj.get(), "domainResponses");
        if (cJSON_IsArray(dres)) {
            const cJSON *first = cJSON_GetArrayItem(dres, 0);
            const cJSON *results = first ? cJSON_GetObjectItemCaseSensitive(first, "results") : nullptr;
            std::string wanted_low;
            for (unsigned char c : online_id) wanted_low.push_back(static_cast<char>(std::tolower(c)));
            const cJSON *r_item = nullptr;
            cJSON_ArrayForEach(r_item, results) {
                const cJSON *meta = cJSON_GetObjectItemCaseSensitive(r_item, "socialMetadata");
                if (!cJSON_IsObject(meta)) continue;
                std::string aid = detail::jstr(meta, "accountId");
                std::string oid = detail::jstr(meta, "onlineId");
                std::string oid_low;
                for (unsigned char c : oid) oid_low.push_back(static_cast<char>(std::tolower(c)));
                if (!aid.empty() && (oid_low == wanted_low || out_account_id.empty())) {
                    out_account_id = aid;
                    out_online_id = oid.empty() ? online_id : oid;
                    if (oid_low == wanted_low) return true;
                }
            }
            if (!out_account_id.empty()) return true;
        }
    }

    out_err = "Could not find PSN Online ID '" + online_id + "' (profile2 HTTP " +
              std::to_string(pr.http_code) + ", search HTTP " + std::to_string(sr.http_code) + ")";
    return false;
}

inline bool fetch_psn_live_with_npsso(const std::string &npsso_raw,
                                      PsnLibrary &out_lib,
                                      std::string &out_err,
                                      std::function<void(const PsnFetchProgress &)> on_progress = nullptr,
                                      const std::string &target_online_id_raw = "") {
    auto report = [&](bool active, bool ok, const std::string &phase, const std::string &msg,
                      int cur, int tot, const std::string &title) {
        if (on_progress) {
            on_progress(PsnFetchProgress{active, ok, phase, msg, cur, tot, title});
        }
    };

    std::string npsso = normalize_npsso_input(npsso_raw);
    if (npsso.size() < 32) {
        out_err = "NPSSO token looks too short (expected 64-character token or {\"npsso\":\"...\"} from ca.account.sony.com/api/v1/ssocookie)";
        report(false, false, "error", out_err, 0, 0, "");
        return false;
    }

    CURL *curl = curl_easy_init();
    if (!curl) {
        out_err = "curl_easy_init failed";
        report(false, false, "error", out_err, 0, 0, "");
        return false;
    }
    struct CurlGuard {
        CURL *c;
        ~CurlGuard() { if (c) curl_easy_cleanup(c); }
    } guard{curl};

    report(true, false, "auth", "Exchanging NPSSO cookie for Sony OAuth access code...", 0, 0, "");

    const std::string auth_url =
        "https://ca.account.sony.com/api/authz/v3/oauth/authorize"
        "?access_type=offline"
        "&client_id=09515159-7237-4370-9b40-3806e67c0891"
        "&redirect_uri=com.scee.psxandroid.scecompcall://redirect"
        "&response_type=code"
        "&scope=psn:mobile.v2.core%20psn:clientapp";

    auto auth_resp = detail::curl_request(
        curl, auth_url, {"Cookie: npsso=" + npsso}, nullptr, false);

    if (!auth_resp.curl_error.empty()) {
        out_err = "Network/TLS error reaching Sony auth server: " + auth_resp.curl_error +
                  " (If DNS/PSN is blocked on this PS5, export JSON on Mac and upload it below.)";
        report(false, false, "error", out_err, 0, 0, "");
        return false;
    }

    std::string code = detail::extract_query_param(auth_resp.location, "code");
    if (code.empty()) {
        std::string sony_err = detail::extract_query_param(auth_resp.location, "error");
        std::string extra = sony_err.empty() ? "" : (" [" + sony_err + "]");
        out_err = "Sony rejected NPSSO (HTTP " + std::to_string(auth_resp.http_code) + extra +
                  "). Note: Sony requires an active Sony session cookie (ca.account.sony.com/api/v1/ssocookie).";
        report(false, false, "error", out_err, 0, 0, "");
        return false;
    }

    report(true, false, "token", "Requesting Sony OAuth access token...", 0, 0, "");

    int decoded_len = 0;
    char *decoded = curl_easy_unescape(curl, code.c_str(), static_cast<int>(code.size()), &decoded_len);
    std::string raw_code = decoded ? std::string(decoded, static_cast<size_t>(decoded_len)) : code;
    if (decoded) curl_free(decoded);
    char *encoded = curl_easy_escape(curl, raw_code.c_str(), static_cast<int>(raw_code.size()));
    std::string safe_code = encoded ? std::string(encoded) : code;
    if (encoded) curl_free(encoded);

    const std::string token_body =
        "code=" + safe_code +
        "&redirect_uri=com.scee.psxandroid.scecompcall%3A%2F%2Fredirect"
        "&grant_type=authorization_code"
        "&token_format=jwt";

    auto tok_resp = detail::curl_request(
        curl,
        "https://ca.account.sony.com/api/authz/v3/oauth/token",
        {
            "Content-Type: application/x-www-form-urlencoded",
            "Authorization: Basic MDk1MTUxNTktNzIzNy00MzcwLTliNDAtMzgwNmU2N2MwODkxOnVjUGprYTV0bnRCMktxc1A="
        },
        &token_body,
        true);

    if (!tok_resp.curl_error.empty() || tok_resp.http_code < 200 || tok_resp.http_code >= 300) {
        out_err = "Token exchange failed (HTTP " + std::to_string(tok_resp.http_code) + "): " + tok_resp.curl_error;
        report(false, false, "error", out_err, 0, 0, "");
        return false;
    }

    detail::JsonPtr tok_json(cJSON_ParseWithLength(tok_resp.body.data(), tok_resp.body.size()));
    std::string access_token = detail::jstr(tok_json.get(), "access_token");
    if (access_token.empty()) {
        out_err = "Sony OAuth response did not include access_token";
        report(false, false, "error", out_err, 0, 0, "");
        return false;
    }

    const std::vector<std::string> bearer_hdr = {
        "Authorization: Bearer " + access_token,
        "Accept-Language: en-US"
    };

    PsnLibrary lib;
    lib.source = "psn-live";
    lib.exported_at = current_iso8601_utc();

    std::string target_online_id = target_online_id_raw;
    while (!target_online_id.empty() && std::isspace(static_cast<unsigned char>(target_online_id.front()))) {
        target_online_id.erase(target_online_id.begin());
    }
    while (!target_online_id.empty() && std::isspace(static_cast<unsigned char>(target_online_id.back()))) {
        target_online_id.pop_back();
    }

    std::string user_key = "me";
    if (!target_online_id.empty() && target_online_id != "me") {
        report(true, false, "lookup", "Looking up PSN Online ID '" + target_online_id + "'...", 0, 0, "");
        std::string resolved_aid, resolved_oid;
        if (!resolve_account_id_by_online_id(curl, bearer_hdr, target_online_id,
                                             resolved_aid, resolved_oid, out_err)) {
            report(false, false, "error", out_err, 0, 0, "");
            return false;
        }
        user_key = resolved_aid;
        lib.account.account_id = resolved_aid;
        lib.account.account_hex = account_id_to_hex(resolved_aid);
        lib.account.online_id = resolved_oid;
        lib.source = "psn-lookup:" + resolved_oid;
    } else {
        report(true, false, "profile", "Fetching PSN profile summary...", 0, 0, "");
        auto sum_resp = detail::curl_request(
            curl, "https://m.np.playstation.com/api/trophy/v1/users/me/trophySummary", bearer_hdr);
        if (sum_resp.http_code >= 200 && sum_resp.http_code < 300) {
            detail::JsonPtr sj(cJSON_ParseWithLength(sum_resp.body.data(), sum_resp.body.size()));
            lib.account.account_id = detail::jstr(sj.get(), "accountId");
            lib.account.account_hex = account_id_to_hex(lib.account.account_id);
        }
        if (!lib.account.account_id.empty()) {
            auto prof_resp = detail::curl_request(
                curl,
                "https://m.np.playstation.com/api/userProfile/v1/internal/users/" +
                    lib.account.account_id + "/profiles",
                bearer_hdr);
            if (prof_resp.http_code >= 200 && prof_resp.http_code < 300) {
                detail::JsonPtr pj(cJSON_ParseWithLength(prof_resp.body.data(), prof_resp.body.size()));
                const cJSON *pobj = cJSON_GetObjectItemCaseSensitive(pj.get(), "profile");
                std::string oid = detail::jstr(pj.get(), "onlineId");
                if (oid.empty() && pobj) oid = detail::jstr(pobj, "onlineId");
                lib.account.online_id = oid;
            }
        }
    }

    report(true, false, "titles",
           "Listing PSN PS4/PS5/PS3/Vita trophy titles for " +
               (lib.account.online_id.empty() ? user_key : lib.account.online_id) + "...",
           0, 0, "");
    int offset = 0;
    while (offset >= 0) {
        std::string url = "https://m.np.playstation.com/api/trophy/v1/users/" + user_key +
                          "/trophyTitles?limit=100&offset=" + std::to_string(offset);
        auto tr = detail::curl_request(curl, url, bearer_hdr);
        if (!tr.curl_error.empty() || tr.http_code < 200 || tr.http_code >= 300) {
            if (tr.http_code == 403 && user_key != "me") {
                out_err = "PSN privacy blocked reading trophies for '" + target_online_id +
                          "' (HTTP 403). Make sure Gaming History / Trophies is set to 'Anyone' on that profile.";
            } else {
                out_err = "Failed listing PSN titles at offset " + std::to_string(offset) +
                          " (HTTP " + std::to_string(tr.http_code) + ")";
            }
            report(false, false, "error", out_err, 0, 0, "");
            return false;
        }
        detail::JsonPtr tj(cJSON_ParseWithLength(tr.body.data(), tr.body.size()));
        const cJSON *arr = cJSON_GetObjectItemCaseSensitive(tj.get(), "trophyTitles");
        if (!cJSON_IsArray(arr)) break;
        const cJSON *item = nullptr;
        cJSON_ArrayForEach(item, arr) {
            if (!cJSON_IsObject(item)) continue;
            PsnGameRecord g;
            g.npwr = detail::jstr(item, "npCommunicationId");
            if (!is_valid_npwr(g.npwr)) continue;
            g.np_service_name = detail::jstr(item, "npServiceName", "trophy");
            g.platform = detail::jstr(item, "trophyTitlePlatform", "PS4");
            g.name = detail::jstr(item, "trophyTitleName");
            g.trophy_set_version = detail::jstr(item, "trophySetVersion", "01.00");
            g.icon_url = detail::jstr(item, "trophyTitleIconUrl");
            g.downloaded_at = lib.exported_at;
            if (const cJSON *def = cJSON_GetObjectItemCaseSensitive(item, "definedTrophies")) {
                g.defined_total = detail::jint(def, "platinum") + detail::jint(def, "gold") +
                                  detail::jint(def, "silver") + detail::jint(def, "bronze");
            }
            if (const cJSON *ear = cJSON_GetObjectItemCaseSensitive(item, "earnedTrophies")) {
                g.platinum = detail::jint(ear, "platinum");
                g.gold = detail::jint(ear, "gold");
                g.silver = detail::jint(ear, "silver");
                g.bronze = detail::jint(ear, "bronze");
                g.earned_total = g.platinum + g.gold + g.silver + g.bronze;
            }
            lib.titles.push_back(std::move(g));
        }

        const cJSON *next_obj = cJSON_GetObjectItemCaseSensitive(tj.get(), "nextOffset");
        if (cJSON_IsNumber(next_obj) && next_obj->valueint > offset) {
            offset = next_obj->valueint;
        } else {
            break;
        }
    }

    const int total_titles = static_cast<int>(lib.titles.size());
    for (int idx = 0; idx < total_titles; ++idx) {
        auto &g = lib.titles[static_cast<size_t>(idx)];
        report(true, false, "trophies",
               "Fetching trophy lists & timestamps (" + std::to_string(idx + 1) + "/" +
                   std::to_string(total_titles) + ")",
               idx + 1, total_titles, g.name);

        std::map<int, PsnTrophyEntry> by_id;

        // 1) Defined trophy metadata
        int m_off = 0;
        bool meta_ok = true;
        while (m_off >= 0) {
            std::string murl = "https://m.np.playstation.com/api/trophy/v1/npCommunicationIds/" +
                               g.npwr + "/trophyGroups/all/trophies?npServiceName=" +
                               g.np_service_name + "&limit=100&offset=" + std::to_string(m_off);
            auto mr = detail::curl_request(curl, murl, bearer_hdr);
            if (!mr.curl_error.empty() || mr.http_code < 200 || mr.http_code >= 300) {
                lib.warnings.push_back(g.npwr + " metadata HTTP " + std::to_string(mr.http_code));
                meta_ok = false;
                break;
            }
            detail::JsonPtr mj(cJSON_ParseWithLength(mr.body.data(), mr.body.size()));
            const cJSON *tarr = cJSON_GetObjectItemCaseSensitive(mj.get(), "trophies");
            if (!cJSON_IsArray(tarr)) break;
            const cJSON *titem = nullptr;
            cJSON_ArrayForEach(titem, tarr) {
                if (!cJSON_IsObject(titem)) continue;
                PsnTrophyEntry te;
                te.id = detail::jint(titem, "trophyId");
                te.grade = normalize_grade_str(detail::jstr(titem, "trophyType", "bronze"));
                te.hidden = detail::jbool(titem, "trophyHidden", false);
                te.name = detail::jstr(titem, "trophyName");
                te.description = detail::jstr(titem, "trophyDetail");
                te.icon_url = detail::jstr(titem, "trophyIconUrl");
                by_id[te.id] = std::move(te);
            }
            const cJSON *next_obj = cJSON_GetObjectItemCaseSensitive(mj.get(), "nextOffset");
            if (cJSON_IsNumber(next_obj) && next_obj->valueint > m_off) {
                m_off = next_obj->valueint;
            } else {
                break;
            }
        }

        // 2) User earned status & timestamps
        if (meta_ok) {
            int e_off = 0;
            while (e_off >= 0) {
                std::string eurl = "https://m.np.playstation.com/api/trophy/v1/users/" + user_key +
                                   "/npCommunicationIds/" + g.npwr + "/trophyGroups/all/trophies?npServiceName=" +
                                   g.np_service_name + "&limit=100&offset=" + std::to_string(e_off);
                auto er = detail::curl_request(curl, eurl, bearer_hdr);
                if (!er.curl_error.empty() || er.http_code < 200 || er.http_code >= 300) {
                    lib.warnings.push_back(g.npwr + " earned HTTP " + std::to_string(er.http_code));
                    break;
                }
                detail::JsonPtr ej(cJSON_ParseWithLength(er.body.data(), er.body.size()));
                const cJSON *tarr = cJSON_GetObjectItemCaseSensitive(ej.get(), "trophies");
                if (!cJSON_IsArray(tarr)) break;
                const cJSON *titem = nullptr;
                cJSON_ArrayForEach(titem, tarr) {
                    if (!cJSON_IsObject(titem)) continue;
                    int tid = detail::jint(titem, "trophyId");
                    auto &te = by_id[tid];
                    te.id = tid;
                    if (te.grade.empty()) {
                        te.grade = normalize_grade_str(detail::jstr(titem, "trophyType", "bronze"));
                    }
                    te.earned = detail::jbool(titem, "earned", false);
                    te.earned_at = detail::jstr(titem, "earnedDateTime");
                }
                const cJSON *next_obj = cJSON_GetObjectItemCaseSensitive(ej.get(), "nextOffset");
                if (cJSON_IsNumber(next_obj) && next_obj->valueint > e_off) {
                    e_off = next_obj->valueint;
                } else {
                    break;
                }
            }
        }

        if (!by_id.empty()) {
            g.trophies.reserve(by_id.size());
            for (auto &kv : by_id) g.trophies.push_back(std::move(kv.second));
            detail::recompute_psn_game_counts(g);
        }
    }

    lib.loaded = true;
    out_lib = std::move(lib);
    report(false, true, "done",
           "Imported " + std::to_string(total_titles) + " PSN titles (" + out_lib.account.online_id + ")",
           total_titles, total_titles, "");
    return true;
}

#else

inline bool fetch_psn_live_with_npsso(const std::string &,
                                      PsnLibrary &,
                                      std::string &out_err,
                                      std::function<void(const PsnFetchProgress &)> on_progress = nullptr,
                                      const std::string & = "") {
    out_err = "Live PSN fetch is disabled in host build (libcurl is linked only in PS5 ELF build)";
    if (on_progress) {
        on_progress(PsnFetchProgress{false, false, "error", out_err, 0, 0, ""});
    }
    return false;
}

#endif

} // namespace trophy_viewer
