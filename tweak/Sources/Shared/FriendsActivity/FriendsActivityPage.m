#import "Core/SGCore.h"
#import "Settings/SGPage.h"
#import "Settings/SGPageStyle.h"
#import "Settings/SGModPage.h"
#import "Shared/Flags/Flags.h"
#import "Shared/Navigation/Links.h"
#import "FriendsActivity.h"
#import "FriendsActivityAPI.h"
#import "FriendsActivityGating.h"

static NSCache<NSString *, UIImage *> *avatarCache(void) {
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 80;
    });
    return cache;
}

static int compareFlagKey(const void *key, const void *def) {
    return strcmp(key, ((const SGFlagDef *)def)->key);
}

static NSArray<SGModSection *> *knownSections(NSArray<SGModSection *> *sections) {
    NSMutableArray<SGModSection *> *kept = [NSMutableArray array];
    for (SGModSection *section in sections) {
        NSIndexSet *rows = [section.rows indexesOfObjectsPassingTest:^BOOL(SGModRow *row, NSUInteger idx, BOOL *stop) {
            return !row.flag || bsearch(row.key.UTF8String, SGFlagTable, SGFlagCount, sizeof *SGFlagTable, compareFlagKey);
        }];
        if (!rows.count) continue;
        section.rows = [section.rows objectsAtIndexes:rows];
        [kept addObject:section];
    }
    return kept;
}

static UIViewController *nativeFlagsPage(void) {
    NSArray<SGModSection *> *sections = knownSections(@[
        SGNotedSection(@"Listening Activity (Spotify 9.2.2)", @[
            SGFlagRow(@"Listening activity enabled", @"ios-listening-activity.listening_activity_enabled"),
            SGFlagRow(@"Side drawer carousel", @"ios-listening-activity.carousel_enabled"),
            SGFlagRow(@"Two-row side drawer carousel", @"ios-listening-activity.two_row_side_drawer_carousel_enabled"),
            SGFlagRow(@"Show play context", @"ios-listening-activity.show_play_context"),
            SGFlagRow(@"Show 'view others' setting", @"ios-listening-activity.show_view_others_listening_activity_setting"),
            SGFlagRow(@"Show track row in settings sheet", @"ios-listening-activity.show_track_row_in_settings_sheet"),
            SGFlagRow(@"Activity sheet preview play", @"ios-listening-activity.activity_sheet_preview_play_enabled"),
            SGFlagRow(@"Side drawer onboarding", @"ios-listening-activity.show_onboarding_from_side_drawer"),
            SGFlagRow(@"Side drawer invite first", @"ios-listening-activity.side_drawer_invite_first_enabled"),
            SGFlagRow(@"Side drawer messaging invite", @"ios-listening-activity.side_drawer_messaging_invite_enabled"),
            SGFlagRow(@"Visibility indicator", @"ios-listeningactivity-commonflags.visibility_indicator_enabled"),
        ], @"Forces Spotify's built-in mobile Listening Activity flags. Restart Spotify after changing."),
        SGSection(@"Messages (Campfire) & Profile", @[
            SGFlagRow(@"Campfire (Messages) enabled", @"ios-campfire-properties-impl.campfire_feature_enabled"),
            SGFlagRow(@"Nav header listening activity", @"ios-campfire-properties-impl.nav_header_listening_activity_enabled"),
            SGFlagRow(@"Listening activity prompt", @"ios-campfire-properties-impl.listening_activity_prompt_enabled"),
            SGFlagRow(@"Add friend social graph", @"ios-campfire-addfriendspage-impl.listening_activity_add_friend_social_graph_enabled"),
            SGKillRow(@"Unhide profile friends features", @"ios-feature-profile.hide_friends_features"),
            SGFlagRow(@"Add friend button on profile", @"ios-feature-profile.add_friend_button_enabled"),
        ]),
        SGNotedSection(@"ProductState Overrides (Experimental)", @[
            SGOptionRow(@"Force Campfire (\"ENABLED\")", @"Overrides SPTCoreProductState[campfire] = ENABLED", SGKeyForceCampfireProductState),
            SGOptionRow(@"Force Listening Activity PS", @"Overrides Spotify.Feature.ListeningActivity (ALLOWED protobuf) + listening-activity keys", SGKeyForceListeningActivityProductState),
        ], @"Bypasses Spotify's server-side ProductState gates checked by CampfireFeatureAvailabilityImpl and ListeningActivity. Restart Spotify after changing."),
        SGSection(nil, @[
            SGWithSymbol(SGActionRow(@"Restart Spotify", @"Apply flag overrides now", ^{
                SGRestartSpotify();
            }), @"arrow.clockwise"),
        ]),
    ]);
    return [[SGModPage alloc] initWithTitle:@"Native Activity Flags"
                                      intro:@"Spike controls for Spotify's built-in Listening Activity & Messages flags. Changes apply after restart."
                                   sections:sections
                                     footer:nil];
}

