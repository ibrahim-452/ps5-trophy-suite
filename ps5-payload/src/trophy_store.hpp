#pragma once

#include "cJSON.h"
#include "local_scanner.hpp"
#include "psn_client.hpp"

#include <algorithm>
#include <cctype>
#include <map>
#include <mutex>
#include <string>
#include <vector>

namespace trophy_viewer {

struct GradeCounts {
    int games = 0;
    int ps5_games = 0;
    int ps4_games = 0;
    int legacy_games = 0;
    int defined_trophies = 0;
    int earned_trophies = 0;
    int ps5_earned = 0;
    int ps4_earned = 0;
    int legacy_earned = 0;
    int platinum = 0;
    int gold = 0;
    int silver = 0;
    int bronze = 0;

    void add_trophy(const std::string &grade, const std::string &bucket) {
        earned_trophies++;
        if (bucket == "PS5") ps5_earned++;
        else if (bucket == "PS4") ps4_earned++;
        else legacy_earned++;

        if (grade == "P") platinum++;
        else if (grade == "G") gold++;
        else if (grade == "S") silver++;
        else bronze++;
    }
};

struct CombinedTrophyView {
    int id = 0;
    std::string grade = "B";
    bool hidden = false;
    std::string name;
    std::string description;
    std::string icon_url;

    bool psn_earned = false;
    std::string psn_unlocked_at;
    bool local_earned = false;
    std::string local_unlocked_at;

    bool combined_earned() const { return psn_earned || local_earned; }
    std::string source_state() const {
        if (psn_earned && local_earned) return "both";
        if (psn_earned) return "psn_only";
        if (local_earned) return "local_only";
        return "locked";
    }
};

struct CombinedGameView {
    std::string npwr;
    std::string title;
    std::string platform;        // Prefer PSN platform string ("PS5", "PS5,PSPC", "PS4", "PSVITA,PS4", "PS3") or local
    std::string platform_bucket; // "PS5", "PS4", "LEGACY"
    std::string icon_url;
    std::string ucp_path;
    bool has_ucp_icon = false;

    bool in_psn = false;
    bool in_local = false;

    int psn_defined = 0;
    int psn_earned = 0;
    int psn_p = 0, psn_g = 0, psn_s = 0, psn_b = 0;

    int local_defined = 0;
    int local_earned = 0;
    int local_p = 0, local_g = 0, local_s = 0, local_b = 0;

    int combined_defined = 0;
    int combined_earned = 0;
    int combined_p = 0, combined_g = 0, combined_s = 0, combined_b = 0;

    int both_earned = 0;
    int psn_only_earned = 0;
    int local_only_earned = 0;

    std::string source_kind() const {
        if (in_psn && in_local) return "both";
        if (in_psn) return "psn_only";
        return "local_only";
    }

    std::vector<CombinedTrophyView> trophies;
};

struct CombinedReport {
    std::string active_uid;
    std::string active_account_hex;
    std::string psn_online_id;
    std::string psn_account_id;
    std::string psn_account_hex;
    std::string psn_source;
    std::string psn_exported_at;
    bool psn_loaded = false;

    GradeCounts psn;
    GradeCounts local;
    GradeCounts combined;

    int both_titles = 0;
    int psn_only_titles = 0;
    int local_only_titles = 0;
    int both_trophies = 0;
    int psn_only_trophies = 0;
    int local_only_trophies = 0;

