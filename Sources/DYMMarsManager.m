#import "DYMMarsManager.h"
#import "DYMMarsNetwork.h"
#import "DYMMarsReflect.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <time.h>

NSString * const DYMMarsDidUpdateNotification = @"DYMMarsDidUpdateNotification";

// ===== 端点（与 NukeApp-OSS 的 SparkClaim 一致）=====
static NSString * const kTasksURLBase =
    @"https://api.amemv.com/aweme/v1/im_communication/flame_achieve/get/?conversation_short_id=%@&need_pet_elf=true&scm_version=1.0.0.666&scm_version_v2=1.0.0.666";
static NSString * const kRewardURL =
    @"https://api.amemv.com/aweme/im/growth/pet/task/reward?scm_version=1.0.0.666&scm_version_v2=1.0.0.666";
static const NSInteger kAlreadyClaimed = 996004;

// ===== 偏好键 =====
static NSString * const kAutoKey     = @"DYMMars.autoEnabled";
static NSString * const kHourKey     = @"DYMMars.hour";
static NSString * const kMinuteKey   = @"DYMMars.minute";
static NSString * const kLastDayKey  = @"DYMMars.lastRunDay";
static NSString * const kResultKey   = @"DYMMars.lastResult";
static NSString * const kRunAtKey    = @"DYMMars.lastRunAt";
static NSString * const kConvKey     = @"DYMMars.convCache";
static NSString * const kLogsKey     = @"DYMMars.logs";

static const NSUInteger kMaxTargets = 300;

#pragma mark - 任务解析（纯函数）

static NSArray *DYMMarsTaskListFromResponse(id json) {
    NSDictionary *root = [json isKindOfClass:NSDictionary.class] ? (NSDictionary *)json : nil;
    if (!root) return nil;
    id list = root[@"new_task_list"];
    if ([list isKindOfClass:NSArray.class]) return list;
    NSDictionary *data = [root[@"data"] isKindOfClass:NSDictionary.class] ? root[@"data"] : nil;
    list = data[@"new_task_list"];
    return [list isKindOfClass:NSArray.class] ? list : nil;
}

static NSInteger DYMMarsStatusCode(id json, BOOL allowMissing) {
    NSDictionary *root = [json isKindOfClass:NSDictionary.class] ? (NSDictionary *)json : nil;
    if (!root) return -999;
    id sc = root[@"status_code"];
    NSDictionary *data = [root[@"data"] isKindOfClass:NSDictionary.class] ? root[@"data"] : nil;
    if (!sc || sc == (id)[NSNull null]) sc = data[@"status_code"];
    if (sc && sc != (id)[NSNull null]) {
        NSInteger code = [sc integerValue];
        if (code != 0) return code;
        // status_code=0 仍需确认任务列表数组存在，避免空对象被误判成“无任务”。
        if (allowMissing && DYMMarsTaskListFromResponse(root)) return 0;
        return allowMissing ? -998 : 0;
    }

    // 某些版本把通用状态放在 BaseResp.StatusCode。
    NSDictionary *baseResp = [root[@"BaseResp"] isKindOfClass:NSDictionary.class] ? root[@"BaseResp"] : nil;
    id baseCode = baseResp[@"StatusCode"];
    if (baseCode && baseCode != (id)[NSNull null]) {
        NSInteger code = [baseCode integerValue];
        if (code != 0) return code;
        // BaseResp=0 只表示通用层成功；必须同时拿到任务数组才算任务接口有效。
        if (allowMissing && DYMMarsTaskListFromResponse(root)) return 0;
        return -998; // 通用层成功，但业务任务列表缺失/结构不符
    }

    // 仅任务列表接口允许缺少 status_code，且必须实际存在数组。
    if (allowMissing && DYMMarsTaskListFromResponse(root)) return 0;
    return -999;
}