static UIViewController *nativeURIsPage(void) {
    NSArray<NSArray<NSString *> *> *targets = @[
        @[@"Listening Activity Settings", @"spotify:listening-activity:settings"],
        @[@"Listening Activity Audience", @"spotify:listening-activity:audiencesetting"],
        @[@"Listening Activity Onboarding", @"spotify:listening-activity:onboarding"],
        @[@"Messages (Chat List)", @"spotify:chat-list"],
        @[@"Messages Add Friends", @"spotify:chat-add-friends"],
        @[@"Carousel (UBI-only in 9.2.2)", @"spotify:listeningactivity:carousel"],
        @[@"Shared Activity (UBI-only in 9.2.2)", @"spotify:listeningactivity:sharedactivity"],
    ];
    NSMutableArray<SGModRow *> *rows = [NSMutableArray array];
    for (NSArray<NSString *> *entry in targets) {
        NSString *label = entry[0];
        NSString *uriString = entry[1];
        NSURL *url = [NSURL URLWithString:uriString];
        NSString *via = nil;
        SGLinkRoute route = SGSpotifyURIRoute(url, &via);
        NSString *routeLabel = route == SGLinkRouteOpens ? @"Opens" : (route == SGLinkRouteNone ? @"No route" : @"Unknown");
        NSString *subtitle = via.length ? [NSString stringWithFormat:@"%@ (%@)", uriString, via] : uriString;
        SGModRow *row = SGStatActionRow(label, subtitle, ^NSString *{ return routeLabel; }, ^{
            BOOL opened = SGOpenSpotifyURI(url);
            if (!opened) {
                UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Could not open URI"
                                                                               message:uriString
                                                                        preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
                SGPresentDark(alert);
                [SGTopController() presentViewController:alert animated:YES completion:nil];
            }
        });
        [rows addObject:row];
    }
    return [[SGModPage alloc] initWithTitle:@"Native Activity URIs"
                                      intro:@"Checks which built-in Spotify Listening Activity / Messages URIs have active handlers on this build."
                                   sections:@[SGSection(@"Registered Routes", rows)]
                                     footer:nil];
}

#pragma mark - Friend Cell

@interface SGFriendActivityCell : UITableViewCell
@property (nonatomic, copy) NSString *avatarURL;
@property (nonatomic, strong) UIImageView *avatarView;
@property (nonatomic, strong) UIView *liveDot;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *timeLabel;
@property (nonatomic, strong) UILabel *trackLabel;
@property (nonatomic, strong) UILabel *contextLabel;
- (void)configureWithItem:(SGFriendActivityItem *)item;
@end

