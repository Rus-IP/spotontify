#import "Core/SGCore.h"
#import "Settings/SGPage.h"
#import "Settings/SGPageStyle.h"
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
    return 3;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    return SGSectionHeader(tableView, section == 0 ? @"RECENT & NOW PLAYING" : @"LISTENING ACTIVITY");
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return SGSectionHeaderHeight();
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    if (section != 1) return nil;
    return SGSectionFooter(tableView, @"Listening Activity unlocks Spotify's native Side Drawer carousel and friend sheets after restarting Spotify. Home avatar ring lights up Spotify's pulse indicator on Home whenever a followed friend is listening now.");
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    if (section != 1) return CGFLOAT_MIN;
    return SGSectionFooterHeight(tableView, @"Listening Activity unlocks Spotify's native Side Drawer carousel and friend sheets after restarting Spotify. Home avatar ring lights up Spotify's pulse indicator on Home whenever a followed friend is listening now.");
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
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;

    if (indexPath.section == 0) {
        if (_loading && !_result) {
            SGFillCell(cell, @"Checking friends activity…", @"Pulling recent listening activity", nil, @"person.2");
        } else if (_result && _result.statusCode == 200) {
            SGFillCell(cell, @"No recent friend activity", @"Pull to refresh once your friends start listening", nil, @"person.2.slash");
        } else {
            NSString *sub = _result.errorText ?: @"Pull to refresh to try again.";
            SGFillCell(cell, @"Activity feed unavailable", sub, SGRed(), @"exclamationmark.triangle.fill");
        }
        return cell;
    }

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
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationNone];
    SGOfferRestart(@"Restart Spotify to apply the Listening Activity change.");
}

- (void)homeRingToggled:(UISwitch *)toggle {
    SGSetEnabled(SGKeyListeningActivityHomeRing, toggle.isOn);
    SGFriendsActivityNotifyRingSettingChanged();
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

    if (indexPath.row == 2) {
        SGOpenSpotifyURI([NSURL URLWithString:@"spotify:listening-activity:settings"]);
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