static void DYMMarsCollectTasks(NSArray *nodes, NSMutableArray *out, NSMutableSet *seen, int depth) {
    if (depth > 32 || out.count > 200) return;
    for (id element in nodes) {
        if (![element isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *node = (NSDictionary *)element;
        NSInteger taskStatus = [node[@"task_status"] integerValue];
        NSDictionary *reward = [node[@"reward"] isKindOfClass:NSDictionary.class] ? node[@"reward"] : nil;
        NSString *rewardType = [reward[@"reward_type"] isKindOfClass:NSString.class] ? reward[@"reward_type"] : @"";
        NSDictionary *button = [node[@"button_config"] isKindOfClass:NSDictionary.class] ? node[@"button_config"] : nil;
        NSDictionary *interaction = [button[@"interaction"] isKindOfClass:NSDictionary.class] ? button[@"interaction"] : nil;
        NSString *token = [node[@"token"] isKindOfClass:NSString.class] ? node[@"token"] : nil;
        id taskId = node[@"task_id"];
        BOOL validId = [taskId isKindOfClass:NSNumber.class] || [taskId isKindOfClass:NSString.class];

        if (taskStatus == 2 && [rewardType isEqualToString:@"spark"] &&
            [interaction[@"type"] integerValue] == 4 && token.length && validId) {
            id unique = node[@"unique_task_id"];
            NSString *key = nil;
            if ([unique isKindOfClass:NSString.class] && [(NSString *)unique length]) key = (NSString *)unique;
            else if ([unique isKindOfClass:NSNumber.class] && [unique longLongValue] != 0) key = [(NSNumber *)unique stringValue];
            if (!key) key = [taskId description];
            if (![seen containsObject:key]) {
                [seen addObject:key];
                [out addObject:@{ @"taskId": taskId, @"token": token, @"key": key }];
            }
            continue; // 官方处理方式是整棵子树一起完成
        }
        if ([node[@"sub_tasks"] isKindOfClass:NSArray.class]) {
            DYMMarsCollectTasks(node[@"sub_tasks"], out, seen, depth + 1);
        }
    }
}

static NSArray * DYMMarsCandidatesFromTasks(id json) {
    NSArray *list = DYMMarsTaskListFromResponse(json);
    if (!list) return @[];
    NSMutableArray *out = [NSMutableArray array];
    DYMMarsCollectTasks(list, out, [NSMutableSet set], 0);
    return out;
}

// 仅记录任务接口响应的结构，不记录任何字段值、账号标识或凭据；每轮最多记录前两次。
static NSUInteger sDYMMarsTaskShapeLogCount = 0;
static void DYMMarsLogTaskResponseShape(id json) {
    @synchronized ([DYMMarsManager class]) {
        if (sDYMMarsTaskShapeLogCount >= 2) return;
        sDYMMarsTaskShapeLogCount++;
    }
    if (!json) {
        DYMLogMessage(@"任务接口诊断：响应对象为空");
        return;
    }
    DYMLogMessage(@"任务接口诊断：响应类型=%@", NSStringFromClass([json class]));
    if (![json isKindOfClass:NSDictionary.class]) {
        if ([json isKindOfClass:NSArray.class]) DYMLogMessage(@"任务接口诊断：顶层数组数量=%lu", (unsigned long)[(NSArray *)json count]);
        return;
    }
    NSDictionary *root = (NSDictionary *)json;
    NSArray *keys = [[root allKeys] sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
        return [[a description] compare:[b description]];
    }];
    DYMLogMessage(@"任务接口诊断：顶层字段=%@", [keys componentsJoinedByString:@","]);
    for (NSString *key in @[@"data", @"result", @"response", @"body", @"BaseResp"]) {
        id value = root[key];
        if (!value || value == (id)[NSNull null]) continue;
        if ([value isKindOfClass:NSDictionary.class]) {
            NSArray *nestedKeys = [[(NSDictionary *)value allKeys] sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
                return [[a description] compare:[b description]];
            }];
            DYMLogMessage(@"任务接口诊断：%@ 类型=字典，字段=%@", key, [nestedKeys componentsJoinedByString:@","]);
        } else if ([value isKindOfClass:NSArray.class]) {
            DYMLogMessage(@"任务接口诊断：%@ 类型=数组，数量=%lu", key, (unsigned long)[(NSArray *)value count]);
        } else {
            DYMLogMessage(@"任务接口诊断：%@ 类型=%@", key, NSStringFromClass([value class]));
        }
    }
}

#pragma mark - Manager

@interface DYMMarsManager () {
    BOOL _autoEnabled;
    NSInteger _hour;
    NSInteger _minute;
    BOOL _running;
    BOOL _started;
    BOOL _cacheDirty;
    NSMutableArray<NSString *> *_logs;
    NSMutableDictionary<NSString *, NSDictionary *> *_conversationCache;
    id _conversationManager;
    id _conversationRoot;
    NSTimer *_timer;
    NSString *_lastRunDay;
    NSString *_lastResult;
    NSString *_lastRunAtText;
    NSDate *_lastAutoAttempt;
    NSString *_runAccount;   // 本轮领取开始时锁定的账号，运行中切号会中止
}
@end

@implementation DYMMarsManager

+ (instancetype)shared {
    static DYMMarsManager *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[DYMMarsManager alloc] init]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        _autoEnabled = [d objectForKey:kAutoKey] ? [d boolForKey:kAutoKey] : YES;
        _hour = [d objectForKey:kHourKey] ? [d integerForKey:kHourKey] : 21;
        _minute = [d objectForKey:kMinuteKey] ? [d integerForKey:kMinuteKey] : 0;
        _logs = [[d arrayForKey:kLogsKey] mutableCopy] ?: [NSMutableArray array];
        NSDictionary *cache = [d dictionaryForKey:kConvKey];
        _conversationCache = [cache mutableCopy] ?: [NSMutableDictionary dictionary];
        _lastRunDay = [d stringForKey:kLastDayKey] ?: @"";
        _lastResult = [d stringForKey:kResultKey] ?: @"还没有运行过";
        _lastRunAtText = [d stringForKey:kRunAtKey] ?: @"—";
    }
    return self;
}