    std::vector<CombinedGameView> games;
};

namespace detail {

inline void add_cjson_grade_counts(cJSON *parent, const char *name, const GradeCounts &c) {
    cJSON *obj = cJSON_AddObjectToObject(parent, name);
    cJSON_AddNumberToObject(obj, "games", c.games);
    cJSON_AddNumberToObject(obj, "ps5Games", c.ps5_games);
    cJSON_AddNumberToObject(obj, "ps4Games", c.ps4_games);
    cJSON_AddNumberToObject(obj, "legacyGames", c.legacy_games);
    cJSON_AddNumberToObject(obj, "definedTrophies", c.defined_trophies);
    cJSON_AddNumberToObject(obj, "earnedTrophies", c.earned_trophies);
    cJSON_AddNumberToObject(obj, "ps5Earned", c.ps5_earned);
    cJSON_AddNumberToObject(obj, "ps4Earned", c.ps4_earned);
    cJSON_AddNumberToObject(obj, "legacyEarned", c.legacy_earned);
    cJSON_AddNumberToObject(obj, "platinum", c.platinum);
    cJSON_AddNumberToObject(obj, "gold", c.gold);
    cJSON_AddNumberToObject(obj, "silver", c.silver);
    cJSON_AddNumberToObject(obj, "bronze", c.bronze);
}

} // namespace detail

inline CombinedReport build_combined_report(const LocalSystemScan &local_scan,
                                            const PsnLibrary &psn_lib,
                                            const std::string &requested_uid = "",
                                            const std::string &foreground_uid = "") {
    CombinedReport rep;
    rep.psn_loaded = psn_lib.loaded;
    rep.psn_online_id = psn_lib.account.online_id;
    rep.psn_account_id = psn_lib.account.account_id;
    rep.psn_account_hex = psn_lib.account.account_hex;
    rep.psn_source = psn_lib.source;
    rep.psn_exported_at = psn_lib.exported_at;

    // Pick local profile: requested -> foreground -> matching PSN accountHex -> highest total_earned
    const LocalProfileSnapshot *sel = nullptr;
    auto find_uid = [&](const std::string &u) -> const LocalProfileSnapshot * {
        if (u.empty()) return nullptr;
        for (const auto &p : local_scan.profiles) {
            if (p.uid == u) return &p;
        }
        return nullptr;
    };
    sel = find_uid(requested_uid);
    if (!sel) sel = find_uid(foreground_uid);
    if (!sel && !psn_lib.account.account_hex.empty()) {
        for (const auto &p : local_scan.profiles) {
            if (p.account_hex == psn_lib.account.account_hex) {
                sel = &p;
                break;
            }
        }
    }
    if (!sel && !local_scan.profiles.empty()) {
        sel = &local_scan.profiles.front();
        for (const auto &p : local_scan.profiles) {
            if (p.games.size() > sel->games.size() ||
                (p.games.size() == sel->games.size() && p.total_earned > sel->total_earned)) {
                sel = &p;
            }
        }
    }

    if (sel) {
        rep.active_uid = sel->uid;
        rep.active_account_hex = sel->account_hex;
    }

    std::map<std::string, const PsnGameRecord *> psn_by_npwr;
    if (psn_lib.loaded) {
        for (const auto &g : psn_lib.titles) {
            psn_by_npwr[g.npwr] = &g;
        }
    }
    std::map<std::string, const LocalGameRecord *> local_by_npwr;
    if (sel) {
        for (const auto &g : sel->games) {
            local_by_npwr[g.npwr] = &g;
        }
    }

    std::vector<std::string> all_npwrs;
    all_npwrs.reserve(psn_by_npwr.size() + local_by_npwr.size());
    for (const auto &kv : psn_by_npwr) all_npwrs.push_back(kv.first);
    for (const auto &kv : local_by_npwr) {
        if (psn_by_npwr.find(kv.first) == psn_by_npwr.end()) {
            all_npwrs.push_back(kv.first);
        }
    }

    for (const auto &npwr : all_npwrs) {
        const PsnGameRecord *pg = psn_by_npwr.count(npwr) ? psn_by_npwr[npwr] : nullptr;
        const LocalGameRecord *lg = local_by_npwr.count(npwr) ? local_by_npwr[npwr] : nullptr;

        CombinedGameView cg;
        cg.npwr = npwr;
        cg.in_psn = (pg != nullptr);
        cg.in_local = (lg != nullptr);
        if (pg && !pg->name.empty()) cg.title = pg->name;
        else if (lg && !lg->title.empty()) cg.title = lg->title;
        else cg.title = npwr;

        if (pg && !pg->platform.empty()) cg.platform = pg->platform;
        else if (lg && !lg->platform.empty()) cg.platform = lg->platform;
        else cg.platform = "PS5";
        cg.platform_bucket = platform_bucket(cg.platform);

        if (pg) cg.icon_url = pg->icon_url;
        if (lg && !lg->ucp_path.empty()) {
            cg.ucp_path = lg->ucp_path;
            cg.has_ucp_icon = true;
        } else if (local_scan.ucp_paths_by_npwr.count(npwr)) {
            cg.ucp_path = local_scan.ucp_paths_by_npwr.at(npwr);
            cg.has_ucp_icon = true;
        }

        if (cg.in_psn && cg.in_local) rep.both_titles++;
        else if (cg.in_psn) rep.psn_only_titles++;
        else rep.local_only_titles++;

        // Bucket game counts
        auto count_game_bucket = [](GradeCounts &gc, const std::string &bkt) {
            gc.games++;
            if (bkt == "PS5") gc.ps5_games++;
            else if (bkt == "PS4") gc.ps4_games++;
            else gc.legacy_games++;
        };
        if (pg) count_game_bucket(rep.psn, platform_bucket(pg->platform));
        if (lg) count_game_bucket(rep.local, platform_bucket(lg->platform));
        count_game_bucket(rep.combined, cg.platform_bucket);

        // Merge trophies by id
        std::map<int, CombinedTrophyView> by_tid;
        if (pg) {
            for (const auto &pt : pg->trophies) {
                auto &ct = by_tid[pt.id];
                ct.id = pt.id;
                ct.grade = pt.grade;
                ct.hidden = pt.hidden;
                ct.name = pt.name;
                ct.description = pt.description;
                ct.icon_url = pt.icon_url;
                ct.psn_earned = pt.earned;
                ct.psn_unlocked_at = pt.earned_at;
            }
        }
        if (lg) {
            for (const auto &lt : lg->trophies) {
                auto &ct = by_tid[lt.id];
                ct.id = lt.id;
                if (ct.grade.empty() || !pg) ct.grade = lt.grade;
                if (!pg) ct.hidden = lt.hidden;
                if (ct.name.empty()) ct.name = lt.name;
                if (ct.description.empty()) ct.description = lt.detail;
                ct.local_earned = lt.earned;
                ct.local_unlocked_at = lt.unlocked_at;
            }
        }

        if (!by_tid.empty()) {
            cg.trophies.reserve(by_tid.size());
            for (auto &kv : by_tid) {
                const auto &t = kv.second;
                if (t.psn_earned) {
                    cg.psn_earned++;
                    if (t.grade == "P") cg.psn_p++;
                    else if (t.grade == "G") cg.psn_g++;
                    else if (t.grade == "S") cg.psn_s++;
                    else cg.psn_b++;
                    rep.psn.add_trophy(t.grade, platform_bucket(pg->platform));
                }
                if (t.local_earned) {
                    cg.local_earned++;
                    if (t.grade == "P") cg.local_p++;
                    else if (t.grade == "G") cg.local_g++;
                    else if (t.grade == "S") cg.local_s++;
                    else cg.local_b++;
                    rep.local.add_trophy(t.grade, platform_bucket(lg->platform));
                }
                if (t.combined_earned()) {
                    cg.combined_earned++;
                    if (t.grade == "P") cg.combined_p++;
                    else if (t.grade == "G") cg.combined_g++;
                    else if (t.grade == "S") cg.combined_s++;
                    else cg.combined_b++;
                    rep.combined.add_trophy(t.grade, cg.platform_bucket);

                    if (t.psn_earned && t.local_earned) {
                        cg.both_earned++;
                        rep.both_trophies++;
                    } else if (t.psn_earned) {
                        cg.psn_only_earned++;
                        rep.psn_only_trophies++;
                    } else {
                        cg.local_only_earned++;
                        rep.local_only_trophies++;
                    }
                }
                cg.trophies.push_back(t);
            }
            cg.psn_defined = pg ? std::max(pg->defined_total, static_cast<int>(pg->trophies.size())) : 0;
            cg.local_defined = lg ? std::max(lg->total, static_cast<int>(lg->trophies.size())) : 0;
            cg.combined_defined = static_cast<int>(cg.trophies.size());
        } else {
            // Fallback when only summary counts exist (e.g. a title whose trophy details failed)
            if (pg) {
                cg.psn_defined = pg->defined_total;
                cg.psn_earned = pg->earned_total;
                cg.psn_p = pg->platinum;
                cg.psn_g = pg->gold;
                cg.psn_s = pg->silver;
                cg.psn_b = pg->bronze;
                std::string pb = platform_bucket(pg->platform);
                rep.psn.earned_trophies += pg->earned_total;
                if (pb == "PS5") rep.psn.ps5_earned += pg->earned_total;
                else if (pb == "PS4") rep.psn.ps4_earned += pg->earned_total;
                else rep.psn.legacy_earned += pg->earned_total;
                rep.psn.platinum += pg->platinum;
                rep.psn.gold += pg->gold;
                rep.psn.silver += pg->silver;
                rep.psn.bronze += pg->bronze;
            }
            if (lg) {
                cg.local_defined = lg->total;
                cg.local_earned = lg->earned;
                cg.local_p = lg->platinum;
                cg.local_g = lg->gold;
                cg.local_s = lg->silver;
                cg.local_b = lg->bronze;
                std::string lb = platform_bucket(lg->platform);
                rep.local.earned_trophies += lg->earned;
                if (lb == "PS5") rep.local.ps5_earned += lg->earned;
                else if (lb == "PS4") rep.local.ps4_earned += lg->earned;
                else rep.local.legacy_earned += lg->earned;
                rep.local.platinum += lg->platinum;
                rep.local.gold += lg->gold;
                rep.local.silver += lg->silver;
                rep.local.bronze += lg->bronze;
            }
            cg.combined_defined = std::max(cg.psn_defined, cg.local_defined);
            cg.combined_p = std::max(cg.psn_p, cg.local_p);
            cg.combined_g = std::max(cg.psn_g, cg.local_g);
            cg.combined_s = std::max(cg.psn_s, cg.local_s);
            cg.combined_b = std::max(cg.psn_b, cg.local_b);
            cg.combined_earned = cg.combined_p + cg.combined_g + cg.combined_s + cg.combined_b;
            rep.combined.earned_trophies += cg.combined_earned;
            if (cg.platform_bucket == "PS5") rep.combined.ps5_earned += cg.combined_earned;
            else if (cg.platform_bucket == "PS4") rep.combined.ps4_earned += cg.combined_earned;
            else rep.combined.legacy_earned += cg.combined_earned;
            rep.combined.platinum += cg.combined_p;
            rep.combined.gold += cg.combined_g;
            rep.combined.silver += cg.combined_s;
            rep.combined.bronze += cg.combined_b;
        }

        rep.psn.defined_trophies += cg.psn_defined;
        rep.local.defined_trophies += cg.local_defined;
        rep.combined.defined_trophies += cg.combined_defined;

        rep.games.push_back(std::move(cg));
    }

    std::sort(rep.games.begin(), rep.games.end(), [](const CombinedGameView &a, const CombinedGameView &b) {
        if (a.combined_earned != b.combined_earned) return a.combined_earned > b.combined_earned;
        return a.title < b.title;
    });

    return rep;
}

class TrophyStore {
public:
    explicit TrophyStore(std::string cache_path = "/data/psn-trophy-viewer/psn-trophies.json",
                         std::string local_root = "")
        : cache_path_(std::move(cache_path)), local_root_(std::move(local_root)) {
        size_t slash = cache_path_.find_last_of('/');
        icons_dir_ = (slash == std::string::npos) ? "./icons" : (cache_path_.substr(0, slash) + "/icons");
    }

