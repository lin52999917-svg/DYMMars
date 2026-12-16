#import "DYMMarsNetwork.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

#pragma mark - 小工具

static NSError * DYMMarsError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"DYMMarsNetwork"
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: message ?: @"unknown" }];
}

// 响应体可能是 NSData / NSString / NSDictionary，统一成 JSON 对象
static id DYMMarsNormalizeJSON(id object) {
    if ([object isKindOfClass:NSDictionary.class] || [object isKindOfClass:NSArray.class]) return object;
    if ([object isKindOfClass:NSData.class]) {
        @try { return [NSJSONSerialization JSONObjectWithData:object options:0 error:nil]; }
        @catch (NSException *e) { return nil; }
    }
    if ([object isKindOfClass:NSString.class]) {
        NSData *data = [object dataUsingEncoding:NSUTF8StringEncoding];
        if (data) {
            @try { return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]; }
            @catch (NSException *e) { return nil; }
        }
    }
    return nil;
}

// 跳过类型编码里的修饰符
static const char * DYMMarsCoreType(const char *type) {
    if (!type) return type;
    while (*type == 'r' || *type == 'n' || *type == 'N' || *type == 'o' ||
           *type == 'O' || *type == 'R' || *type == 'V' || *type == '^' || *type == '?') {
        type++;
    }
    return type;
}

static void DYMMarsSetObjectArg(NSInvocation *inv, NSUInteger index, id value) {
    if (index >= inv.methodSignature.numberOfArguments) return;
    const char *t = DYMMarsCoreType([inv.methodSignature getArgumentTypeAtIndex:index]);
    if (!t) return;
    if (t[0] == '@') {
        id v = value;
        [inv setArgument:&v atIndex:index];
    } else if (t[0] == '#') {
        Class c = value;
        [inv setArgument:&c atIndex:index];
    }
}

static void DYMMarsSetScalarArg(NSInvocation *inv, NSUInteger index, NSInteger value) {
    if (index >= inv.methodSignature.numberOfArguments) return;
    const char *t = DYMMarsCoreType([inv.methodSignature getArgumentTypeAtIndex:index]);
    if (!t) return;
    switch (t[0]) {
        case 'B': { bool b = value != 0; [inv setArgument:&b atIndex:index]; break; }
        case 'c': { char c = (char)value; [inv setArgument:&c atIndex:index]; break; }
        case 'C': { unsigned char c = (unsigned char)value; [inv setArgument:&c atIndex:index]; break; }
        case 's': { short s = (short)value; [inv setArgument:&s atIndex:index]; break; }
        case 'S': { unsigned short s = (unsigned short)value; [inv setArgument:&s atIndex:index]; break; }
        case 'i': { int i = (int)value; [inv setArgument:&i atIndex:index]; break; }
        case 'I': { unsigned int i = (unsigned int)value; [inv setArgument:&i atIndex:index]; break; }
        case 'l': { long l = (long)value; [inv setArgument:&l atIndex:index]; break; }
        case 'L': { unsigned long l = (unsigned long)value; [inv setArgument:&l atIndex:index]; break; }
        case 'q': { long long q = (long long)value; [inv setArgument:&q atIndex:index]; break; }
        case 'Q': { unsigned long long q = (unsigned long long)value; [inv setArgument:&q atIndex:index]; break; }
        case 'd': { double d = (double)value; [inv setArgument:&d atIndex:index]; break; }
        default: break;
    }
}

static void DYMMarsSetBlockArg(NSInvocation *inv, NSUInteger index, id block) {
    if (index >= inv.methodSignature.numberOfArguments) return;
    const char *t = DYMMarsCoreType([inv.methodSignature getArgumentTypeAtIndex:index]);
    if (!t || t[0] != '@') return;
    id b = block;
    [inv setArgument:&b atIndex:index];
}

#pragma mark - 网络后端发现

static id DYMMarsFetchManager(void) {
    NSArray<NSString *> *names = @[ @"TTNetworkManagerChromium", @"TTNetworkManager", @"TTNetworkManagerAFNetworking" ];
    for (NSString *name in names) {
        Class cls = NSClassFromString(name);
        if (!cls) continue;
        if ([cls respondsToSelector:@selector(shareInstance)]) {
            @try {
                id manager = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(shareInstance));
                if (manager) return manager;
            } @catch (NSException *e) {}
        }
    }
    return nil;
}