@implementation SGFriendActivityCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if (!(self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) return nil;
    self.backgroundColor = SGCardBackground();
    self.selectionStyle = UITableViewCellSelectionStyleDefault;

    _avatarView = [[UIImageView alloc] init];
    _avatarView.translatesAutoresizingMaskIntoConstraints = NO;
    _avatarView.contentMode = UIViewContentModeScaleAspectFill;
    _avatarView.clipsToBounds = YES;
    _avatarView.layer.cornerRadius = 22;
    _avatarView.tintColor = SGGrey();
    _avatarView.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];

    _liveDot = [[UIView alloc] init];
    _liveDot.translatesAutoresizingMaskIntoConstraints = NO;
    _liveDot.backgroundColor = SGGreen();
    _liveDot.layer.cornerRadius = 5;
    _liveDot.layer.borderWidth = 2;
    _liveDot.layer.borderColor = SGCardBackground().CGColor;

    _nameLabel = [[UILabel alloc] init];
    _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _nameLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    _nameLabel.textColor = UIColor.whiteColor;
    _nameLabel.numberOfLines = 1;

    _timeLabel = [[UILabel alloc] init];
    _timeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _timeLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    _timeLabel.textAlignment = NSTextAlignmentRight;
    [_timeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_timeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _trackLabel = [[UILabel alloc] init];
    _trackLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _trackLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    _trackLabel.textColor = [UIColor colorWithWhite:0.92 alpha:1];
    _trackLabel.numberOfLines = 1;

    _contextLabel = [[UILabel alloc] init];
    _contextLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _contextLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    _contextLabel.textColor = SGGrey();
    _contextLabel.numberOfLines = 1;

    [self.contentView addSubview:_avatarView];
    [self.contentView addSubview:_liveDot];
    [self.contentView addSubview:_nameLabel];
    [self.contentView addSubview:_timeLabel];
    [self.contentView addSubview:_trackLabel];
    [self.contentView addSubview:_contextLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_avatarView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:14],
        [_avatarView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [_avatarView.widthAnchor constraintEqualToConstant:44],
        [_avatarView.heightAnchor constraintEqualToConstant:44],

        [_liveDot.widthAnchor constraintEqualToConstant:10],
        [_liveDot.heightAnchor constraintEqualToConstant:10],
        [_liveDot.trailingAnchor constraintEqualToAnchor:_avatarView.trailingAnchor constant:1],
        [_liveDot.bottomAnchor constraintEqualToAnchor:_avatarView.bottomAnchor constant:1],

        [_nameLabel.leadingAnchor constraintEqualToAnchor:_avatarView.trailingAnchor constant:12],
        [_nameLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
        [_nameLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_timeLabel.leadingAnchor constant:-8],

        [_timeLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-14],
        [_timeLabel.centerYAnchor constraintEqualToAnchor:_nameLabel.centerYAnchor],

        [_trackLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
        [_trackLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-14],
        [_trackLabel.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:2],

        [_contextLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
        [_contextLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-14],
        [_contextLabel.topAnchor constraintEqualToAnchor:_trackLabel.bottomAnchor constant:2],
        [_contextLabel.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
    ]];
    return self;
}

- (void)configureWithItem:(SGFriendActivityItem *)item {
    self.nameLabel.text = item.userName.length ? item.userName : @"Friend";
    self.timeLabel.text = [item relativeTimeText];
    self.timeLabel.textColor = item.listeningNow ? SGGreen() : SGGrey();
    self.liveDot.hidden = !item.listeningNow;

    if (item.trackName.length && item.artistName.length) {
        self.trackLabel.text = [NSString stringWithFormat:@"%@ · %@", item.trackName, item.artistName];
    } else {
        self.trackLabel.text = item.trackName.length ? item.trackName : item.artistName;
    }

    NSString *ctx = item.contextName.length ? item.contextName : item.albumName;
    self.contextLabel.text = ctx.length ? [NSString stringWithFormat:@"♪ %@", ctx] : @" ";

    NSString *urlString = item.userImageURL.length ? item.userImageURL : item.trackImageURL;
    self.avatarURL = urlString;
    UIImage *placeholder = [UIImage systemImageNamed:@"person.crop.circle.fill"];
    if (!urlString.length) {
        self.avatarView.image = placeholder;
        return;
    }
    UIImage *cached = [avatarCache() objectForKey:urlString];
    if (cached) {
        self.avatarView.image = cached;
        return;
    }
    self.avatarView.image = placeholder;
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return;
    __weak SGFriendActivityCell *weakSelf = self;
    [[NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        UIImage *img = data.length ? [UIImage imageWithData:data] : nil;
        if (!img) return;
        [avatarCache() setObject:img forKey:urlString];
        dispatch_async(dispatch_get_main_queue(), ^{
            SGFriendActivityCell *cell = weakSelf;
            if (cell && [cell.avatarURL isEqualToString:urlString]) cell.avatarView.image = img;
        });
    }] resume];
}

@end

#pragma mark - Main Page

@interface SGFriendsActivityViewController : SGPage
@end

@implementation SGFriendsActivityViewController {
    SGFriendsActivityResult *_result;
    BOOL _loading;
}

- (instancetype)init {
    if (!(self = [super initWithStyle:UITableViewStyleInsetGrouped])) return nil;
    self.title = @"Friends Activity";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self.tableView registerClass:SGFriendActivityCell.class forCellReuseIdentifier:@"friend"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 68;

    UIRefreshControl *refresh = [[UIRefreshControl alloc] init];
    refresh.tintColor = UIColor.whiteColor;
    [refresh addTarget:self action:@selector(reloadFeed) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = refresh;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                style:UIBarButtonItemStylePlain
               target:self
               action:@selector(reloadFeed)];

    [self reloadFeed];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    SGInsetForBars(self.tableView);
}

- (void)reloadFeed {
    if (_loading) return;
    _loading = YES;
    [self.tableView reloadData];
    __weak SGFriendsActivityViewController *weakSelf = self;
    SGFriendsActivityFetch(^(SGFriendsActivityResult *result) {
        SGFriendsActivityViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_loading = NO;
        strongSelf->_result = result;
        [strongSelf.refreshControl endRefreshing];
        [strongSelf.tableView reloadData];
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return _result.items.count > 0 ? (NSInteger)_result.items.count : 1;
    }
    return 4;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    return SGSectionHeader(tableView, section == 0 ? @"RECENT & NOW PLAYING" : @"SPIKE DIAGNOSTICS & NATIVE 9.2.2");
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return SGSectionHeaderHeight();
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 && _result.items.count > 0) {
        SGFriendActivityCell *cell = [tableView dequeueReusableCellWithIdentifier:@"friend" forIndexPath:indexPath];
        [cell configureWithItem:_result.items[(NSUInteger)indexPath.row]];
        return cell;
    }

    UITableViewCell *cell = SGDequeueCell(tableView, @"info");
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;

    if (indexPath.section == 0) {
        if (_loading && !_result) {
            SGFillCell(cell, @"Checking friends activity…", @"Querying listening-activity/v1/feed via live spclient headers", nil, @"person.2");
        } else if (_result && _result.statusCode == 200) {
            SGFillCell(cell, @"No recent friend activity", @"Endpoint returned HTTP 200 with 0 friends (tap Probe below for full report)", nil, @"person.2.slash");
        } else {
            NSString *sub = _result.errorText ?: @"Pull to refresh to run the probe again.";
            SGFillCell(cell, @"Activity feed unavailable", sub, SGRed(), @"exclamationmark.triangle.fill");
        }
        return cell;
    }

    if (indexPath.row == 0) {
        NSString *sub = _loading
            ? @"Probing…"
            : (_result
                ? [NSString stringWithFormat:@"HTTP %ld (%@) · %lu friends · Tap for full report",
                   (long)_result.statusCode, _result.strategy ?: @"none", (unsigned long)_result.items.count]
                : @"Tap to run probe");
        SGFillCell(cell, @"Buddy List API Probe", sub, nil, @"antenna.radiowaves.left.and.right");
        cell.accessoryView = SGChevronView();
    } else if (indexPath.row == 1) {
        SGFillCell(cell, @"ProductState & Flags Report", @"Inspect live ProductState gates & flag reads (also in Console.app)", nil, @"doc.text.magnifyingglass");
        cell.accessoryView = SGChevronView();
    } else if (indexPath.row == 2) {
        SGFillCell(cell, @"Native 9.2.2 Activity Flags", @"Toggle built-in Listening Activity, Campfire & ProductState overrides", nil, @"flag.fill");
        cell.accessoryView = SGChevronView();
    } else {
        SGFillCell(cell, @"Test Native Activity URIs", @"Probe and open Spotify's built-in Listening Activity routes", nil, @"link");
        cell.accessoryView = SGChevronView();
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        if (_result.items.count == 0) {
            [self reloadFeed];
            return;
        }
        SGFriendActivityItem *item = _result.items[(NSUInteger)indexPath.row];
        [self showActionsForItem:item];
        return;
    }

    if (indexPath.row == 0) {
        [self showDiagnosticsAlert];
    } else if (indexPath.row == 1) {
        [self showGatingReportAlert];
    } else if (indexPath.row == 2) {
        SGShowPage(self, nativeFlagsPage());
    } else {
        SGShowPage(self, nativeURIsPage());
    }
}

- (void)showActionsForItem:(SGFriendActivityItem *)item {
    NSString *title = item.userName ?: @"Friend";
    NSString *msg = item.trackName.length
        ? [NSString stringWithFormat:@"%@ — %@", item.trackName, item.artistName ?: @""]
        : nil;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleActionSheet];
    if (item.trackURI.length) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Open Track" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            SGOpenSpotifyURI([NSURL URLWithString:item.trackURI]);
        }]];
    }
    if (item.contextURI.length) {
        NSString *ctxTitle = item.contextName.length
            ? [NSString stringWithFormat:@"Open %@", item.contextName]
            : @"Open Playlist / Context";
        [sheet addAction:[UIAlertAction actionWithTitle:ctxTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            SGOpenSpotifyURI([NSURL URLWithString:item.contextURI]);
        }]];
    } else if (item.albumURI.length) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Open Album" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            SGOpenSpotifyURI([NSURL URLWithString:item.albumURI]);
        }]];
    }
    if (item.artistURI.length) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Open Artist" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            SGOpenSpotifyURI([NSURL URLWithString:item.artistURI]);
        }]];
    }
    if (item.userURI.length) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Open Friend's Profile" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            SGOpenSpotifyURI([NSURL URLWithString:item.userURI]);
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = self.tableView;
        sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.tableView.bounds), CGRectGetMidY(self.tableView.bounds), 1, 1);
        sheet.popoverPresentationController.permittedArrowDirections = 0;
    }
    SGPresentDark(sheet);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showDiagnosticsAlert {
    NSString *report = _result.diagnostics.length ? _result.diagnostics : @"No probe result yet. Pull to refresh.";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Friends Activity Probe"
                                                                   message:report
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Copy Report" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIPasteboard.generalPasteboard.string = report;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Retry" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self reloadFeed];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showGatingReportAlert {
    NSString *report = SGFriendsGatingDiagnosticsReport();
    SGFriendsGatingLogToConsole();
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"ProductState & Flags Report"
                                                                   message:report
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Copy Report" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIPasteboard.generalPasteboard.string = report;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Log to Console" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        SGFriendsGatingLogToConsole();
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);
    [self presentViewController:alert animated:YES completion:nil];
}

@end

static UINavigationController *findNavigation(UIViewController *page) {
    if ([page isKindOfClass:UINavigationController.class]) return (UINavigationController *)page;
    for (UIViewController *child in page.childViewControllers) {
        UINavigationController *found = findNavigation(child);
        if (found) return found;
    }
    return nil;
}

UIViewController *SGFriendsActivityPage(void) {
    return [[SGFriendsActivityViewController alloc] init];
}

void SGOpenFriendsActivity(UIView *source) {
    UIViewController *owner = nil;
    for (UIResponder *r = source; r && !owner; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class]) owner = (UIViewController *)r;
    }
    UINavigationController *nav = nil;
    for (UIViewController *page = owner; page && !nav; page = page.parentViewController) nav = findNavigation(page);
    SGShowPage(nav.topViewController ?: SGTopController(), SGFriendsActivityPage());
}