    void set_foreground_uid(const std::string &uid) {
        std::lock_guard<std::mutex> lk(mu_);
        foreground_uid_ = uid;
        rebuild_locked();
    }

    void set_active_uid(const std::string &uid) {
        std::lock_guard<std::mutex> lk(mu_);
        requested_uid_ = uid;
        rebuild_locked();
    }

    void rescan_local() {
        LocalSystemScan scan = scan_local_ps5(local_root_);
        std::lock_guard<std::mutex> lk(mu_);
        local_scan_ = std::move(scan);
        rebuild_locked();
    }

    bool load_cached_psn(std::string &err) {
        PsnLibrary lib;
        if (!load_psn_cache_file(cache_path_, lib, err)) return false;
        std::lock_guard<std::mutex> lk(mu_);
        psn_lib_ = std::move(lib);
        rebuild_locked();
        return true;
    }

    bool apply_psn_json_upload(const std::string &json_text, std::string &err, bool persist = true) {
        PsnLibrary lib;
        if (!parse_psn_export_json(json_text, lib, err, "upload")) return false;
        if (persist) {
            std::string save_err;
            save_psn_cache_file(cache_path_, lib, save_err);
        }
        std::lock_guard<std::mutex> lk(mu_);
        psn_lib_ = std::move(lib);
        rebuild_locked();
        return true;
    }