#pragma mark - 属性

- (BOOL)autoEnabled { return _autoEnabled; }
- (void)setAutoEnabled:(BOOL)v {
    _autoEnabled = v;
    [[NSUserDefaults standardUserDefaults] setBool:v forKey:kAutoKey];
    DYMLogMessage(@"自动领取：%@", v ? @"开" : @"关");
    [self refreshStateAndNotify];
}
- (NSInteger)hour { return _hour; }
- (void)setHour:(NSInteger)v {
    _hour = MIN(23, MAX(0, v));
    [[NSUserDefaults standardUserDefaults] setInteger:_hour forKey:kHourKey];
    [self refreshStateAndNotify];
}
- (NSInteger)minute { return _minute; }
- (void)setMinute:(NSInteger)v {
    _minute = MIN(59, MAX(0, v));
    [[NSUserDefaults standardUserDefaults] setInteger:_minute forKey:kMinuteKey];
    [self refreshStateAndNotify];
}
- (BOOL)running { return _running; }
- (NSString *)lastResult { return _lastResult ?: @""; }
- (NSString *)lastRunAtText { return _lastRunAtText ?: @"—"; }
- (NSArray<NSString *> *)logs {
    @synchronized (self) { return [_logs copy]; }
}
- (NSUInteger)cachedConversationCount {
    @synchronized (self) { return _conversationCache.count; }
}
- (NSString *)backendDescription { return [DYMMarsNetwork backendDescription]; }

#pragma mark - 日志

void DYMLogMessage(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[DYMMars] %@", message);
    [[DYMMarsManager shared] appendLog:message];
}

- (void)appendLog:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSDateFormatter *f = [NSDateFormatter new];
        f.dateFormat = @"HH:mm:ss";
        NSString *line = [NSString stringWithFormat:@"%@ %@", [f stringFromDate:[NSDate date]], message];
        [_logs addObject:line];
        while (_logs.count > 150) [_logs removeObjectAtIndex:0];
        [[NSUserDefaults standardUserDefaults] setObject:[_logs copy] forKey:kLogsKey];
    });
}

- (void)refreshStateAndNotify {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:DYMMarsDidUpdateNotification object:self];
    });
}

#pragma mark - 启动

- (void)start {
    if (_started) return;
    _started = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(applicationDidBecomeActive)
                                                     name:UIApplicationDidBecomeActiveNotification
                                                   object:nil];
        _timer = [NSTimer scheduledTimerWithTimeInterval:30
                                                 repeats:YES
                                                   block:^(NSTimer *timer) { [self checkAutoClaimIfDue]; }];
        NSString *appVersion = [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"?";
        DYMLogMessage(@"抖音版本 %@", appVersion);
        DYMLogMessage(@"网络后端：%@", [DYMMarsNetwork backendDescription]);
        DYMLogMessage(@"JSON 序列化器：%@", [DYMMarsNetwork jsonSerializerName]);
        Class convClass = NSClassFromString(@"TIMXOConversation");
        if (convClass) {
            NSString *ivars = [[DYMMarsReflect ivarNamesForClass:convClass] componentsJoinedByString:@","];
            if (ivars.length > 400) ivars = [ivars substringToIndex:400];
            DYMLogMessage(@"TIMXOConversation ivars: %@", ivars);
        }
        DYMLogMessage(@"已启动");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self checkAutoClaimIfDue]; });
    });
}

- (void)applicationDidBecomeActive { [self checkAutoClaimIfDue]; }

- (void)checkAutoClaimIfDue {
    if (!_autoEnabled || _running) return;
    NSDate *now = [NSDate date];
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDateComponents *comp = [cal components:(NSCalendarUnitHour | NSCalendarUnitMinute) fromDate:now];
    if (comp.hour * 60 + comp.minute < _hour * 60 + _minute) return;

    NSString *today = [self dayKey:now];
    if ([today isEqualToString:_lastRunDay]) return;
    if (_lastAutoAttempt && [now timeIntervalSinceDate:_lastAutoAttempt] < 600) return;

    DYMLogMessage(@"到点，开始每日自动领取（%02ld:%02ld）", (long)_hour, (long)_minute);
    [self runClaimWithManual:NO completion:nil];
}

- (NSString *)dayKey:(NSDate *)date {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"yyyy-MM-dd";
    return [f stringFromDate:date];
}

#pragma mark - Hook 注册

- (void)registerConversationManager:(id)manager root:(id)root {
    if (!manager) return;
    _conversationManager = manager;
    if (root) _conversationRoot = root;
    DYMLogMessage(@"会话管理器就绪：%@", NSStringFromClass([manager class]));
}