static NSArray<NSString *> * DYMMarsSelectorCandidates(void) {
    static NSArray<NSString *> *list = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[
            @"requestForJSONWithURL:params:method:needCommonParams:callback:",
            @"requestForJSONWithURL:params:method:needCommonParams:requestSerializer:responseSerializer:autoResume:callback:",
            @"requestForJSONWithURL:params:method:needCommonParams:headerField:requestSerializer:responseSerializer:autoResume:verifyRequest:isCustomizedCookie:callback:callbackWithResponse:",
            @"requestForJSONWithURL_:params:method:needCommonParams:headerField:requestSerializer:responseSerializer:autoResume:verifyRequest:isCustomizedCookie:callback:callbackWithResponse:",
            @"requestForJSONWithURL_:params:method:needCommonParams:headerField:requestSerializer:responseSerializer:autoResume:verifyRequest:isCustomizedCookie:callback:callbackWithResponse:dispatch_queue:",
            @"requestForJSONWithResponse:params:method:needCommonParams:callback:",
            @"requestForJSONWithResponse:params:method:needCommonParams:requestSerializer:responseSerializer:autoResume:callback:",
        ];
    });
    return list;
}

static SEL DYMMarsBestSelector(id manager, BOOL forPost) {
    for (NSString *name in DYMMarsSelectorCandidates()) {
        // POST 必须带 requestSerializer 才能指定 JSON 序列化；GET 无所谓
        if (forPost && ![name containsString:@"requestSerializer:"]) continue;
        SEL sel = NSSelectorFromString(name);
        if ([manager respondsToSelector:sel]) return sel;
    }
    // 兜底：POST 实在没有带 requestSerializer 的方法，退回最简单的方法（form body）
    if (forPost) {
        SEL sel = NSSelectorFromString(@"requestForJSONWithURL:params:method:needCommonParams:callback:");
        if ([manager respondsToSelector:sel]) return sel;
    }
    // 再兜底：动态扫描 requestForJSONWithURL/Response 系列，选参数最少、无 callbackWithResponse 的
    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    Class cls = [manager class];
    while (cls && cls != NSObject.class) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(cls, &count);
        for (unsigned int i = 0; i < count; i++) {
            NSString *name = NSStringFromSelector(method_getName(methods[i]));
            if (![name hasPrefix:@"requestForJSONWithURL"] && ![name hasPrefix:@"requestForJSONWithResponse"]) continue;
            if (![name containsString:@"params:"] || ![name containsString:@"method:"] || ![name containsString:@"callback:"]) continue;
            if ([name containsString:@"Binary"]) continue;
            if (forPost && ![name containsString:@"requestSerializer:"]) continue;
            NSUInteger args = [[name componentsSeparatedByString:@":"] count] - 1;
            [candidates addObject:@{ @"name": name, @"args": @(args) }];
        }
        free(methods);
        cls = class_getSuperclass(cls);
    }
    [candidates sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"args"] compare:b[@"args"]];
    }];
    for (NSDictionary *c in candidates) {
        if (![c[@"name"] containsString:@"callbackWithResponse:"]) return NSSelectorFromString(c[@"name"]);
    }
    if (candidates.count) return NSSelectorFromString(candidates[0][@"name"]);
    return NULL;
}

static Class DYMMarsSerializerClass(id manager, NSString *propertyName) {
    @try {
        SEL sel = NSSelectorFromString(propertyName);
        if ([manager respondsToSelector:sel]) {
            NSMethodSignature *sig = [manager methodSignatureForSelector:sel];
            if (sig && sig.methodReturnLength > 0 && sig.methodReturnType[0] == '#') {
                return ((Class (*)(id, SEL))objc_msgSend)(manager, sel);
            }
        }
    } @catch (NSException *e) {}
    return Nil;
}

#pragma mark - JSON 请求序列化器（运行时发现 / 动态子类）

