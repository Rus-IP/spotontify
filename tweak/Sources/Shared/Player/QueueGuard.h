// Queue protection (QueueGuard.x): asks for confirmation before starting a new track or context
// via Spotify's Play command while manually queued tracks are waiting in state.future.
// On by default (SGEnabled); switchable live on the Player settings page.
#import <Foundation/Foundation.h>

#define SGKeyQueueGuard @"spotifyglass.player.queueGuard"

// Lets the next Play command triggered explicitly by the mod (e.g. Go back / Continue album) bypass the prompt.
void SGQueueGuardAllowNextPlay(void);
void SGQueueGuardClearAllowNextPlay(void);
