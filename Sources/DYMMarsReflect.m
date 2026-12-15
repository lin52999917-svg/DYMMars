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

// 递归找 conversation short id（限深度、限入口，避免扫爆对象图）。
static long long DYMFindShortId(id obj, NSInteger depth, NSMutableSet *visited) {
    if (!obj || depth > 3) return 0;
    if ([obj isKindOfClass:NSNumber.class]) return [obj longLongValue];
    if ([obj isKindOfClass:NSString.class]) return [obj longLongValue];

    if ([obj isKindOfClass:NSDictionary.class]) {
        NSDictionary *dict = obj;
        for (NSString *k in @[ @"conversationShortID", @"conversation_short_id", @"conversationShortId",
                               @"shortID", @"shortId", @"short_id" ]) {
            long long ll = [DYMMarsReflect longLongFromValue:dict[k]];
            if (ll > 0) return ll;
        }
        return 0;
    }

    if (visited && [visited containsObject:obj]) return 0;
    if (visited) [visited addObject:obj];

    NSArray<NSString *> *directKeys = @[
        @"conversationShortID", @"conversationShortId", @"conversation_short_id",
        @"shortID", @"shortId", @"short_id", @"convShortId", @"sdkConversationShortId", @"sdkShortId"
    ];
    for (NSString *k in directKeys) {
        long long ll = [DYMMarsReflect longLongFromValue:[DYMMarsReflect valueFromObject:obj forKey:k]];
        if (ll > 0) return ll;
    }

    long long found = 0;
    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList([obj class], &count);

    // 1) 直接叫 short* 的 ivar
    for (unsigned int i = 0; i < count; i++) {
        const char *cname = ivar_getName(ivars[i]);
        if (!cname) continue;
        NSString *name = [NSString stringWithUTF8String:cname].lowercaseString;
        if (![name containsString:@"short"]) continue;
        const char *ctype = ivar_getTypeEncoding(ivars[i]);
        if (!ctype) continue;
        if (DYMTypeIsInteger(ctype)) {
            long long ll = DYMIvarInteger(obj, ivars[i]);
            if (ll > 0) { found = ll; break; }
        } else if (ctype[0] == '@') {
            id value = object_getIvar(obj, ivars[i]);
            long long ll = [DYMMarsReflect longLongFromValue:value];
            if (ll > 0) { found = ll; break; }
        }
    }
    if (found > 0) { free(ivars); return found; }

    // 2) 常见嵌套 getter
    if (depth < 3) {
        NSArray<NSString *> *nestedKeys = @[
            @"pbModel", @"model", @"modelProtocol", @"coreInfo", @"core",
            @"settingsInfo", @"settings", @"lastMessage", @"orm", @"raw", @"info", @"conversationInfo", @"ext"
        ];
        for (NSString *k in nestedKeys) {
            id child = [DYMMarsReflect valueFromObject:obj forKey:k];
            long long ll = DYMFindShortId(child, depth + 1, visited);
            if (ll > 0) { free(ivars); return ll; }
        }
    }

    // 3) 名字像 core/model/pb/info/setting/last 的对象 ivar，浅递归一层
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
            long long ll = DYMFindShortId(child, depth + 1, visited);
            if (ll > 0) { free(ivars); return ll; }
        }
    }

    free(ivars);
    return 0;
}

+ (NSDictionary *)conversationInfo:(id)conversation hintIdentifier:(NSString *)hint {
    if (!conversation) return nil;

    NSMutableSet *visited = [NSMutableSet set];
    long long shortId = DYMFindShortId(conversation, 0, visited);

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

    // hasFlame / isFlameFriend：读到了才算
    for (NSString *k in @[ @"hasFlame", @"isFlameFriend" ]) {
        id v = [self valueFromObject:row forKey:k];
        if (v && v != (id)[NSNull null]) {
            if (hasFlame) *hasFlame = [v boolValue];
            break;
        }
    }
    return 0;
}

@end
