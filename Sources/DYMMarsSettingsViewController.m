#import "DYMMarsSettingsViewController.h"
#import "DYMMarsManager.h"
#import "DYMMarsReflect.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>

#pragma mark - 设置入口注入

static void DYMMarsKVSet(id object, NSString *key, id value) {
    if (!object || !key.length) return;
    @try { [object setValue:value forKey:key]; }
    @catch (NSException *e) {}
}

static void DYMMarsSetBlock(id object, NSString *key, id block) {
    if (!object || !key.length) return;
    NSString *cap = [key stringByReplacingCharactersInRange:NSMakeRange(0, 1)
                                                 withString:[[key substringToIndex:1] uppercaseString]];
    SEL setter = NSSelectorFromString([NSString stringWithFormat:@"set%@:", cap]);
    if ([object respondsToSelector:setter]) {
        @try { ((void (*)(id, SEL, id))objc_msgSend)(object, setter, block); return; }
        @catch (NSException *e) {}
    }
    DYMMarsKVSet(object, key, block);
}

static UIViewController * DYMMarsTopViewController(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.isKeyWindow) continue;
            UIViewController *vc = window.rootViewController;
            while (vc.presentedViewController) vc = vc.presentedViewController;
            if (vc) return vc;
        }
    }
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        if (!window.isKeyWindow) continue;
        UIViewController *vc = window.rootViewController;
        while (vc.presentedViewController) vc = vc.presentedViewController;
        if (vc) return vc;
    }
    return nil;
}

void DYMMarsShowSettingsFromViewModel(id viewModel) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *host = nil;
        @try { host = [viewModel valueForKey:@"controllerDelegate"]; }
        @catch (NSException *e) {}
        if (![host isKindOfClass:UIViewController.class]) host = DYMMarsTopViewController();
        if (!host) return;

        if ([host.presentedViewController isKindOfClass:UINavigationController.class]) {
            UINavigationController *nav = (UINavigationController *)host.presentedViewController;
            if ([nav.topViewController isKindOfClass:DYMMarsSettingsViewController.class]) return;
        }

        UINavigationController *nav = [[UINavigationController alloc]
            initWithRootViewController:[[DYMMarsSettingsViewController alloc] init]];
        // 导航容器也不锁定外观，避免容器覆盖设置页的动态颜色。
        nav.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
        nav.modalPresentationStyle = UIModalPresentationAutomatic;
        [host presentViewController:nav animated:YES completion:nil];
    });
}

void DYMMarsShowSettings(void) {
    DYMMarsShowSettingsFromViewModel(nil);
}

static BOOL sDYMMarsSettingsEntryInstalled = NO;

BOOL DYMMarsSettingsEntryInstalled(void) {
    return sDYMMarsSettingsEntryInstalled;
}

NSArray * DYMMarsAugmentedSettingsSections(NSArray *sections, id viewModel) {
    if (![sections isKindOfClass:NSArray.class]) return sections;

    // 只在主设置页插（有「账号」或「通用」分区的页面），子页面不插
    BOOL isMain = NO;
    for (id section in sections) {
        NSString *header = [DYMMarsReflect valueFromObject:section forKey:@"sectionHeaderTitle"];
        if ([header isEqualToString:@"账号"] || [header isEqualToString:@"通用"]) { isMain = YES; break; }
    }
    if (!isMain) return sections;

    // 已插过就不再插
    for (id section in sections) {
        NSArray *items = [DYMMarsReflect valueFromObject:section forKey:@"itemArray"];
        for (id item in items ?: @[]) {
            NSString *identifier = [DYMMarsReflect valueFromObject:item forKey:@"identifier"];
            if ([identifier isEqualToString:@"DYMMarsEntry"]) return sections;
        }
    }

    Class itemClass = NSClassFromString(@"AWESettingItemModel");
    Class sectionClass = NSClassFromString(@"AWESettingSectionModel");
    if (!itemClass || !sectionClass) return sections;

    id item = [[itemClass alloc] init];
    void (^tap)(void) = ^{ DYMMarsShowSettingsFromViewModel(viewModel); };
    NSArray *values = @[
        @[ @"identifier", @"DYMMarsEntry" ],
        @[ @"title", @"火星助手" ],
        @[ @"detail", @"自动领取小火人火星" ],
        @[ @"type", @0 ],
        @[ @"svgIconImageName", @"ic_fire_outlined_20" ],
        @[ @"cellType", @26 ],
        @[ @"colorStyle", @2 ],
        @[ @"isEnable", @YES ],
        @[ @"isSwitchOn", @NO ],
    ];
    for (NSArray *pair in values) DYMMarsKVSet(item, pair[0], pair[1]);
    DYMMarsSetBlock(item, @"cellTappedBlock", tap);

    id section = [[sectionClass alloc] init];
    DYMMarsKVSet(section, @"itemArray", @[ item ]);
    DYMMarsKVSet(section, @"type", @0);
    DYMMarsKVSet(section, @"sectionHeaderHeight", @40);
    DYMMarsKVSet(section, @"sectionHeaderTitle", @"火星助手");

    NSMutableArray *newSections = [sections mutableCopy];
    [newSections insertObject:section atIndex:0];
    sDYMMarsSettingsEntryInstalled = YES;
    return newSections;
}

#pragma mark - 日志页

@interface DYMMarsLogViewController : UIViewController
@end

