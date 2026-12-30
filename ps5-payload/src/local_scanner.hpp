#pragma once

#include "t2pd_reader.hpp"
#include <sqlite3.h>

#include <algorithm>
#include <dirent.h>
#include <map>
#include <set>
#include <string>
#include <sys/stat.h>
#include <vector>

namespace trophy_viewer {

struct LocalTrophyEntry {
    int id = 0;
    std::string grade = "B";
    bool hidden = false;
    bool earned = false;
    std::string unlocked_at;
    std::string name;
    std::string detail;
};

struct LocalGameRecord {
    std::string npwr;
    std::string platform; // "PS5" or "PS4"
    std::string title;
    std::string uid;
    std::string account_hex;
    std::string ucp_path;
    int total = 0;
    int earned = 0;
    int platinum = 0;
    int gold = 0;
    int silver = 0;
    int bronze = 0;
    std::vector<LocalTrophyEntry> trophies;
};

struct LocalProfileSnapshot {
    std::string uid;
    std::string account_hex;
    int ps5_games = 0;
    int ps4_games = 0;
    int total_earned = 0;
    int platinum = 0;
    int gold = 0;
    int silver = 0;
    int bronze = 0;
    std::vector<LocalGameRecord> games;
};

struct LocalSystemScan {
    std::string root_prefix;
    std::vector<LocalProfileSnapshot> profiles;
    std::map<std::string, std::string> ucp_paths_by_npwr;
    std::vector<std::string> warnings;
};

inline bool is_hex8(const std::string &s) {
    if (s.size() != 8) return false;
    for (char c : s) {
        bool ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        if (!ok) return false;
    }
    return true;
}

inline bool path_exists(const std::string &p) {
    struct stat st{};
    return stat(p.c_str(), &st) == 0;
}

inline bool is_dir(const std::string &p) {
    struct stat st{};
    return stat(p.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

inline std::vector<std::string> list_dir_names(const std::string &dir) {
    std::vector<std::string> names;
    DIR *d = opendir(dir.c_str());
    if (!d) return names;
    while (struct dirent *ent = readdir(d)) {
        if (std::strcmp(ent->d_name, ".") == 0 || std::strcmp(ent->d_name, "..") == 0) continue;
        names.emplace_back(ent->d_name);
    }
    closedir(d);
    std::sort(names.begin(), names.end());
    return names;
}

inline std::string grade_from_int(int g) {
    switch (g) {
        case 1: return "P";
        case 2: return "G";
        case 3: return "S";
        default: return "B";
    }
}

inline void add_grade_count(LocalGameRecord &rec, const std::string &grade) {
    if (grade == "P") rec.platinum++;
    else if (grade == "G") rec.gold++;
    else if (grade == "S") rec.silver++;
    else rec.bronze++;
}

inline void scan_ps4_trophy_local_db(
    const std::string &db_path,
    const std::string &uid,
    std::vector<LocalGameRecord> &out_games,
    std::vector<std::string> &warnings
) {
    if (!path_exists(db_path)) return;
    bool has_wal = path_exists(db_path + "-wal") || path_exists(db_path + "-shm");
    std::string uri = "file:" + db_path + (has_wal ? "?mode=ro" : "?mode=ro&immutable=1");

    sqlite3 *db = nullptr;
    if (sqlite3_open_v2(uri.c_str(), &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nullptr) != SQLITE_OK) {
        if (db) sqlite3_close(db);
        warnings.push_back("Could not open PS4 trophy_local.db for user " + uid);
        return;
    }

    auto has_col = [&](const char *table, const char *col) -> bool {
        sqlite3_stmt *st = nullptr;
        std::string sql = std::string("PRAGMA table_info(") + table + ")";
        if (sqlite3_prepare_v2(db, sql.c_str(), -1, &st, nullptr) != SQLITE_OK) return false;
        bool found = false;
        while (sqlite3_step(st) == SQLITE_ROW) {
            const unsigned char *name = sqlite3_column_text(st, 1);
            if (name && std::strcmp(reinterpret_cast<const char *>(name), col) == 0) {
                found = true;
                break;
            }
        }
        sqlite3_finalize(st);
        return found;
    };

    if (!has_col("tbl_trophy_title", "trophy_title_id") || !has_col("tbl_trophy_flag", "unlocked")) {
        sqlite3_close(db);
        return;
    }

    std::string tid_col = has_col("tbl_trophy_flag", "trophyid") ? "trophyid" : "trophy_id";
    bool has_flag_npwr = has_col("tbl_trophy_flag", "trophy_title_id");
    bool has_flag_title_fk = has_col("tbl_trophy_flag", "title_id");
    bool has_flag_title = has_col("tbl_trophy_flag", "title");
    bool has_flag_desc = has_col("tbl_trophy_flag", "description");
    bool has_flag_hidden = has_col("tbl_trophy_flag", "hidden");

    sqlite3_stmt *title_st = nullptr;
    const char *title_sql = has_col("tbl_trophy_title", "title")
        ? "SELECT id, trophy_title_id, title FROM tbl_trophy_title"
        : "SELECT id, trophy_title_id, trophy_title_id FROM tbl_trophy_title";
    if (sqlite3_prepare_v2(db, title_sql, -1, &title_st, nullptr) != SQLITE_OK) {
        sqlite3_close(db);
        return;
    }

    while (sqlite3_step(title_st) == SQLITE_ROW) {
        int db_tid = sqlite3_column_int(title_st, 0);
        const char *np_raw = reinterpret_cast<const char *>(sqlite3_column_text(title_st, 1));
        const char *t_raw = reinterpret_cast<const char *>(sqlite3_column_text(title_st, 2));
        if (!np_raw) continue;
        std::string npwr = np_raw;
        if (!is_valid_npwr(npwr)) continue;

        LocalGameRecord rec;
        rec.npwr = npwr;
        rec.platform = "PS4";
        rec.title = (t_raw && t_raw[0]) ? t_raw : npwr;
        rec.uid = uid;

        std::string flag_sql = "SELECT " + tid_col + ", grade, unlocked, time_unlocked, " +
                               std::string(has_flag_hidden ? "hidden" : "0") + ", " +
                               std::string(has_flag_title ? "title" : "''") + ", " +
                               std::string(has_flag_desc ? "description" : "''") +
                               " FROM tbl_trophy_flag WHERE " +
                               (has_flag_npwr ? "trophy_title_id=?" : (has_flag_title_fk ? "title_id=?" : "1=0")) +
                               " ORDER BY " + tid_col;
        sqlite3_stmt *fst = nullptr;
        if (sqlite3_prepare_v2(db, flag_sql.c_str(), -1, &fst, nullptr) == SQLITE_OK) {
            if (has_flag_npwr) {
                sqlite3_bind_text(fst, 1, npwr.c_str(), -1, SQLITE_TRANSIENT);
            } else if (has_flag_title_fk) {
                sqlite3_bind_int(fst, 1, db_tid);
            }
            while (sqlite3_step(fst) == SQLITE_ROW) {
                LocalTrophyEntry te;
                te.id = sqlite3_column_int(fst, 0);
                te.grade = grade_from_int(sqlite3_column_int(fst, 1));
                te.earned = sqlite3_column_int(fst, 2) != 0;
                const char *dt_raw = reinterpret_cast<const char *>(sqlite3_column_text(fst, 3));
                te.unlocked_at = (te.earned && dt_raw) ? dt_raw : "";
                te.hidden = sqlite3_column_int(fst, 4) != 0;
                const char *nm = reinterpret_cast<const char *>(sqlite3_column_text(fst, 5));
                const char *ds = reinterpret_cast<const char *>(sqlite3_column_text(fst, 6));
                te.name = (nm && nm[0]) ? nm : ("Trophy #" + std::to_string(te.id));
                te.detail = ds ? ds : "";
                rec.total++;
                if (te.earned) {
                    rec.earned++;
                    add_grade_count(rec, te.grade);
                }
                rec.trophies.push_back(std::move(te));
            }
            sqlite3_finalize(fst);
        }
        out_games.push_back(std::move(rec));
    }
    sqlite3_finalize(title_st);
    sqlite3_close(db);
}

inline LocalSystemScan scan_local_ps5(const std::string &root_prefix = "") {
    LocalSystemScan result;
    result.root_prefix = root_prefix;
    std::string home_dir = root_prefix + "/user/home";
    std::string conf_dir = root_prefix + "/user/trophy2/nobackup/conf";
    std::string ps4_conf_dir = root_prefix + "/user/trophy/conf";

    if (!is_dir(home_dir)) {
        result.warnings.push_back("Directory not found: " + home_dir);
        return result;
    }

    // Parse all TROPHY.UCP catalogs by NPWR (preferring matching SHA-1 if multiple)
    std::map<std::string, UcpCatalog> catalogs_by_hash;
    std::map<std::string, std::pair<std::string, UcpCatalog>> catalogs_by_npwr;
    for (const auto &entry : list_dir_names(conf_dir)) {
        if (!is_valid_npwr(entry)) continue;
        std::string ucp_path = conf_dir + "/" + entry + "/TROPHY.UCP";
        if (!path_exists(ucp_path)) continue;
        UcpCatalog cat;
        if (parse_ucp_metadata(ucp_path, cat)) {
            catalogs_by_hash[cat.npwr + ":" + cat.sha1_hex] = cat;
            catalogs_by_npwr[cat.npwr] = {ucp_path, cat};
            result.ucp_paths_by_npwr[cat.npwr] = ucp_path;
        } else {
            result.ucp_paths_by_npwr[entry] = ucp_path;
        }
    }

    // Scan PS4 TROPHY.TRP containers if present under /user/trophy/conf/<NPWR>/TROPHY.TRP
    for (const auto &entry : list_dir_names(ps4_conf_dir)) {
        if (!is_valid_npwr(entry)) continue;
        std::string trp_path = ps4_conf_dir + "/" + entry + "/TROPHY.TRP";
        if (path_exists(trp_path) && result.ucp_paths_by_npwr.find(entry) == result.ucp_paths_by_npwr.end()) {
            result.ucp_paths_by_npwr[entry] = trp_path;
        }
    }

    for (const auto &uid : list_dir_names(home_dir)) {
        if (!is_hex8(uid)) continue;
        std::string user_root = home_dir + "/" + uid;
        std::string data_dir = user_root + "/trophy2/nobackup/data";
        std::string ps4_db = user_root + "/trophy/db/trophy_local.db";
        if (!is_dir(data_dir) && !path_exists(ps4_db)) continue;

        LocalProfileSnapshot prof;
        prof.uid = uid;

        // 1. Scan PS5 trophy2 TRPTITLE.DAT files
        for (const auto &npwr : list_dir_names(data_dir)) {
            if (!is_valid_npwr(npwr)) continue;
            std::string dat_path = data_dir + "/" + npwr + "/TRPTITLE.DAT";
            if (!path_exists(dat_path)) continue;

            std::vector<uint8_t> bytes;
            if (!read_file_bounded(dat_path, 1024 * 1024, bytes)) {
                result.warnings.push_back("Unreadable DAT: " + dat_path);
                continue;
            }
            ParsedDat dat;
            std::string perr;
            if (!parse_trptitle_dat(bytes, dat, perr)) {
                result.warnings.push_back(npwr + ": " + perr);
                continue;
            }
            if (prof.account_hex.empty()) {
                prof.account_hex = dat.account_hex;
            }

            const UcpCatalog *cat = nullptr;
            std::string ucp_path;
            auto it_hash = catalogs_by_hash.find(dat.npwr + ":" + dat.catalog_hash);
            if (it_hash != catalogs_by_hash.end()) {
                cat = &it_hash->second;
                auto it_p = catalogs_by_npwr.find(dat.npwr);
                if (it_p != catalogs_by_npwr.end()) ucp_path = it_p->second.first;
            } else {
                auto it_np = catalogs_by_npwr.find(dat.npwr);
                if (it_np != catalogs_by_npwr.end()) {
                    cat = &it_np->second.second;
                    ucp_path = it_np->second.first;
                }
            }

            LocalGameRecord rec;
            rec.npwr = dat.npwr;
            rec.platform = "PS5";
            rec.title = cat ? cat->title : dat.npwr;
            rec.uid = dat.uid;
            rec.account_hex = dat.account_hex;
            rec.ucp_path = ucp_path;
            rec.total = dat.total;
            rec.earned = dat.earned;

            for (const auto &dt : dat.trophies) {
                LocalTrophyEntry te;
                te.id = dt.id;
                te.earned = dt.earned;
                te.unlocked_at = dt.unlocked_at;
                if (cat) {
                    auto mt = cat->trophies.find(dt.id);
                    if (mt != cat->trophies.end()) {
                        te.grade = mt->second.grade;
                        te.hidden = mt->second.hidden;
                        te.name = mt->second.name;
                        te.detail = mt->second.detail;
                    }
                }
                if (te.name.empty()) te.name = "Trophy #" + std::to_string(dt.id);
                if (te.earned) add_grade_count(rec, te.grade);
                rec.trophies.push_back(std::move(te));
            }

            prof.ps5_games++;
            prof.total_earned += rec.earned;
            prof.platinum += rec.platinum;
            prof.gold += rec.gold;
            prof.silver += rec.silver;
            prof.bronze += rec.bronze;
            prof.games.push_back(std::move(rec));
        }

        // 2. Scan PS4 trophy_local.db if present on the PS5
        std::vector<LocalGameRecord> ps4_games;
        scan_ps4_trophy_local_db(ps4_db, uid, ps4_games, result.warnings);
        for (auto &g : ps4_games) {
            g.account_hex = prof.account_hex;
            prof.ps4_games++;
            prof.total_earned += g.earned;
            prof.platinum += g.platinum;
            prof.gold += g.gold;
            prof.silver += g.silver;
            prof.bronze += g.bronze;
            prof.games.push_back(std::move(g));
        }

        result.profiles.push_back(std::move(prof));
    }

    return result;
}

} // namespace trophy_viewer
