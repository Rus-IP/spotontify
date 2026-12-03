#import "Core/SGCore.h"
#import "Settings/SGPage.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Navigation/Links.h"
#import "FriendsActivity.h"
#import "FriendsActivityGating.h"

// Mod Settings > Friends Activity: the switches only. Friends' live statuses are Spotify's own, in its
// Side Drawer carousel and friend sheets, which the first switch unlocks (issue #6).

static NSString *const kFooter = @"Listening Activity unlocks Spotify's native Side Drawer carousel and friend sheets after restarting Spotify. Home avatar ring lights up Spotify's pulse indicator on Home whenever a followed friend is listening now.";

@interface SGFriendsActivityViewController : SGPage
@end

@implementation SGFriendsActivityViewController

- (instancetype)init {
    if (!(self = [super initWithStyle:UITableViewStyleInsetGrouped])) return nil;
    self.title = @"Friends Activity";
    return self;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    SGInsetForBars(self.tableView);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 3;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    return SGSectionHeader(tableView, @"LISTENING ACTIVITY");
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return SGSectionHeaderHeight();
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    return SGSectionFooter(tableView, kFooter);
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return SGSectionFooterHeight(tableView, kFooter);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = SGDequeueCell(tableView, @"info");
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;

    if (indexPath.row == 0) {
        SGFillCell(cell, @"Listening Activity", @"Side drawer carousel and friend details", nil, @"person.2.wave.2");
        UISwitch *toggle = [UISwitch new];
        toggle.onTintColor = SGGreen();
        toggle.on = SGFlag(SGKeyListeningActivity, NO);
        [toggle addTarget:self action:@selector(listeningActivityToggled:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if (indexPath.row == 1) {
        BOOL parentOn = SGFlag(SGKeyListeningActivity, NO);
        SGFillCell(cell, @"Home avatar ring", @"Pulse ring on Home when a friend is listening", nil, @"circle.dotted.circle");
        UISwitch *toggle = [UISwitch new];
        toggle.onTintColor = SGGreen();
        toggle.on = SGFlag(SGKeyListeningActivityHomeRing, YES);
        toggle.enabled = parentOn;
        [toggle addTarget:self action:@selector(homeRingToggled:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else {
        SGFillCell(cell, @"Spotify Activity Settings", @"Manage sharing and who can see your activity", nil, @"gearshape");
        cell.accessoryView = SGChevronView();
    }
    return cell;
}

- (void)listeningActivityToggled:(UISwitch *)toggle {
    SGSetEnabled(SGKeyListeningActivity, toggle.isOn);
    [self.tableView reloadData];
    SGOfferRestart(@"Restart Spotify to apply the Listening Activity change.");
}

- (void)homeRingToggled:(UISwitch *)toggle {
    SGSetEnabled(SGKeyListeningActivityHomeRing, toggle.isOn);
    SGFriendsActivityNotifyRingSettingChanged();
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == 2) {
        SGOpenSpotifyURI([NSURL URLWithString:@"spotify:listening-activity:settings"]);
    }
}

@end

UIViewController *SGFriendsActivityPage(void) {
    return [[SGFriendsActivityViewController alloc] init];
}
