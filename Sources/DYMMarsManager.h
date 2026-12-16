#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 状态变化通知（设置页监听它刷新）。
FOUNDATION_EXPORT NSString * const DYMMarsDidUpdateNotification;

/// 打日志：同时进 NSLog 和插件自己的日志环（设置页可看）。
FOUNDATION_EXPORT void DYMLogMessage(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

@interface DYMMarsManager : NSObject

+ (instancetype)shared;

/// 在 tweak 构造器里调用一次：挂定时器、注册通知、启动补领检查。
- (void)start;

/// 设置项（改动自动落盘）。
@property (nonatomic, assign) BOOL autoEnabled;
@property (nonatomic, assign) NSInteger hour;    // 0-23
@property (nonatomic, assign) NSInteger minute;  // 0-59

@property (nonatomic, readonly) BOOL running;

- (NSString *)lastResult;
- (NSString *)lastRunAtText;
- (NSArray<NSString *> *)logs;
- (NSUInteger)cachedConversationCount;
- (NSString *)backendDescription;

/// 清空运行日志。
- (void)clearLogs;

/// 生成一份可直接复制给开发者排查用的诊断文本。
- (NSString *)diagnosticsText;

/// 由 Tweak.xm 的 hook 调用：注册会话管理器 / 会话对象。
- (void)registerConversationManager:(id)manager root:(id)root;
- (void)registerConversation:(id)conversation root:(id)root identifier:(nullable id)identifier;
- (void)registerConversationBatch:(id)batch;

/// 手动“立即领取”。
- (void)runManualClaimWithCompletion:(nullable void (^)(NSString *result))completion;

- (void)refreshStateAndNotify;

@end

NS_ASSUME_NONNULL_END