- (void)registerConversation:(id)conversation root:(id)root identifier:(id)identifier {
    if (!conversation) return;
    if (root && !_conversationRoot) _conversationRoot = root;
    NSString *hint = [identifier isKindOfClass:NSString.class] ? (NSString *)identifier : nil;
    NSDictionary *info = [DYMMarsReflect conversationInfo:conversation hintIdentifier:hint];
    [self rememberConversationInfo:info];
}

- (void)registerConversationBatch:(id)batch {
    if ([batch isKindOfClass:NSArray.class]) {
        for (id item in (NSArray *)batch) [self registerConversation:item root:nil identifier:nil];
    } else if ([batch isKindOfClass:NSDictionary.class]) {
        for (id item in ((NSDictionary *)batch).allValues) {
            if ([item isKindOfClass:NSArray.class]) [self registerConversationBatch:item];
            else [self registerConversation:item root:nil identifier:nil];
        }
    } else if (batch) {
        [self registerConversation:batch root:nil identifier:nil];
    }
}

- (void)rememberConversationInfo:(NSDictionary *)info {
    if (!info) return;
    NSString *cid = [info[@"cid"] description];
    NSString *shortId = [info[@"shortId"] description];
    if (!cid.length || !shortId.length || shortId.longLongValue <= 0) return;
    @synchronized (self) {
        NSDictionary *old = _conversationCache[cid];
        if (old && [old[@"shortId"] isEqualToString:shortId]) return;
        if ([info[@"relaxed"] boolValue]) {
            DYMLogMessage(@"短号用放宽匹配命中（%@），如领取报错优先怀疑它", cid);
        }
        NSMutableDictionary *entry = [info mutableCopy];
        if (![entry[@"uid"] length]) {
            NSString *uid = [self peerUIDFromConversationID:cid];
            if (uid.length) entry[@"uid"] = uid;
        }
        entry[@"updatedAt"] = @(time(NULL));
        _conversationCache[cid] = entry;
        _cacheDirty = YES;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [self saveConversationCacheIfDirty]; });
}

- (NSString *)peerUIDFromConversationID:(NSString *)cid {
    NSArray *parts = [cid componentsSeparatedByString:@":"];
    if (parts.count < 4) return @"";
    NSString *account = [self currentAccountID];
    NSString *candidate = parts[3];
    if (account.length && [parts[2] isEqualToString:account]) candidate = parts[3];
    else if (account.length && [parts[3] isEqualToString:account]) candidate = parts[2];
    else candidate = parts[3] ?: parts[2];
    return candidate;
}

- (void)saveConversationCacheIfDirty {
    @synchronized (self) {
        if (!_cacheDirty) return;
        _cacheDirty = NO;
        NSDictionary *snapshot = [_conversationCache copy];
        if (snapshot.count > 1000) {
            NSArray *keys = [snapshot.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
                NSNumber *ta = snapshot[a][@"updatedAt"], *tb = snapshot[b][@"updatedAt"];
                return [tb compare:ta]; // 新的在前
            }];
            NSMutableDictionary *trimmed = [NSMutableDictionary dictionary];
            for (NSString *k in [keys subarrayWithRange:NSMakeRange(0, 1000)]) trimmed[k] = snapshot[k];
            snapshot = trimmed;
        }
        [[NSUserDefaults standardUserDefaults] setObject:snapshot forKey:kConvKey];
    }
}

#pragma mark - 联系人库 / 账户

- (id)contactDatabase {
    Class centerClass = NSClassFromString(@"HTSServiceCenter");
    Class dbClass = NSClassFromString(@"AWEIMUserDBManager");
    if (centerClass && dbClass && [centerClass respondsToSelector:@selector(defaultCenter)]) {
        @try {
            id center = ((id (*)(id, SEL))objc_msgSend)(centerClass, @selector(defaultCenter));
            if ([center respondsToSelector:@selector(getService:)]) {
                id db = ((id (*)(id, SEL, id))objc_msgSend)(center, @selector(getService:), dbClass);
                if (db) return db;
            }
        } @catch (NSException *e) {}
    }
    Class contactClass = NSClassFromString(@"AWEIMContactDataManager");
    if (contactClass && [contactClass respondsToSelector:@selector(sharedInstance)]) {
        @try {
            id contacts = ((id (*)(id, SEL))objc_msgSend)(contactClass, @selector(sharedInstance));
            id userManager = [DYMMarsReflect valueFromObject:contacts forKey:@"userManager"];
            if (userManager) return userManager;
        } @catch (NSException *e) {}
    }
    return nil;
}

- (NSString *)currentAccountID {
    id db = [self contactDatabase];
    if (db && [db respondsToSelector:@selector(currentDataBaseUid)]) {
        @try {
            id uid = ((id (*)(id, SEL))objc_msgSend)(db, @selector(currentDataBaseUid));
            NSString *s = [DYMMarsReflect stringFromValue:uid];
            if (s.length) return s;
        } @catch (NSException *e) {}
    }
    id config = [DYMMarsReflect valueFromObject:_conversationRoot forKey:@"config"];
    NSString *s = [DYMMarsReflect stringFromValue:[DYMMarsReflect valueFromObject:config forKey:@"uid"]];
    return s ?: @"";
}