@implementation DYMMarsLogViewController {
    UITextView *_textView;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"运行日志";
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    _textView = [[UITextView alloc] initWithFrame:self.view.bounds];
    _textView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _textView.editable = NO;
    _textView.backgroundColor = [UIColor systemBackgroundColor];
    _textView.textColor = [UIColor labelColor];
    _textView.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    [self.view addSubview:_textView];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"复制全部" style:UIBarButtonItemStylePlain target:self action:@selector(copyAll)];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _textView.text = [[[DYMMarsManager shared] logs] componentsJoinedByString:@"\n"];
    if (_textView.text.length) {
        [_textView scrollRangeToVisible:NSMakeRange(_textView.text.length - 1, 1)];
    }
}

- (void)copyAll {
    UIPasteboard.generalPasteboard.string = _textView.text ?: @"";
}

@end

#pragma mark - 设置页

@interface DYMMarsSettingsViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@end

@implementation DYMMarsSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"火星助手";
    // 不强制浅色/深色，跟随宿主 App 与 iOS 系统外观自动切换。
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    self.tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    // 明确使用动态分组背景；不要依赖 UITableView 的默认背景推断。
    self.tableView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.backgroundView = nil;
    [self.view addSubview:self.tableView];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(doneTapped)];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(stateUpdated)
                                                 name:DYMMarsDidUpdateNotification
                                               object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)doneTapped {
    [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

- (void)stateUpdated {
    [self.tableView reloadData];
}

#pragma mark - 表格

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 2;
        case 1: return 2;
        case 2: return 3;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 2) {
        DYMMarsManager *manager = [DYMMarsManager shared];
        NSMutableString *footer = [NSMutableString string];
        if (manager.cachedConversationCount == 0) {
            [footer appendString:@"⚠️ 还没记录到会话：请先打开一次抖音「消息」页，再回来点「立即领取火星」。\n"];
        }
        [footer appendString:@"每天到点自动领取一次（需要抖音在运行；错过会在下次打开抖音时补领）。\n"
                          @"所有数据只保存在本机，请求走抖音自己的网络栈。\n"
                          @"插件版本 1.0.2"];
        return footer;
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"cell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellID];
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    cell.textLabel.textColor = [UIColor labelColor];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.textLabel.text = @"";
    cell.detailTextLabel.text = @"";
    cell.detailTextLabel.numberOfLines = 0;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    DYMMarsManager *manager = [DYMMarsManager shared];

    if (indexPath.section == 0 && indexPath.row == 0) {
        cell.textLabel.text = @"每天自动领取";
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = manager.autoEnabled;
        [sw addTarget:self action:@selector(autoToggled:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
    } else if (indexPath.section == 0 && indexPath.row == 1) {
        cell.textLabel.text = @"领取时间";
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%02ld:%02ld", (long)manager.hour, (long)manager.minute];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    } else if (indexPath.section == 1 && indexPath.row == 0) {
        cell.textLabel.text = @"立即领取火星";
        if (manager.running) {
            cell.detailTextLabel.text = @"正在领取…";
            UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            cell.accessoryView = spinner;
        } else {
            cell.detailTextLabel.text = @"对所有已记录的好友会话执行一次";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        }
    } else if (indexPath.section == 1 && indexPath.row == 1) {
        cell.textLabel.text = @"上次结果";
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@\n%@", manager.lastRunAtText, manager.lastResult];
    } else if (indexPath.section == 2 && indexPath.row == 0) {
        cell.textLabel.text = @"已记录会话";
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu 个 · 网络后端：%@",
                                     (unsigned long)manager.cachedConversationCount,
                                     manager.backendDescription];
    } else if (indexPath.section == 2 && indexPath.row == 1) {
        cell.textLabel.text = @"复制诊断信息";
        cell.detailTextLabel.text = @"一键复制完整诊断，直接粘贴发给开发者排查";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    } else if (indexPath.section == 2 && indexPath.row == 2) {
        cell.textLabel.text = @"运行日志";
        cell.detailTextLabel.text = @"查看最近的运行记录";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    DYMMarsManager *manager = [DYMMarsManager shared];
    if (indexPath.section == 0 && indexPath.row == 1) {
        [self editTime];
    } else if (indexPath.section == 1 && indexPath.row == 0) {
        if (manager.running) return;
        [manager runManualClaimWithCompletion:nil];
        [self.tableView reloadData];
    } else if (indexPath.section == 2 && indexPath.row == 1) {
        UIPasteboard.generalPasteboard.string = [manager diagnosticsText];
        [self toast:@"已复制，粘贴发给开发者即可"];
    } else if (indexPath.section == 2 && indexPath.row == 2) {
        [self.navigationController pushViewController:[DYMMarsLogViewController new] animated:YES];
    }
}

- (void)autoToggled:(UISwitch *)sw {
    [DYMMarsManager shared].autoEnabled = sw.on;
}

- (void)editTime {
    DYMMarsManager *manager = [DYMMarsManager shared];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"领取时间"
                                                                   message:@"每天到点自动领取（抖音需要处于运行状态）"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"小时 (0-23)";
        field.text = [NSString stringWithFormat:@"%ld", (long)manager.hour];
        field.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"分钟 (0-59)";
        field.text = [NSString stringWithFormat:@"%ld", (long)manager.minute];
        field.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSInteger hour = alert.textFields[0].text.integerValue;
        NSInteger minute = alert.textFields[1].text.integerValue;
        if (hour < 0 || hour > 23 || minute < 0 || minute > 59) {
            [self toast:@"时间格式不对（小时 0-23，分钟 0-59）"];
            return;
        }
        manager.hour = hour;
        manager.minute = minute;
        [self.tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)toast:(NSString *)text {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil message:text preferredStyle:UIAlertControllerStyleAlert];
    [self presentViewController:alert animated:YES completion:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [alert dismissViewControllerAnimated:YES completion:nil];
    });
}

@end