// 覆盖实现：让父类按 form 编码生成请求（顺便带上公共参数和签名准备），
// 然后把 body 换成 JSON。签名由后面的 C 引擎按最终请求计算，所以是安全的。
static IMP sDYMMarsJSONOrigFullIMP = NULL; // URLRequestWithURL:headerField:params:method:constructingBodyBlock:commonParams:
static IMP sDYMMarsJSONOrigShortIMP = NULL; // URLRequestWithURL:params:method:constructingBodyBlock:commonParams:

static void DYMMarsJSONizeRequest(id request, id params, id method) {
    if (!request || ![params isKindOfClass:NSDictionary.class]) return;
    NSString *m = [method uppercaseString];
    if (![m isEqualToString:@"POST"] && ![m isEqualToString:@"PUT"]) return;
    @try {
        NSData *json = [NSJSONSerialization dataWithJSONObject:params options:0 error:nil];
        if (json.length) {
            [request setHTTPBody:json];
            [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
            [request setValue:[NSString stringWithFormat:@"%lu", (unsigned long)json.length] forHTTPHeaderField:@"Content-Length"];
        }
    } @catch (NSException *e) {}
}

static id DYMMarsJSONURLRequestFull(id self, SEL _cmd, id url, id headerField, id params, id method, id block, id common) {
    id request = nil;
    if (sDYMMarsJSONOrigFullIMP) {
        request = ((id (*)(id, SEL, id, id, id, id, id, id))sDYMMarsJSONOrigFullIMP)(self, _cmd, url, headerField, params, method, block, common);
    }
    DYMMarsJSONizeRequest(request, params, method);
    return request;
}

static id DYMMarsJSONURLRequestShort(id self, SEL _cmd, id url, id params, id method, id block, id common) {
    id request = nil;
    if (sDYMMarsJSONOrigShortIMP) {
        request = ((id (*)(id, SEL, id, id, id, id, id))sDYMMarsJSONOrigShortIMP)(self, _cmd, url, params, method, block, common);
    }
    DYMMarsJSONizeRequest(request, params, method);
    return request;
}

static Class DYMMarsJSONSerializerClass(void) {
    static Class cached = Nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class base = NSClassFromString(@"TTHTTPRequestSerializerBase");

        // 1) 先在运行时找现成的 JSON 序列化器（TTHTTPRequestSerializerBase 的子类，名字带 JSON）
        if (base) {
            unsigned int count = 0;
            Class *classes = objc_copyClassList(&count);
            for (unsigned int i = 0; i < count; i++) {
                Class cls = classes[i];
                NSString *name = NSStringFromClass(cls);
                if (![name.lowercaseString containsString:@"json"]) continue;
                if (![name containsString:@"Serializer"] && ![name containsString:@"Serialiser"]) continue;
                Class s = class_getSuperclass(cls);
                while (s) {
                    if (s == base) { cached = cls; break; }
                    s = class_getSuperclass(s);
                }
                if (cached) break;
            }
            free(classes);
        }

        // 2) 没有就动态生成一个子类，把 body 换成 JSON
        if (!cached && base) {
            Class sub = objc_allocateClassPair(base, "DYMMarsJSONRequestSerializer", 0);
            if (sub) {
                SEL full = @selector(URLRequestWithURL:headerField:params:method:constructingBodyBlock:commonParams:);
                Method mf = class_getInstanceMethod(base, full);
                if (mf) {
                    sDYMMarsJSONOrigFullIMP = method_getImplementation(mf);
                    class_addMethod(sub, full, (IMP)DYMMarsJSONURLRequestFull, method_getTypeEncoding(mf));
                }
                SEL shortSel = @selector(URLRequestWithURL:params:method:constructingBodyBlock:commonParams:);
                Method ms = class_getInstanceMethod(base, shortSel);
                if (ms) {
                    sDYMMarsJSONOrigShortIMP = method_getImplementation(ms);
                    class_addMethod(sub, shortSel, (IMP)DYMMarsJSONURLRequestShort, method_getTypeEncoding(ms));
                }
                objc_registerClassPair(sub);
                cached = sub;
            }
        }
    });
    return cached;
}

#pragma mark - 实现

@implementation DYMMarsNetwork

