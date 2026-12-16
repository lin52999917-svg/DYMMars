#import "DYMMarsReflect.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

// 读 ivar 里的整型（支持常见的整型编码）。失败返回 0。
static long long DYMIvarInteger(id obj, Ivar ivar) {
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type) return 0;
    ptrdiff_t offset = ivar_getOffset(ivar);
    if (offset < 0) return 0;
    uint8_t *base = (uint8_t *)(__bridge void *)obj;
    switch (type[0]) {
        case 'B': return *(bool *)(base + offset) ? 1 : 0;
        case 'c': return *(int8_t *)(base + offset);
        case 'C': return *(uint8_t *)(base + offset);
        case 's': return *(int16_t *)(base + offset);
        case 'S': return *(uint16_t *)(base + offset);
        case 'i': return *(int32_t *)(base + offset);
        case 'I': return *(uint32_t *)(base + offset);
        case 'l': return (long long)*(long *)(base + offset);
        case 'L': return (long long)*(unsigned long *)(base + offset);
        case 'q': return *(long long *)(base + offset);
        case 'Q': return (long long)*(unsigned long long *)(base + offset);
        default: return 0;
    }
}

static BOOL DYMTypeIsInteger(const char *type) {
    if (!type) return NO;
    return strchr("BcCsSiIlLqQ", type[0]) != NULL;
}

@implementation DYMMarsReflect

+ (id)valueFromObject:(id)object forKey:(NSString *)key {
    if (!object || !key.length) return nil;
    if ([object isKindOfClass:NSDictionary.class]) return ((NSDictionary *)object)[key];
    @try {
        SEL sel = NSSelectorFromString(key);
        if (sel && [object respondsToSelector:sel]) {
            NSMethodSignature *sig = [object methodSignatureForSelector:sel];
            if (sig && sig.methodReturnLength > 0) {
                const char *retType = sig.methodReturnType;
                if (retType && retType[0] == '@') {
                    return ((id (*)(id, SEL))objc_msgSend)(object, sel);
                }
            }
        }
        return [object valueForKey:key];
    } @catch (NSException *e) {
        return nil;
    }
}

+ (NSString *)stringFromValue:(id)value {
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return nil;
}

+ (long long)longLongFromValue:(id)value {
    if ([value isKindOfClass:NSNumber.class]) return [value longLongValue];
    if ([value isKindOfClass:NSString.class]) return [value longLongValue];
    return 0;
}

+ (NSArray<NSString *> *)ivarNamesForClass:(Class)cls {
    if (!cls) return @[];
    NSMutableArray *names = [NSMutableArray array];
    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList(cls, &count);
    for (unsigned int i = 0; i < count; i++) {
        const char *name = ivar_getName(ivars[i]);
        if (name) [names addObject:[NSString stringWithUTF8String:name]];
    }
    free(ivars);
    return names;
}

#pragma mark - 短 id 提取（两遍：先 conversation 前缀，再泛化）

// 直接 getter 键，按优先级排：带 conversation 语义的排前面，
// 裸 shortId/shortID 排后面（有些模型里这是「用户短号」，误用会导致服务端 参数不合法）。
static NSArray<NSString *> * DYMPrimaryShortKeys(void) {
    static NSArray<NSString *> *keys;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = @[ @"conversationShortID", @"conversationShortId", @"conversation_short_id",
                  @"convShortId", @"sdkConversationShortId", @"conversationShortIDV2" ];
    });
    return keys;
}

static NSArray<NSString *> * DYMSecondaryShortKeys(void) {
    static NSArray<NSString *> *keys;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = @[ @"shortId", @"shortID", @"short_id", @"sdkShortId" ];
    });
    return keys;
}

static long long DYMReadIvarOrValue(id obj, Ivar ivar) {
    const char *ctype = ivar_getTypeEncoding(ivar);
    if (!ctype) return 0;
    if (DYMTypeIsInteger(ctype)) return DYMIvarInteger(obj, ivar);
    if (ctype[0] == '@') {
        id value = object_getIvar(obj, ivar);
        return [DYMMarsReflect longLongFromValue:value];
    }
    return 0;
}