- (id)fetchFriendRows:(id)db {
    if ([db respondsToSelector:@selector(fetchFriendUsersWithLimits:readScene:)]) {
        @try {
            return ((id (*)(id, SEL, long long, long long))objc_msgSend)(db, @selector(fetchFriendUsersWithLimits:readScene:), 5000LL, 0LL);
        } @catch (NSException *e) {}
    }
    if ([db respondsToSelector:@selector(localContactListWithReadScene:)]) {
        @try {
            return ((id (*)(id, SEL, long long))objc_msgSend)(db, @selector(localContactListWithReadScene:), 0LL);
        } @catch (NSException *e) {}
    }
    return nil;
}

- (NSString *)conversationIDForPeer:(long long)uid {
    id manager = _conversationManager;
    if (!manager || ![manager respondsToSelector:@selector(conversationIDFor1to1ChatWithOtherUserID:inbox:)]) return nil;
    @try {
        id cid = ((id (*)(id, SEL, long long, long long))objc_msgSend)(manager, @selector(conversationIDFor1to1ChatWithOtherUserID:inbox:), uid, 0LL);
        return [cid isKindOfClass:NSString.class] ? (NSString *)cid : nil;
    } @catch (NSException *e) { return nil; }
}

- (NSString *)shortIDForConversationID:(NSString *)cid {
    Class cls = NSClassFromString(@"TIMXOConversation");
    id root = _conversationRoot;
    if (cls && root) {
        for (NSString *selName in @[ @"cachedInstanceWithRootObject:identifier:", @"instanceWithRootObject:identifier:" ]) {
            SEL sel = NSSelectorFromString(selName);
            if (![cls respondsToSelector:sel]) continue;
            @try {
                id conv = ((id (*)(id, SEL, id, id))objc_msgSend)(cls, sel, root, cid);
                if (conv) {
                    NSDictionary *info = [DYMMarsReflect conversationInfo:conv hintIdentifier:cid];
                    [self rememberConversationInfo:info];
                    NSString *sid = [info[@"shortId"] description];
                    if (sid.length) return sid;
                }
            } @catch (NSException *e) {}
        }
    }
    @synchronized (self) {
        NSDictionary *info = _conversationCache[cid];
        NSString *sid = [info[@"shortId"] description];
        if (sid.length && sid.longLongValue > 0) return sid;
    }
    return nil;
}

#pragma mark - 目标收集