+ (BOOL)isAvailable {
    return DYMMarsFetchManager() != nil;
}

+ (NSString *)backendDescription {
    id manager = DYMMarsFetchManager();
    if (!manager) return @"(不可用：未找到 TTNetworkManager)";
    SEL sel = DYMMarsBestSelector(manager, NO);
    return [NSString stringWithFormat:@"%@ %@", NSStringFromClass([manager class]),
            sel ? NSStringFromSelector(sel) : @"(无可用请求方法)"];
}

+ (NSString *)jsonSerializerName {
    Class cls = DYMMarsJSONSerializerClass();
    return cls ? NSStringFromClass(cls) : @"(无)";
}

static SEL DYMMarsSyncJSONSelector(id manager) {
    SEL sel = @selector(synchronizedRequstForURL:method:headerField:jsonObjParams:needCommonParams:needResponse:needEncrypt:);
    if ([manager respondsToSelector:sel]) return sel;
    return NULL;
}

// 返回 YES 表示走了同步路径（completion 一定会被调用一次）
+ (BOOL)sendSyncJSON:(id)manager
                 url:(NSString *)url
               params:(NSDictionary *)params
              headers:(NSDictionary *)headers
              timeout:(NSTimeInterval)timeout
           completion:(void (^)(NSError *, id))completion {
    SEL sel = DYMMarsSyncJSONSelector(manager);
    if (!sel) return NO;

    __block BOOL done = NO;
    id guard = [NSObject new];
    void (^finish)(NSError *, id) = ^(NSError *error, id json) {
        @synchronized (guard) {
            if (done) return;
            done = YES;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(error, json); });
    };

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        id result = nil;
        NSException *thrown = nil;
        @try {
            result = ((id (*)(id, SEL, id, id, id, id, BOOL, BOOL, BOOL))objc_msgSend)(
                manager, sel, url, @"POST", headers ?: @{}, params ?: @{}, YES, YES, NO);
        } @catch (NSException *e) { thrown = e; }
        if (thrown) { finish(DYMMarsError(-6, thrown.reason ?: @"同步请求异常"), nil); return; }
        id json = DYMMarsNormalizeJSON(result);
        if (!json && result) {
            @try {
                json = [result valueForKey:@"result"];
                if (!json) json = [result valueForKey:@"data"];
                json = DYMMarsNormalizeJSON(json);
            } @catch (NSException *e) {}
        }
        finish(nil, json ?: result);
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(timeout, 1.0) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        finish(DYMMarsError(-5, @"请求超时"), nil);
    });
    return YES;
}