// 在对象自己的 ivar 里找短 id。requireConversationPrefix 控制是否要求名字同时含 conversation/short。
static long long DYMShortFromIvars(id obj, BOOL requireConversationPrefix, unsigned int *outIvarCount, Ivar **outIvars) {
    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList([obj class], &count);
    long long found = 0;
    for (unsigned int i = 0; i < count; i++) {
        const char *cname = ivar_getName(ivars[i]);
        if (!cname) continue;
        NSString *name = [NSString stringWithUTF8String:cname].lowercaseString;
        if (![name containsString:@"short"]) continue;
        if (requireConversationPrefix && ![name containsString:@"conv"]) continue;
        long long ll = DYMReadIvarOrValue(obj, ivars[i]);
        if (ll > 0) { found = ll; break; }
    }
    if (outIvarCount) *outIvarCount = count;
    if (outIvars) *outIvars = ivars;
    else free(ivars);
    return found;
}

// 递归找 conversation short id（限深度、限入口，避免扫爆对象图）。
static long long DYMFindShortId(id obj, NSInteger depth, NSMutableSet *visited, BOOL requireConversationPrefix) {
    if (!obj || depth > 3) return 0;
    if ([obj isKindOfClass:NSNumber.class]) return [obj longLongValue];
    if ([obj isKindOfClass:NSString.class]) return [obj longLongValue];

    if ([obj isKindOfClass:NSDictionary.class]) {
        NSDictionary *dict = obj;
        NSArray *keys = requireConversationPrefix ? DYMPrimaryShortKeys() : DYMSecondaryShortKeys();
        if (requireConversationPrefix) {
            for (NSString *k in keys) {
                long long ll = [DYMMarsReflect longLongFromValue:dict[k]];
                if (ll > 0) return ll;
            }
        } else {
            for (NSString *k in DYMPrimaryShortKeys()) {
                long long ll = [DYMMarsReflect longLongFromValue:dict[k]];
                if (ll > 0) return ll;
            }
            for (NSString *k in keys) {
                long long ll = [DYMMarsReflect longLongFromValue:dict[k]];
                if (ll > 0) return ll;
            }
        }
        return 0;
    }

    if (visited && [visited containsObject:obj]) return 0;
    if (visited) [visited addObject:obj];

    // 1) 直接 getter
    NSArray<NSString *> *direct = DYMPrimaryShortKeys();
    for (NSString *k in direct) {
        long long ll = [DYMMarsReflect longLongFromValue:[DYMMarsReflect valueFromObject:obj forKey:k]];
        if (ll > 0) return ll;
    }
    if (!requireConversationPrefix) {
        for (NSString *k in DYMSecondaryShortKeys()) {
            long long ll = [DYMMarsReflect longLongFromValue:[DYMMarsReflect valueFromObject:obj forKey:k]];
            if (ll > 0) return ll;
        }
    }

    // 2) ivar（同样分两级）
    long long found = 0;
    unsigned int count = 0;
    Ivar *ivars = NULL;
    found = DYMShortFromIvars(obj, YES, &count, &ivars);
    if (found <= 0 && !requireConversationPrefix) {
        if (ivars) { free(ivars); ivars = NULL; }
        found = DYMShortFromIvars(obj, NO, &count, &ivars);
    }
    if (found > 0) {
        if (ivars) free(ivars);
        return found;
    }

    // 3) 常见嵌套 getter
    if (depth < 3) {
        NSArray<NSString *> *nestedKeys = @[
            @"pbModel", @"model", @"modelProtocol", @"coreInfo", @"core",
            @"settingsInfo", @"settings", @"lastMessage", @"orm", @"raw", @"info", @"conversationInfo", @"ext"
        ];
        for (NSString *k in nestedKeys) {
            id child = [DYMMarsReflect valueFromObject:obj forKey:k];
            long long ll = DYMFindShortId(child, depth + 1, visited, requireConversationPrefix);
            if (ll > 0) { free(ivars); return ll; }
        }
    }

    // 4) 名字像 core/model/pb/info/setting/last 的对象 ivar，浅递归一层
    if (depth < 2) {
        for (unsigned int i = 0; i < count; i++) {
            const char *cname = ivar_getName(ivars[i]);
            if (!cname) continue;
            NSString *name = [NSString stringWithUTF8String:cname].lowercaseString;
            const char *ctype = ivar_getTypeEncoding(ivars[i]);
            if (!ctype || ctype[0] != '@') continue;
            if (!([name containsString:@"core"] || [name containsString:@"model"] ||
                  [name containsString:@"pb"] || [name containsString:@"info"] ||
                  [name containsString:@"setting"] || [name containsString:@"last"])) continue;
            id child = object_getIvar(obj, ivars[i]);
            long long ll = DYMFindShortId(child, depth + 1, visited, requireConversationPrefix);
            if (ll > 0) { free(ivars); return ll; }
        }
    }

    if (ivars) free(ivars);
    return 0;
}

