// Shared playing-track row indicator & highlight for redesigned Album and Playlist/Liked Songs pages.
//
// Default behavior: Spotify's own inline indicator is left untouched when playing from the page's context;
// when the currently playing track is launched from elsewhere (queue, another playlist, album), a thin
// vertical accent bar is drawn on the leading edge with a compact inline equalizer and tinted title.
// Two opt-in switches live in Appearance:
//   - Apple Music playing indicator: moves the equalizer onto the playlist cover (over a dark scrim) or
//     in place of the album track number, concealing Spotify's inline indicator and shifting the title back.
//   - Highlight playing track row: adds a soft borderless rounded tint behind the playing row and hides
//     the row's bottom hairline.
//
// Threading: main thread only (except SGObservePrefs read, which hops to main when a key changes).
#import <UIKit/UIKit.h>

@class SGModSection;

// Off until switched on (Appearance -> Playing track). Both apply at once.
#define SGRKeyPlayingRowAppleMusic @"spotifyglass.redesign.playingRow.appleMusic"
#define SGRKeyPlayingRowTint @"spotifyglass.redesign.playingRow.tint"

BOOL SGRPlayingRowAppleMusicEnabled(void);
BOOL SGRPlayingRowTintEnabled(void);

// The Appearance settings section for the two playing-track toggles.
SGModSection *SGRPlayingRowSection(void);

// Keeps `page` registered (weakly) so playback state changes, pause/resume, and setting toggles relayout
// its track rows and update active equalizer animations.
void SGRPlayingRowWatchPage(UIView *page, void (^relayout)(UIView *page));

// Extracts Spotify's track id from the row's ContextMenuButton-<id> accessibility identifier, or nil.
NSString *SGRPlayingRowTrackIDFromRow(UIView *row);

// YES when the row matches the currently playing track (by track id when both sides have one, else by
// normalized title + artist).
BOOL SGRPlayingRowMatches(NSString *trackID, NSString *titleText, NSString *subtitleText, NSString *albumArtist);

// Restores any mutations applied by SGRPlayingRowApply on `row`. Safe and fast when none were applied.
void SGRPlayingRowRestore(UIView *row);

// YES while `indicator` is hidden by SGRPlayingRowApply (Apple Music mode), so AlbumRows's indicator observer
// does not mistake our concealment for Spotify turning playback off.
BOOL SGRPlayingRowIndicatorConcealed(UIView *indicator);

// Applies the playing-track indicator/bar/tint on `row`. Returns YES when the caller should hide the
// row's bottom hairline (i.e. borderless row tint is active on this row).
BOOL SGRPlayingRowApply(UIView *row,
                        UIView *titleView,
                        UILabel *titleLabel,
                        UIView *nativeIndicator,
                        UIView *trackNumberView,
                        UIView *coverView,
                        UIView *drawnBadge,
                        UIColor *field,
                        NSString *trackID,
                        NSString *subtitleText,
                        NSString *albumArtist,
                        BOOL isPlaylistStyle);