+ (void)requestJSONWithURL:(NSString *)url
                    method:(NSString *)method
                    params:(NSDictionary *)params
                   timeout:(NSTimeInterval)timeout
                completion:(void (^)(NSError *, id))completion {
    if (!completion) return;
    id manager = DYMMarsFetchManager();
    if (!manager) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(DYMMarsError(-1, @"TTNetworkManager 未就绪"), nil);
        });
        return;
    }

    BOOL isPost = [method.uppercaseString isEqualToString:@"POST"];
    NSDictionary *header = isPost ? @{ @"Content-Type": @"application/json" } : @{};
    NSDictionary *body = params ?: @{};

    SEL sel = DYMMarsBestSelector(manager, isPost);
    if (!sel) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(DYMMarsError(-2, @"没有可用的 requestForJSON 方法"), nil);
        });
        return;
    }

    NSString *selectorName = NSStringFromSelector(sel);

    // POST 只能使用明确的 JSON 序列化路径；绝不静默退回默认表单编码。
    if (isPost) {
        Class jsonSerializer = DYMMarsJSONSerializerClass();
        BOOL selectorAcceptsSerializer = [selectorName containsString:@"requestSerializer:"];
        if (!jsonSerializer || !selectorAcceptsSerializer) {
            if ([self sendSyncJSON:manager url:url params:body headers:header timeout:timeout completion:completion]) {
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(DYMMarsError(-7, @"没有可用的 JSON POST 请求路径，已停止发送以避免错误编码"), nil);
            });
            return;
        }
    }

    NSMethodSignature *sig = [manager methodSignatureForSelector:sel];
    if (!sig) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(DYMMarsError(-3, @"拿不到方法签名"), nil);
        });
        return;
    }

    __block BOOL done = NO;
    id guard = [NSObject new];
    // 保活：请求完成前把回调块攥在手里，防止底层网络栈没 retain 回调时提前释放
    __block id keepAlive = nil;
    void (^finish)(NSError *, id) = ^(NSError *error, id json) {
        @synchronized (guard) {
            if (done) return;
            done = YES;
        }
        keepAlive = nil;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(error, json); });
    };

    void (^callback)(NSError *, id) = ^(NSError *error, id responseObject) {
        if (error) { finish(error, nil); return; }
        id json = DYMMarsNormalizeJSON(responseObject);
        finish(nil, json ?: responseObject);
    };
    void (^callbackWithResponse)(NSError *, id, id) = ^(NSError *error, id responseObject, id response) {
        if (error) { finish(error, nil); return; }
        id raw = responseObject ?: response;
        id json = DYMMarsNormalizeJSON(raw);
        finish(nil, json ?: raw);
    };
    keepAlive = @[ callback, callbackWithResponse ];

    Class requestSerializer = nil;
    if (isPost) requestSerializer = DYMMarsJSONSerializerClass();
    if (!requestSerializer) requestSerializer = DYMMarsSerializerClass(manager, @"defaultRequestSerializerClass");
    Class responseSerializer = DYMMarsSerializerClass(manager, @"defaultJSONResponseSerializerClass");

    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = manager;
    inv.selector = sel;

    NSArray<NSString *> *parts = [selectorName componentsSeparatedByString:@":"];
    for (NSUInteger k = 0; k + 1 < parts.count; k++) {
        NSString *keyword = parts[k];
        NSUInteger index = k + 2;
        if (k == 0) {
            DYMMarsSetObjectArg(inv, index, url);
        } else if ([keyword hasSuffix:@"needCommonParams"] || [keyword hasSuffix:@"needcommonParams"]) {
            DYMMarsSetScalarArg(inv, index, 1);
        } else if ([keyword hasSuffix:@"params"]) {
            DYMMarsSetObjectArg(inv, index, body);
        } else if ([keyword hasSuffix:@"method"]) {
            DYMMarsSetObjectArg(inv, index, method);
        } else if ([keyword hasSuffix:@"headerField"]) {
            DYMMarsSetObjectArg(inv, index, header);
        } else if ([keyword hasSuffix:@"requestSerializer"]) {
            DYMMarsSetObjectArg(inv, index, (id)requestSerializer);
        } else if ([keyword hasSuffix:@"responseSerializer"]) {
            DYMMarsSetObjectArg(inv, index, (id)responseSerializer);
        } else if ([keyword hasSuffix:@"autoResume"]) {
            DYMMarsSetScalarArg(inv, index, 1);
        } else if ([keyword hasSuffix:@"verifyRequest"]) {
            DYMMarsSetScalarArg(inv, index, 1);
        } else if ([keyword hasSuffix:@"isCustomizedCookie"]) {
            DYMMarsSetScalarArg(inv, index, 0);
        } else if ([keyword hasSuffix:@"enableHttpCache"]) {
            DYMMarsSetScalarArg(inv, index, 0);
        } else if ([keyword hasSuffix:@"callbackWithResponse"]) {
            DYMMarsSetBlockArg(inv, index, callbackWithResponse);
        } else if ([keyword hasSuffix:@"callback"]) {
            DYMMarsSetBlockArg(inv, index, callback);
        } else if ([keyword hasSuffix:@"dispatch_queue"] || [keyword hasSuffix:@"callbackQueue"]) {
            DYMMarsSetObjectArg(inv, index, (id)dispatch_get_main_queue());
        } else {
            DYMMarsSetObjectArg(inv, index, nil);
        }
    }

    [inv retainArguments];
    @try {
        [inv invokeWithTarget:manager];
    } @catch (NSException *e) {
        finish(DYMMarsError(-4, e.reason ?: @"invoke 失败"), nil);
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(timeout, 1.0) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        finish(DYMMarsError(-5, @"请求超时"), nil);
    });
}

@end
