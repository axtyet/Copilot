// The lyrics of the track playing, timed word by word where a source has them so. Looked up by the track's
// name, artist and length: NetEase Cloud Music (YRC, else LRC; by the track's own id when that player plays),
// Kugou (KRC), then LRCLIB (LRC). The formats are as Lyricify-Lyrics-Helper (Apache-2.0) documents them.
// Read on a worker thread; asked only while a surface shows lyrics (nowPlayingLyrics, the menu bar's entry).
#pragma once

#include <windows.h>

#include <functional>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

namespace atrium {

struct LyricWord {
    int startMs = 0, endMs = 0;
    std::wstring text; // with the space after it, if any
};

struct LyricLine {
    // Title: the track's name while nothing is sung yet or any more; Rest: an interlude (three dots).
    enum class Kind { Sung, Title, Rest };
    Kind kind = Kind::Sung;
    int startMs = 0, endMs = 0;
    std::vector<LyricWord> words;
    std::wstring translation;

    std::wstring Text() const;
};

struct Lyrics {
    std::vector<LyricLine> lines; // by start; at least one
    bool byWord = false;          // the words' times are the source's, not shared out over the line
};

struct LyricsQuery {
    std::wstring title, artist, neteaseId;
    int lengthMs = 0; // 0: not known
    bool operator==(const LyricsQuery&) const = default;

    // Keep the last submitted query stable while a player refines its timeline.
    enum class Change { None, Refine, Track };
    Change Update(LyricsQuery next);
};

// The formats' own timed lines, credits included; empty when `text` holds none.
std::vector<LyricLine> ParseYrc(std::wstring_view text);
std::vector<LyricLine> ParseKrc(std::wstring_view text);
std::vector<LyricLine> ParseLrc(std::wstring_view text);
// A zlib stream (KRC's).
bool InflateZlib(const uint8_t* data, size_t size, std::string& out);
// The lines to show: without the credits at the top, with the title before them and the interludes between.
std::vector<LyricLine> ArrangeLyrics(std::vector<LyricLine> lines, const LyricsQuery& query);

// Only successful lookups are posted. A by-line result can be followed by a by-word upgrade.
struct LyricsResult {
    LyricsQuery query;
    std::shared_ptr<const Lyrics> lyrics;
};

class LyricsSource {
public:
    using Fetch = std::function<std::wstring(const std::wstring& url)>;
    LyricsSource(HWND notify, UINT message, Fetch fetch = {}); // lParam: LyricsResult*
    ~LyricsSource();
    LyricsSource(const LyricsSource&) = delete;
    LyricsSource& operator=(const LyricsSource&) = delete;
    // Replaces the previous lookup. An empty title only cancels it. UI thread.
    void Request(LyricsQuery query);

private:
    struct State;
    std::unique_ptr<State> state_;
};

} // namespace atrium
