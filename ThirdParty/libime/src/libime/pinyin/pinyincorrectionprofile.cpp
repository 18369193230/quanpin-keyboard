/*
 * SPDX-FileCopyrightText: 2024-2024 CSSlayer <wengxt@gmail.com>
 *
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */
#include "pinyincorrectionprofile.h"
#include <cstddef>
#include <memory>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>
#include <fcitx-utils/macros.h>
#include "pinyindata.h"
#include "pinyinencoder.h"

namespace libime {

namespace {

/*
 * Helper function to create mapping based on keyboard rows.
 * Function assume that the key can only be corrected to the key adjcent to it.
 */
std::unordered_map<char, std::vector<char>>
mappingFromRows(const std::vector<std::string> &rows) {
    std::unordered_map<char, std::vector<char>> result;
    for (const auto &row : rows) {
        for (size_t i = 0; i < row.size(); i++) {
            std::vector<char> items;
            if (i > 0) {
                items.push_back(row[i - 1]);
            }
            if (i + 1 < row.size()) {
                items.push_back(row[i + 1]);
            }
            result[row[i]] = std::move(items);
        }
    }
    return result;
}

std::unordered_map<char, std::vector<char>>
getProfileMapping(BuiltinPinyinCorrectionProfile profile) {
    switch (profile) {
    case BuiltinPinyinCorrectionProfile::Qwerty:
        return mappingFromRows({"qwertyuiop", "asdfghjkl", "zxcvbnm"});
    case BuiltinPinyinCorrectionProfile::T9:
    case BuiltinPinyinCorrectionProfile::T9Full: {
        // Letter -> its keypad digit. A mapping whose
        // values are all single digits is a keypad
        // mapping: the constructor then adds the full
        // digit pattern of every syllable as an exact
        // entry (see below), instead of one-position
        // correction variants.
        std::unordered_map<char, std::vector<char>> result;
        const std::vector<std::string> rows = {
            "abc", "def", "ghi", "jkl",
            "mno", "pqrs", "tuv", "wxyz"};
        for (size_t i = 0; i < rows.size(); i++) {
            for (char chr : rows[i]) {
                result[chr] = {static_cast<char>('2' + i)};
            }
        }
        return result;
    }
    }

    return {};
}

bool isKeypadMapping(
    const std::unordered_map<char, std::vector<char>> &mapping) {
    if (mapping.empty()) {
        return false;
    }
    for (const auto &[chr, subs] : mapping) {
        (void)chr;
        if (subs.size() != 1 || subs[0] < '2' || subs[0] > '9') {
            return false;
        }
    }
    return true;
}
} // namespace

class PinyinCorrectionProfilePrivate {
public:
    PinyinMap pinyinMap_;
    std::unordered_map<char, std::vector<char>> correctionMap_;
};

PinyinCorrectionProfile::PinyinCorrectionProfile(
    BuiltinPinyinCorrectionProfile profile)
    : PinyinCorrectionProfile(
          getProfileMapping(profile),
          profile != BuiltinPinyinCorrectionProfile::T9Full) {}

PinyinCorrectionProfile::PinyinCorrectionProfile(
    const std::unordered_map<char, std::vector<char>> &mapping)
    : PinyinCorrectionProfile(mapping, true) {}

PinyinCorrectionProfile::PinyinCorrectionProfile(
    const std::unordered_map<char, std::vector<char>> &mapping,
    bool keypadInitials)
    : d_ptr(std::make_unique<PinyinCorrectionProfilePrivate>()) {
    FCITX_D();
    d->correctionMap_ = mapping;
    // Fill with the original pinyin map.
    d->pinyinMap_ = getPinyinMapV2();
    if (mapping.empty()) {
        return;
    }
    std::vector<PinyinEntry> newEntries;
    if (isKeypadMapping(mapping)) {
        // Nine-key keypad: every syllable also matches
        // the digit pattern of its letters, exact (the
        // entry keeps its own fuzzy flags, never
        // Correction -- on the keypad the digits are
        // what the user meant, and correction pricing
        // would margin-filter the whole candidate
        // table). One extra entry per initial, keyed
        // by its first letter's digit with an invalid
        // final, gives jianpin and partial syllables
        // the same initial-only match full pinyin has.
        for (const auto &item : d->pinyinMap_) {
            std::string pattern;
            pattern.reserve(item.pinyin().size());
            bool mapped = true;
            for (char chr : item.pinyin()) {
                auto iter = mapping.find(chr);
                if (iter == mapping.end()) {
                    mapped = false;
                    break;
                }
                pattern.push_back(iter->second[0]);
            }
            if (mapped && !pattern.empty()) {
                newEntries.push_back(PinyinEntry(
                    pattern.data(), item.initial(), item.final(),
                    item.flags()));
            }
        }
        if (keypadInitials) for (char chr = PinyinEncoder::firstInitial;
             chr <= PinyinEncoder::lastInitial; chr++) {
            auto initial = static_cast<PinyinInitial>(chr);
            auto name = PinyinEncoder::initialToString(initial);
            if (name.empty()) {
                continue;
            }
            auto iter = mapping.find(name[0]);
            if (iter == mapping.end()) {
                continue;
            }
            std::string digit(1, iter->second[0]);
            newEntries.push_back(PinyinEntry(
                digit.data(), initial, PinyinFinal::Invalid,
                PinyinFuzzyFlag::None));
        }
        for (const auto &newEntry : newEntries) {
            d->pinyinMap_.insert(newEntry);
        }
        return;
    }
    // Re-map all entry with the correction mapping.
    for (const auto &item : d->pinyinMap_) {
        for (size_t i = 0; i < item.pinyin().size(); i++) {
            auto chr = item.pinyin()[i];
            auto swap = mapping.find(chr);
            if (swap == mapping.end() || swap->second.empty()) {
                continue;
            }
            auto newEntry = item.pinyin();
            for (auto sub : swap->second) {
                newEntry[i] = sub;
                newEntries.push_back(
                    PinyinEntry(newEntry.data(), item.initial(), item.final(),
                                item.flags() | PinyinFuzzyFlag::Correction));
                newEntry[i] = chr;
            }
        }
    }
    for (const auto &newEntry : newEntries) {
        d->pinyinMap_.insert(newEntry);
    }
}

PinyinCorrectionProfile::~PinyinCorrectionProfile() = default;

const PinyinMap &PinyinCorrectionProfile::pinyinMap() const {
    FCITX_D();
    return d->pinyinMap_;
}

const std::unordered_map<char, std::vector<char>> &
PinyinCorrectionProfile::correctionMap() const {
    FCITX_D();
    return d->correctionMap_;
}
} // namespace libime