    void set_psn_library(PsnLibrary lib, bool persist = true) {
        if (persist) {
            std::string save_err;
            save_psn_cache_file(cache_path_, lib, save_err);
        }
        std::lock_guard<std::mutex> lk(mu_);
        psn_lib_ = std::move(lib);
        rebuild_locked();
    }

    void update_fetch_progress(const PsnFetchProgress &p) {
        std::lock_guard<std::mutex> lk(mu_);
        fetch_progress_ = p;
    }

    PsnFetchProgress get_fetch_progress() const {
        std::lock_guard<std::mutex> lk(mu_);
        return fetch_progress_;
    }

    bool is_fetch_active() const {
        std::lock_guard<std::mutex> lk(mu_);
        return fetch_progress_.active;
    }

    std::string export_psn_json() const {
        std::lock_guard<std::mutex> lk(mu_);
        return serialize_psn_export_json(psn_lib_);
    }

    std::string summary_json() const {
        std::lock_guard<std::mutex> lk(mu_);
        detail::JsonPtr root(cJSON_CreateObject());

        cJSON_AddStringToObject(root.get(), "activeUid", report_.active_uid.c_str());
        cJSON_AddStringToObject(root.get(), "activeAccountHex", report_.active_account_hex.c_str());
        cJSON_AddStringToObject(root.get(), "foregroundUid", foreground_uid_.c_str());

        cJSON *psn_acct = cJSON_AddObjectToObject(root.get(), "psnAccount");
        cJSON_AddBoolToObject(psn_acct, "loaded", report_.psn_loaded ? 1 : 0);
        cJSON_AddStringToObject(psn_acct, "onlineId", report_.psn_online_id.c_str());
        cJSON_AddStringToObject(psn_acct, "accountId", report_.psn_account_id.c_str());
        cJSON_AddStringToObject(psn_acct, "accountHex", report_.psn_account_hex.c_str());
        cJSON_AddStringToObject(psn_acct, "source", report_.psn_source.c_str());
        cJSON_AddStringToObject(psn_acct, "exportedAt", report_.psn_exported_at.c_str());

        detail::add_cjson_grade_counts(root.get(), "psn", report_.psn);
        detail::add_cjson_grade_counts(root.get(), "local", report_.local);
        detail::add_cjson_grade_counts(root.get(), "combined", report_.combined);

        cJSON *ov = cJSON_AddObjectToObject(root.get(), "overlap");
        cJSON_AddNumberToObject(ov, "bothTitles", report_.both_titles);
        cJSON_AddNumberToObject(ov, "psnOnlyTitles", report_.psn_only_titles);
        cJSON_AddNumberToObject(ov, "localOnlyTitles", report_.local_only_titles);
        cJSON_AddNumberToObject(ov, "bothTrophies", report_.both_trophies);
        cJSON_AddNumberToObject(ov, "psnOnlyTrophies", report_.psn_only_trophies);
        cJSON_AddNumberToObject(ov, "localOnlyTrophies", report_.local_only_trophies);

        cJSON *profs = cJSON_AddArrayToObject(root.get(), "profiles");
        for (const auto &p : local_scan_.profiles) {
            cJSON *po = cJSON_CreateObject();
            cJSON_AddItemToArray(profs, po);
            cJSON_AddStringToObject(po, "uid", p.uid.c_str());
            cJSON_AddStringToObject(po, "accountHex", p.account_hex.c_str());
            cJSON_AddNumberToObject(po, "ps5Games", p.ps5_games);
            cJSON_AddNumberToObject(po, "ps4Games", p.ps4_games);
            cJSON_AddNumberToObject(po, "totalEarned", p.total_earned);
            cJSON_AddNumberToObject(po, "platinum", p.platinum);
            cJSON_AddNumberToObject(po, "gold", p.gold);
            cJSON_AddNumberToObject(po, "silver", p.silver);
            cJSON_AddNumberToObject(po, "bronze", p.bronze);
        }

        cJSON *fp = cJSON_AddObjectToObject(root.get(), "fetch");
        cJSON_AddBoolToObject(fp, "active", fetch_progress_.active ? 1 : 0);
        cJSON_AddBoolToObject(fp, "ok", fetch_progress_.ok ? 1 : 0);
        cJSON_AddStringToObject(fp, "phase", fetch_progress_.phase.c_str());
        cJSON_AddStringToObject(fp, "message", fetch_progress_.message.c_str());
        cJSON_AddNumberToObject(fp, "current", fetch_progress_.current);
        cJSON_AddNumberToObject(fp, "total", fetch_progress_.total);
        cJSON_AddStringToObject(fp, "currentTitle", fetch_progress_.current_title.c_str());

        cJSON *warns = cJSON_AddArrayToObject(root.get(), "warnings");
        for (const auto &w : local_scan_.warnings) cJSON_AddItemToArray(warns, cJSON_CreateString(w.c_str()));
        for (const auto &w : psn_lib_.warnings) cJSON_AddItemToArray(warns, cJSON_CreateString(w.c_str()));

        char *printed = cJSON_PrintUnformatted(root.get());
        std::string res = printed ? printed : "{}";
        if (printed) cJSON_free(printed);
        return res;
    }

