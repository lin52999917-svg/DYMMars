#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 运行时反射工具：从抖音私有对象里安全地抠字段（KVC + ivar 扫描），
/// 版本升级改名时尽量靠“多候选键 + 数值校验”兜底。
@interface DYMMarsReflect : NSObject

/// 安全取字段：字典直接取；对象先试 getter，再试 KVC。任何异常都返回 nil。
+ (nullable id)valueFromObject:(id)object forKey:(NSString *)key;

/// NSNumber/NSString -> 字符串；其它返回 nil。
+ (nullable NSString *)stringFromValue:(id)value;

/// NSNumber/NSString -> long long；非法返回 0。
+ (long long)longLongFromValue:(id)value;

/// 类名 -> ivar 名列表（调试用）。
+ (NSArray<NSString *> *)ivarNamesForClass:(Class)cls;

/// 从 TIMXOConversation 一类对象里提取会话信息。
/// 返回 { cid:NSString, shortId:NSString, type:NSNumber }；取不到 shortId 时 shortId 为空串。
+ (nullable NSDictionary *)conversationInfo:(id)conversation hintIdentifier:(nullable NSString *)hint;

/// 好友行 -> 用户 id（NSString）。
+ (nullable NSString *)uidFromRow:(id)row;

/// 好友行 -> 显示名（昵称/备注），取不到返回 nil。
+ (nullable NSString *)displayNameFromRow:(id)row;

/// 好友行 -> 火花天数。
/// found=YES 表示这一行确实读到了火花相关字段（否则是“该行没这字段”，不要当成 0 天）。
/// hasFlame=YES 表示读到 hasFlame/isFlameFriend 为真。
+ (long long)streakDaysFromRow:(id)row found:(BOOL *)found hasFlame:(BOOL *)hasFlame;

@end

NS_ASSUME_NONNULL_END
