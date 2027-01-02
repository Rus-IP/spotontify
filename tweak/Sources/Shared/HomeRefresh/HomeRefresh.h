// Home refresh control: keep the Home feed intact across tab switches and page returns instead of letting
// Spotify refetch and replace sections at the current scroll offset. Works under both looks.
#import <Foundation/Foundation.h>

@class SGModRow;

// Off until switched on; read at launch.
#define SGKeyHomeNoAutoRefresh @"spotifyglass.home.noAutoRefresh"

BOOL SGHomeNoAutoRefreshEnabled(void);
SGModRow *SGHomeNoAutoRefreshRow(void);