- (void)collectTargetsWithCompletion:(void (^)(NSArray<NSDictionary *> *targets, NSString *error))completion {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *account = [self currentAccountID];
        NSMutableDictionary<NSString *, NSMutableDictionary *> *byCID = [NSMutableDictionary dictionary];

        // 先放钩子缓存的单聊会话（type == 1 且有 shortId）
        @synchronized (self) {
            for (NSString *cid in _conversationCache) {
                NSDictionary *info = _conversationCache[cid];
                if ([info[@"type"] integerValue] != 1) continue;
                NSString *shortId = [info[@"shortId"] description];
                if (!shortId.length || shortId.longLongValue <= 0) continue;
                NSMutableDictionary *target = [@{ @"cid": cid, @"shortId": shortId, @"type": @1,
                                                  @"uid": [info[@"uid"] description] ?: @"",
                                                  @"days": @0 } mutableCopy];
                byCID[cid] = target;
            }
        }

        // 好友库（先统一判断字段是否存在，再决定是否过滤，避免遍历顺序影响结果）
        BOOL hasAnyStreakField = NO;
        NSMutableArray<NSDictionary *> *friendRows = [NSMutableArray array];
        id db = [self contactDatabase];
        @try {
            id result = [self fetchFriendRows:db];
            if ([result isKindOfClass:NSArray.class]) [friendRows addObjectsFromArray:(NSArray *)result];
            else if ([result isKindOfClass:NSDictionary.class]) {
                id data = ((NSDictionary *)result)[@"friends"] ?: ((NSDictionary *)result)[@"users"] ?: ((NSDictionary *)result)[@"data"];
                if ([data isKindOfClass:NSArray.class]) [friendRows addObjectsFromArray:(NSArray *)data];
            }
        } @catch (NSException *e) {
            DYMLogMessage(@"读取好友列表失败：%@", e.reason);
        }

        NSUInteger friendLimit = MIN(friendRows.count, (NSUInteger)1500);
        for (NSUInteger i = 0; i < friendLimit; i++) {
            BOOL found = NO, hasFlame = NO;
            [DYMMarsReflect streakDaysFromRow:friendRows[i] found:&found hasFlame:&hasFlame];
            if (found) { hasAnyStreakField = YES; break; }
        }

        for (NSUInteger i = 0; i < friendLimit; i++) {
            id row = friendRows[i];
            NSString *uid = [DYMMarsReflect uidFromRow:row];
            if (!uid.length || uid.longLongValue <= 0 || [uid isEqualToString:account]) continue;
            BOOL found = NO, hasFlame = NO;
            long long days = [DYMMarsReflect streakDaysFromRow:row found:&found hasFlame:&hasFlame];
            if (hasAnyStreakField && found && days <= 0 && !hasFlame) continue;

            NSString *cid = [self conversationIDForPeer:uid.longLongValue];
            if (!cid.length) {
                @synchronized (self) {
                    for (NSString *k in _conversationCache) {
                        NSDictionary *info = _conversationCache[k];
                        if ([info[@"type"] integerValue] == 1 && [[info[@"uid"] description] isEqualToString:uid]) { cid = k; break; }
                    }
                }
            }
            if (!cid.length) continue;
            NSString *shortId = [self shortIDForConversationID:cid];
            if (!shortId.length) continue;

            NSMutableDictionary *target = byCID[cid];
            if (!target) {
                target = [@{ @"cid": cid, @"shortId": shortId, @"type": @1, @"uid": uid, @"days": @0 } mutableCopy];
                byCID[cid] = target;
            }
            target[@"uid"] = uid;
            target[@"days"] = @(days);
        }

        NSMutableArray<NSDictionary *> *targets = [byCID.allValues mutableCopy];
        [targets sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            long long da = [a[@"days"] longLongValue], dbv = [b[@"days"] longLongValue];
            if (da != dbv) return da > dbv ? NSOrderedAscending : NSOrderedDescending;
            return NSOrderedSame;
        }];
        if (targets.count > kMaxTargets) targets = [[targets subarrayWithRange:NSMakeRange(0, kMaxTargets)] mutableCopy];

        if (!targets.count) {
            NSString *message = _conversationManager
                ? @"没有找到可领取的会话（请确认已登录，并打开一次抖音「消息」页）"
                : @"消息服务尚未就绪，请打开一次抖音「消息」页后重试";
            completion(@[], message);
            return;
        }
        DYMLogMessage(@"本轮共 %lu 个目标会话", (unsigned long)targets.count);
        completion(targets, nil);
    });
}

#pragma mark - 领取主流程

- (void)runManualClaimWithCompletion:(void (^)(NSString *))completion {
    [self runClaimWithManual:YES completion:completion];
}

- (void)runClaimWithManual:(BOOL)manual completion:(void (^)(NSString *))completion {
    if (_running) {
        if (completion) completion(_lastResult ?: @"正在运行中");
        return;
    }
    NSString *account = [self currentAccountID];
    if (!account.length) {
        NSString *result = @"无法确认当前账号，已取消本轮领取";
        [self recordResult:result manual:manual answered:NO];
        [self refreshStateAndNotify];
        if (completion) completion(result);
        return;
    }
    _running = YES;
    _runAccount = account;
    [self refreshStateAndNotify];
    DYMLogMessage(@"%@领取开始", manual ? @"手动" : @"自动");
    [self collectTargetsWithCompletion:^(NSArray<NSDictionary *> *targets, NSString *error) {
        if (error) {
            _running = NO;
            _runAccount = nil;
            NSString *result = [NSString stringWithFormat:@"%@：%@", manual ? @"手动" : @"自动", error];
            [self recordResult:result manual:manual answered:NO];
            [self refreshStateAndNotify];
            if (completion) completion(result);
            return;
        }
        NSMutableDictionary *stats = [self newStats];
        [self processTargets:targets index:0 stats:stats manual:manual completion:completion];
    }];
}

// 运行中切号保护：账号变了就中止本轮（防止把别的账号的会话/奖励搅在一起）。
- (BOOL)accountChangedDuringRun {
    // 无法读取当前账号也必须中止；不能把“未知”当作“未切号”。
    if (!_runAccount.length) return YES;
    NSString *now = [self currentAccountID];
    return !now.length || ![now isEqualToString:_runAccount];
}

- (NSMutableDictionary *)newStats {
    return [@{ @"scanned": @0, @"answered": @0, @"claimed": @0, @"already": @0,
               @"failed": @0, @"unavailable": @0, @"noTasks": @0 } mutableCopy];
}

- (void)bumpStat:(NSMutableDictionary *)stats key:(NSString *)key {
    stats[key] = @([stats[key] integerValue] + 1);
}