    std::string games_json(const std::string &filter = "all",
                           const std::string &query = "",
                           int offset = 0,
                           int limit = 200) const {
        std::lock_guard<std::mutex> lk(mu_);
        std::string qlow;
        for (unsigned char c : query) qlow.push_back(static_cast<char>(std::tolower(c)));

        std::vector<const CombinedGameView *> matched;
        for (const auto &g : report_.games) {
            if (filter == "ps5" && g.platform_bucket != "PS5") continue;
            if (filter == "ps4" && g.platform_bucket != "PS4") continue;
            if (filter == "legacy" && g.platform_bucket != "LEGACY") continue;
            if (filter == "psn" && !g.in_psn) continue;
            if (filter == "local" && !g.in_local) continue;
            if (filter == "both" && !(g.in_psn && g.in_local)) continue;
            if (filter == "psn_only" && !(g.in_psn && !g.in_local)) continue;
            if (filter == "local_only" && !(!g.in_psn && g.in_local)) continue;

            if (!qlow.empty()) {
                std::string tlow, nlow;
                for (unsigned char c : g.title) tlow.push_back(static_cast<char>(std::tolower(c)));
                for (unsigned char c : g.npwr) nlow.push_back(static_cast<char>(std::tolower(c)));
                if (tlow.find(qlow) == std::string::npos && nlow.find(qlow) == std::string::npos) continue;
            }
            matched.push_back(&g);
        }

        if (offset < 0) offset = 0;
        if (limit <= 0 || limit > 1000) limit = 200;

        detail::JsonPtr root(cJSON_CreateObject());
        cJSON_AddNumberToObject(root.get(), "total", static_cast<int>(matched.size()));
        cJSON_AddNumberToObject(root.get(), "offset", offset);
        cJSON_AddNumberToObject(root.get(), "limit", limit);

        cJSON *arr = cJSON_AddArrayToObject(root.get(), "games");
        int end = std::min(static_cast<int>(matched.size()), offset + limit);
        for (int i = offset; i < end; ++i) {
            const auto *g = matched[static_cast<size_t>(i)];
            cJSON *go = cJSON_CreateObject();
            cJSON_AddItemToArray(arr, go);
            cJSON_AddStringToObject(go, "npwr", g->npwr.c_str());
            cJSON_AddStringToObject(go, "title", g->title.c_str());
            cJSON_AddStringToObject(go, "platform", g->platform.c_str());
            cJSON_AddStringToObject(go, "bucket", g->platform_bucket.c_str());
            cJSON_AddStringToObject(go, "source", g->source_kind().c_str());
            cJSON_AddBoolToObject(go, "inPsn", g->in_psn ? 1 : 0);
            cJSON_AddBoolToObject(go, "inLocal", g->in_local ? 1 : 0);
            cJSON_AddBoolToObject(go, "hasUcpIcon", g->has_ucp_icon ? 1 : 0);
            cJSON_AddBoolToObject(go, "hasCachedIcon", has_cached_icon(g->npwr) ? 1 : 0);
            cJSON_AddStringToObject(go, "iconUrl", g->icon_url.c_str());
            cJSON_AddNumberToObject(go, "psnDefined", g->psn_defined);
            cJSON_AddNumberToObject(go, "psnEarned", g->psn_earned);
            cJSON_AddNumberToObject(go, "localDefined", g->local_defined);
            cJSON_AddNumberToObject(go, "localEarned", g->local_earned);
            cJSON_AddNumberToObject(go, "combinedDefined", g->combined_defined);
            cJSON_AddNumberToObject(go, "combinedEarned", g->combined_earned);
            cJSON_AddNumberToObject(go, "platinum", g->combined_p);
            cJSON_AddNumberToObject(go, "gold", g->combined_g);
            cJSON_AddNumberToObject(go, "silver", g->combined_s);
            cJSON_AddNumberToObject(go, "bronze", g->combined_b);
            cJSON_AddNumberToObject(go, "bothEarned", g->both_earned);
            cJSON_AddNumberToObject(go, "psnOnlyEarned", g->psn_only_earned);
            cJSON_AddNumberToObject(go, "localOnlyEarned", g->local_only_earned);
        }

        char *printed = cJSON_PrintUnformatted(root.get());
        std::string res = printed ? printed : "{}";
        if (printed) cJSON_free(printed);
        return res;
    }

