// The Library redesign: Spotify's Your Library kept, with its controllers, its list and its rows, decluttered
// to a library on black and restyled from the Kit. No settings of its own.
//
//     LibraryHeader.x   the header the way Home and Search have theirs: a large title at the leading edge, the
//                       avatar at the trailing edge, and the filter chips on glass over the list below iOS 26.
//                       A folder opened from the library is the same header, its back button and its own
//                       controls kept
//     LibraryRows.x     every row and grid card: the artwork at the Kit's radius with continuous corners, a
//                       circular one left round, and a hairline between the rows
//     LibraryTabOpen.x  a tab that opens the library filtered shows its list only once the filtered set is in, with a
//                       skeleton of the rows when that takes longer than 300 ms
//     LibrarySearch.x   the search inside the library: its field a glass capsule, the way the Search tab's is
//                       (Redesigned/Navbar/SearchField.x)
//     LibraryPlayingColour.x  the playing song's color at the top of the page, when its switch is on
//     LibraryPinnedRow.x  the pinned items as a row of large covers over the list, when its switch is on
//     LibrarySettings.m the Library page of Mod Settings
//
// Every hook installs only while Redesigned UI is on (SGRedesignedUI).
// Threading: main thread only.
#import <UIKit/UIKit.h>

// The list of every library page (trees/clean/library/03.txt:25).
extern NSString *const SGRLibraryListIdentifier;

// LibraryHeader.x. The scrim Spotify lays behind a library header taken out, so the soft scroll edge
// (Kit/SGREdgeEffect.x) is what keeps the header clear of the list under it. A header without one is left
// alone; the folder's has none.
void SGRLibraryClearScrim(UIView *header);

// LibraryTabOpen.x. The bar's tab is opening `uri`: Playlists and Playlists by You hold the new page's list until the
// filtered set is in. Any other URI is let through.
void SGRLibraryTabOpening(NSString *uri);

// LibraryPlayingColour.x. The page's top washed in the playing song's color (SGRKeyLibraryPlayingColour); called on
// every layout pass of the root page, and does nothing with the switch off. Read at launch.
void SGRLibraryWash(UIView *page, UIView *header);
#define SGRKeyLibraryPlayingColour @"spotifyglass.redesign.library.playingColor"

// LibraryHeader.x: asks Your Library's root header for a layout pass.
void SGRLibraryHeaderRefresh(void);
// LibrarySettings.m, for Mod Settings (App/ModSettings.x).
UIViewController *SGRLibrarySettingsPage(void);

// LibraryPinnedRow.x. The pinned items as a row of large covers over the list. Read at launch.
#define SGRKeyLibraryPinnedRow @"spotifyglass.redesign.library.pinnedRow"
// Whether this Spotify draws its pins in the section the row is made of: from 9.1.90. Older ones have the flag, over another layout.
BOOL SGRLibraryPinnedRowAvailable(void);
// An artist's picture comes already cut to a circle.
BOOL SGRPictureIsRound(UIImage *image);
