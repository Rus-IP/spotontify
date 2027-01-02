#import <Foundation/Foundation.h>

// Resolves what the Live Activity strip shows on its left side:
// - *outName: non-empty label (Spotify's page name, or a status label when no page applies).
// - *outKind: short kind tag ("autoplay", "queue", "radio", "dj", "collection", "album",
//             "artist", "playlist", "show", "audiobook", "search", "local", "track") for the icon.
// - *outURI:  openable spotify: page URI when tapping should open a page (shown with chevron),
//             or nil for non-linkable status labels (shown muted without chevron).
void SGLiveActivityStripContextResolve(NSString *contextURI,
                                       NSString *provider,
                                       NSDictionary *contextMetadata,
                                       NSString *trackURI,
                                       NSDictionary *trackMetadata,
                                       NSString *artistName,
                                       NSString *playOriginFeature,
                                       NSString *playOriginViewURI,
                                       NSString **outURI,
                                       NSString **outName,
                                       NSString **outKind);