- (void)processTargets:(NSArray<NSDictionary *> *)targets
                 index:(NSUInteger)index
                 stats:(NSMutableDictionary *)stats
                manual:(BOOL)manual
            completion:(void (^)(NSString *))completion {
    if ([self accountChangedDuringRun]) {
        NSString *result = @"已中止：运行期间账号切换了";
        _running = NO;
        _runAccount = nil;
        [self recordResult:result manual:manual answered:NO];
        [self refreshStateAndNotify];
        if (completion) completion(result);
        return;
    }
    if (index >= targets.count) {
        NSString *result = [self summaryFromStats:stats];
        _running = NO;
        _runAccount = nil;
        BOOL fullyScanned = [stats[@"scanned"] integerValue] > 0 &&
                            [stats[@"failed"] integerValue] == 0 &&
                            [stats[@"unavailable"] integerValue] == 0;
        [self recordResult:result manual:manual answered:fullyScanned];
        [self refreshStateAndNotify];
        if (completion) completion(result);
        return;
    }
    [self fetchAndClaimForTarget:targets[index]
                     targetIndex:index
                         targets:targets
                           stats:stats
                          manual:manual
                      completion:completion];
}

- (void)fetchAndClaimForTarget:(NSDictionary *)target
                   targetIndex:(NSUInteger)index
                       targets:(NSArray<NSDictionary *> *)targets
                         stats:(NSMutableDictionary *)stats
                        manual:(BOOL)manual
                    completion:(void (^)(NSString *))completion {
    NSString *shortId = [target[@"shortId"] description];
    NSString *url = [NSString stringWithFormat:kTasksURLBase, shortId];
    [DYMMarsNetwork requestJSONWithURL:url method:@"GET" params:nil timeout:15
                            completion:^(NSError *error, id json) {
        dispatch_async(dispatch_get_main_queue(), ^{
            void (^next)(void) = ^{
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    [self processTargets:targets index:index + 1 stats:stats manual:manual completion:completion];
                });
            };
            if (error) {
                [self bumpStat:stats key:@"unavailable"];
                DYMLogMessage(@"任务列表读取失败：%@", error.localizedDescription);
                next();
                return;
            }
            DYMMarsLogTaskResponseShape(json);
            NSInteger status = DYMMarsStatusCode(json, YES);
            if (status != 0) {
                [self bumpStat:stats key:@"unavailable"];
                if (status == -998) {
                    DYMLogMessage(@"任务列表响应结构异常（BaseResp.StatusCode=0，但缺少 new_task_list 数组；shortId=%@），本会话暂不判定为无任务",
                                  [target[@"shortId"] description]);
                } else {
                    DYMLogMessage(@"任务列表被拒绝/无法识别（shortId=%@ status=%ld）body=%@",
                                  [target[@"shortId"] description], (long)status, [self shortJSON:json]);
                }
                next();
                return;
            }
            [self bumpStat:stats key:@"answered"];
            [self bumpStat:stats key:@"scanned"];
            NSArray *candidates = DYMMarsCandidatesFromTasks(json);
            if (!candidates.count) {
                [self bumpStat:stats key:@"noTasks"];
                next();
                return;
            }
            [self claimLoopForTarget:target
                          candidates:candidates
                             attempt:0
                              stats:stats
                             targets:targets
                               index:index
                              manual:manual
                          completion:completion];
        });
    }];
}

- (void)claimLoopForTarget:(NSDictionary *)target
                candidates:(NSArray *)candidates
                   attempt:(NSUInteger)attempt
                    stats:(NSMutableDictionary *)stats
                   targets:(NSArray<NSDictionary *> *)targets
                     index:(NSUInteger)index
                    manual:(BOOL)manual
                completion:(void (^)(NSString *))completion {
    if ([self accountChangedDuringRun]) {
        NSString *result = @"已中止：运行期间账号切换或当前账号暂不可用";
        _running = NO;
        _runAccount = nil;
        [self recordResult:result manual:manual answered:NO];
        [self refreshStateAndNotify];
        if (completion) completion(result);
        return;
    }
    void (^next)(void) = ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self processTargets:targets index:index + 1 stats:stats manual:manual completion:completion];
        });
    };
    if (attempt >= 5 || !candidates.count) { next(); return; }

    NSDictionary *candidate = candidates[0];
    NSDictionary *body = @{
        @"token": candidate[@"token"],
        @"task_id": candidate[@"taskId"],
        @"enter_from": @"pet",
        @"conversation_info": @{
            @"conversation_type": target[@"type"] ?: @1,
            @"conversation_id": target[@"cid"],
            @"conversation_short_id": target[@"shortId"],
        },
    };
    [DYMMarsNetwork requestJSONWithURL:kRewardURL method:@"POST" params:body timeout:15
                            completion:^(NSError *error, id json) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error) {
                [self bumpStat:stats key:@"failed"];
                DYMLogMessage(@"领取请求失败：%@", error.localizedDescription);
                next();
                return;
            }
            NSInteger status = DYMMarsStatusCode(json, NO);
            if (status == 0) {
                [self bumpStat:stats key:@"claimed"];
                DYMLogMessage(@"领取成功（好友会话）");
            } else if (status == kAlreadyClaimed) {
                [self bumpStat:stats key:@"already"];
                DYMLogMessage(@"该奖励已领过");
            } else {
                [self bumpStat:stats key:@"failed"];
                DYMLogMessage(@"领取被拒绝（shortId=%@ status=%ld）body=%@",
                              [target[@"shortId"] description], (long)status, [self shortJSON:json]);
                next();
                return;
            }
            // 重新读一次任务列表，看还有没有可领的
            NSString *shortId = [target[@"shortId"] description];
            NSString *url = [NSString stringWithFormat:kTasksURLBase, shortId];
            [DYMMarsNetwork requestJSONWithURL:url method:@"GET" params:nil timeout:15
                                    completion:^(NSError *err2, id json2) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    NSArray *remaining = @[];
                    if (!err2 && DYMMarsStatusCode(json2, YES) == 0) {
                        remaining = DYMMarsCandidatesFromTasks(json2);
                    } else {
                        [self bumpStat:stats key:@"unavailable"];
                        DYMLogMessage(@"领取后重新读取任务列表失败：%@", err2.localizedDescription ?: @"接口状态异常");
                    }
                    [self claimLoopForTarget:target
                                  candidates:remaining
                                     attempt:attempt + 1
                                      stats:stats
                                     targets:targets
                                       index:index
                                      manual:manual
                                  completion:completion];
                });
            }];
        });
    }];
}