+ (NSDictionary *)conversationInfo:(id)conversation hintIdentifier:(NSString *)hint {
    if (!conversation) return nil;

    // 第一遍只认 conversation 前缀；没有才放宽（并注明来源，方便日志排查）
    NSMutableSet *visited = [NSMutableSet set];
    long long shortId = DYMFindShortId(conversation, 0, visited, YES);
    BOOL relaxed = NO;
    if (shortId <= 0) {
        visited = [NSMutableSet set];
        shortId = DYMFindShortId(conversation, 0, visited, NO);
        relaxed = shortId > 0;
    }

    NSString *cid = [self stringFromValue:[self valueFromObject:conversation forKey:@"identifier"]];
    if (!cid.length) cid = [self stringFromValue:[self valueFromObject:conversation forKey:@"conversationId"]];
    if (!cid.length) cid = hint;
    cid = cid ?: @"";

    NSInteger type = 0;
    id tv = [self valueFromObject:conversation forKey:@"conversationType"];
    if (!tv) tv = [self valueFromObject:conversation forKey:@"type"];
    if (tv) type = [tv integerValue];
    if (type <= 0 && cid.length) {
        NSArray *parts = [cid componentsSeparatedByString:@":"];
        if (parts.count >= 3) type = [parts[1] integerValue];
    }
    if (type <= 0) type = 1;

    return @{
        @"cid": cid,
        @"shortId": shortId > 0 ? @(shortId).stringValue : @"",
        @"type": @(type),
        @"relaxed": @(relaxed),
    };
}

+ (NSString *)uidFromRow:(id)row {
    if (!row) return nil;
    NSArray *keys = @[ @"userID", @"uid", @"userId", @"user_id" ];
    for (NSString *k in keys) {
        NSString *v = [self stringFromValue:[self valueFromObject:row forKey:k]];
        if (v.length) return v;
    }
    id nested = [self valueFromObject:row forKey:@"user"];
    for (NSString *k in keys) {
        NSString *v = [self stringFromValue:[self valueFromObject:nested forKey:k]];
        if (v.length) return v;
    }
    return nil;
}

+ (NSString *)displayNameFromRow:(id)row {
    if (!row) return nil;
    NSArray *sources = @[ row, [self valueFromObject:row forKey:@"user"] ?: (id)[NSNull null] ];
    NSArray *keys = @[ @"alias", @"nickname", @"nickName", @"name", @"displayName", @"remarkName", @"remark" ];
    for (id source in sources) {
        if (!source || source == (id)[NSNull null]) continue;
        for (NSString *k in keys) {
            NSString *v = [self stringFromValue:[self valueFromObject:source forKey:k]];
            v = [v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (v.length) return v;
        }
    }
    return nil;
}

+ (long long)streakDaysFromRow:(id)row found:(BOOL *)found hasFlame:(BOOL *)hasFlame {
    if (found) *found = NO;
    if (hasFlame) *hasFlame = NO;
    if (!row) return 0;

    // 火花布尔字段与天数字段独立读取；不能因先读到 days 就跳过 hasFlame。
    for (NSString *k in @[ @"hasFlame", @"isFlameFriend" ]) {
        id v = [self valueFromObject:row forKey:k];
        if (v && v != (id)[NSNull null]) {
            if (hasFlame) *hasFlame = [v boolValue];
            break;
        }
    }

    id streakInfo = [self valueFromObject:row forKey:@"streakInfo"];
    if (!streakInfo) streakInfo = [self valueFromObject:row forKey:@"flameInfo"];

    NSArray *pairs = @[
        @[ row, @[ @"streakDays", @"flameDays", @"streakCount", @"streak_days", @"flame_days" ] ],
        @[ streakInfo ?: (id)[NSNull null], @[ @"days", @"streakDays", @"streakCount" ] ],
    ];
    for (NSArray *pair in pairs) {
        id source = pair[0];
        if (!source || source == (id)[NSNull null]) continue;
        for (NSString *k in pair[1]) {
            id v = [self valueFromObject:source forKey:k];
            if (v && v != (id)[NSNull null]) {
                if (found) *found = YES;
                return [self longLongFromValue:v];
            }
        }
    }

    return 0;
}

@end