    bool game_detail_json(const std::string &npwr, std::string &out_json) const {
        std::lock_guard<std::mutex> lk(mu_);
        const CombinedGameView *found = nullptr;
        for (const auto &g : report_.games) {
            if (g.npwr == npwr) {
                found = &g;
                break;
            }
        }
        if (!found) return false;

        detail::JsonPtr root(cJSON_CreateObject());
        cJSON_AddStringToObject(root.get(), "npwr", found->npwr.c_str());
        cJSON_AddStringToObject(root.get(), "title", found->title.c_str());
        cJSON_AddStringToObject(root.get(), "platform", found->platform.c_str());
        cJSON_AddStringToObject(root.get(), "bucket", found->platform_bucket.c_str());
        cJSON_AddStringToObject(root.get(), "source", found->source_kind().c_str());
        cJSON_AddBoolToObject(root.get(), "inPsn", found->in_psn ? 1 : 0);
        cJSON_AddBoolToObject(root.get(), "inLocal", found->in_local ? 1 : 0);
        cJSON_AddBoolToObject(root.get(), "hasUcpIcon", found->has_ucp_icon ? 1 : 0);
        cJSON_AddStringToObject(root.get(), "iconUrl", found->icon_url.c_str());
        cJSON_AddNumberToObject(root.get(), "psnDefined", found->psn_defined);
        cJSON_AddNumberToObject(root.get(), "psnEarned", found->psn_earned);
        cJSON_AddNumberToObject(root.get(), "localDefined", found->local_defined);
        cJSON_AddNumberToObject(root.get(), "localEarned", found->local_earned);
        cJSON_AddNumberToObject(root.get(), "combinedDefined", found->combined_defined);
        cJSON_AddNumberToObject(root.get(), "combinedEarned", found->combined_earned);
        cJSON_AddNumberToObject(root.get(), "bothEarned", found->both_earned);
        cJSON_AddNumberToObject(root.get(), "psnOnlyEarned", found->psn_only_earned);
        cJSON_AddNumberToObject(root.get(), "localOnlyEarned", found->local_only_earned);

        cJSON *arr = cJSON_AddArrayToObject(root.get(), "trophies");
        for (const auto &t : found->trophies) {
            cJSON *to = cJSON_CreateObject();
            cJSON_AddItemToArray(arr, to);
            cJSON_AddNumberToObject(to, "id", t.id);
            cJSON_AddStringToObject(to, "grade", t.grade.c_str());
            cJSON_AddBoolToObject(to, "hidden", t.hidden ? 1 : 0);
            cJSON_AddStringToObject(to, "name", t.name.c_str());
            cJSON_AddStringToObject(to, "description", t.description.c_str());
            cJSON_AddStringToObject(to, "iconUrl", t.icon_url.c_str());
            cJSON_AddBoolToObject(to, "psnEarned", t.psn_earned ? 1 : 0);
            cJSON_AddStringToObject(to, "psnUnlockedAt", t.psn_unlocked_at.c_str());
            cJSON_AddBoolToObject(to, "localEarned", t.local_earned ? 1 : 0);
            cJSON_AddStringToObject(to, "localUnlockedAt", t.local_unlocked_at.c_str());
            cJSON_AddBoolToObject(to, "combinedEarned", t.combined_earned() ? 1 : 0);
            cJSON_AddStringToObject(to, "state", t.source_state().c_str());
        }

        char *printed = cJSON_PrintUnformatted(root.get());
        out_json = printed ? printed : "{}";
        if (printed) cJSON_free(printed);
        return true;
    }