- (NSString *)summaryFromStats:(NSMutableDictionary *)stats {
    return [NSString stringWithFormat:@"完成。成功领取 %@ 个火星 · 已领过 %@ · 无任务 %@ · 失败 %@ · 未读到 %@（扫描 %@ 个会话）",
            stats[@"claimed"], stats[@"already"], stats[@"noTasks"], stats[@"failed"],
            stats[@"unavailable"], stats[@"scanned"]];
}

- (NSString *)shortJSON:(id)json {
    NSString *s = nil;
    if ([json isKindOfClass:NSData.class]) {
        s = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    } else if ([json isKindOfClass:NSString.class]) {
        s = json;
    } else if (json) {
        @try {
            NSData *d = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
            if (d) s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        } @catch (NSException *e) {}
    }
    if (!s.length) s = [json description] ?: @"";
    if (s.length > 400) s = [s substringToIndex:400];
    return s;
}

- (void)recordResult:(NSString *)result manual:(BOOL)manual answered:(BOOL)answered {
    NSDate *now = [NSDate date];
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"MM-dd HH:mm";
    _lastResult = result;
    _lastRunAtText = [f stringFromDate:now];
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setObject:result forKey:kResultKey];
    [d setObject:_lastRunAtText forKey:kRunAtKey];
    if (!manual && answered) {
        NSString *today = [self dayKey:now];
        _lastRunDay = today;
        [d setObject:today forKey:kLastDayKey];
    }
    if (!manual) _lastAutoAttempt = now;
    DYMLogMessage(@"结果：%@", result);
}

#pragma mark - 诊断

- (void)clearLogs {
    @synchronized (self) {
        [_logs removeAllObjects];
        [[NSUserDefaults standardUserDefaults] setObject:@[] forKey:kLogsKey];
    }
    [self refreshStateAndNotify];
}

- (NSString *)diagnosticsText {
    NSMutableString *s = [NSMutableString string];
    NSString *appVersion = [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"?";
    [s appendFormat:@"插件版本：%@\n", @"1.0.2"];
    [s appendFormat:@"抖音版本：%@\n", appVersion];
    [s appendFormat:@"网络后端：%@\n", [DYMMarsNetwork backendDescription]];
    [s appendFormat:@"JSON 序列化器：%@\n", [DYMMarsNetwork jsonSerializerName]];
    [s appendFormat:@"自动领取：%@\n", _autoEnabled ? @"开" : @"关"];
    [s appendFormat:@"领取时间：%02ld:%02ld\n", (long)_hour, (long)_minute];
    [s appendFormat:@"已记录会话：%lu 个\n", (unsigned long)[self cachedConversationCount]];
    [s appendFormat:@"当前账号：%@\n", [self currentAccountID]];
    [s appendFormat:@"会话管理器：%@\n", _conversationManager ? NSStringFromClass([_conversationManager class]) : @"(未就绪)"];
    Class convClass = NSClassFromString(@"TIMXOConversation");
    if (convClass) {
        NSString *ivars = [[DYMMarsReflect ivarNamesForClass:convClass] componentsJoinedByString:@","];
        [s appendFormat:@"TIMXOConversation ivars:\n%@\n", ivars];
    } else {
        [s appendString:@"TIMXOConversation ivars:\n(类不存在)\n"];
    }
    [s appendFormat:@"上次结果（%@）：%@\n", _lastRunAtText ?: @"—", _lastResult ?: @"—"];
    [s appendString:@"\n----- 运行日志 -----\n"];
    @synchronized (self) {
        [s appendString:[_logs componentsJoinedByString:@"\n"]];
    }
    return s;
}

@end