    bool find_ucp_path(const std::string &npwr, std::string &ucp_path) const {
        std::lock_guard<std::mutex> lk(mu_);
        for (const auto &g : report_.games) {
            if (g.npwr == npwr && !g.ucp_path.empty()) {
                ucp_path = g.ucp_path;
                return true;
            }
        }
        return false;
    }

    bool has_cached_icon(const std::string &npwr) const {
        if (!is_valid_npwr(npwr)) return false;
        struct stat st{};
        return stat((icons_dir_ + "/" + npwr + ".img").c_str(), &st) == 0 && st.st_size > 8;
    }

    static const char *detect_image_mime(const std::vector<uint8_t> &buf) {
        if (buf.size() >= 8 && buf[0] == 0x89 && buf[1] == 'P' && buf[2] == 'N' && buf[3] == 'G') {
            return "image/png";
        }
        if (buf.size() >= 3 && buf[0] == 0xFF && buf[1] == 0xD8 && buf[2] == 0xFF) {
            return "image/jpeg";
        }
        if (buf.size() >= 12 && std::memcmp(buf.data(), "RIFF", 4) == 0 && std::memcmp(buf.data() + 8, "WEBP", 4) == 0) {
            return "image/webp";
        }
        return nullptr;
    }

    bool save_cached_icon(const std::string &npwr, const std::string &bytes, std::string &err) const {
        if (!is_valid_npwr(npwr)) {
            err = "Invalid NPWR";
            return false;
        }
        if (bytes.size() < 8 || bytes.size() > 4u * 1024u * 1024u) {
            err = "Icon size out of range";
            return false;
        }
        std::vector<uint8_t> vec(bytes.begin(), bytes.end());
        if (!detect_image_mime(vec)) {
            err = "Unsupported image format (expected PNG, JPEG, or WebP)";
            return false;
        }
        ensure_dir_recursive(icons_dir_);
        std::string dst = icons_dir_ + "/" + npwr + ".img";
        std::string tmp = dst + ".tmp";
        FILE *f = std::fopen(tmp.c_str(), "wb");
        if (!f) {
            err = "Failed to open icon cache path";
            return false;
        }
        size_t w = std::fwrite(bytes.data(), 1, bytes.size(), f);
        std::fclose(f);
        if (w != bytes.size() || std::rename(tmp.c_str(), dst.c_str()) != 0) {
            std::remove(tmp.c_str());
            err = "Failed writing icon cache file";
            return false;
        }
        return true;
    }

    bool load_cached_icon(const std::string &npwr, std::vector<uint8_t> &out, std::string &mime) const {
        if (!is_valid_npwr(npwr)) return false;
        if (!read_file_bounded(icons_dir_ + "/" + npwr + ".img", 4u * 1024u * 1024u, out)) return false;
        const char *m = detect_image_mime(out);
        if (!m) return false;
        mime = m;
        return true;
    }

    CombinedReport report_copy() const {
        std::lock_guard<std::mutex> lk(mu_);
        return report_;
    }

private:
    void rebuild_locked() {
        report_ = build_combined_report(local_scan_, psn_lib_, requested_uid_, foreground_uid_);
    }

    std::string cache_path_;
    std::string icons_dir_;
    std::string local_root_;
    std::string foreground_uid_;
    std::string requested_uid_;

    mutable std::mutex mu_;
    LocalSystemScan local_scan_;
    PsnLibrary psn_lib_;
    CombinedReport report_;
    PsnFetchProgress fetch_progress_;
};

} // namespace trophy_viewer
