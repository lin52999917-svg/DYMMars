#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 复用抖音自己的网络栈（TTNetworkManager）发请求：
/// 让 App 的 MetaSec 自己签名、自己带登录态和公共参数，插件不碰签名算法。
@interface DYMMarsNetwork : NSObject

+ (BOOL)isAvailable;

/// 发送 JSON 请求。callback 在主线程回调，且只会回调一次。
/// method: @"GET" / @"POST"；params 在 POST 时作为 JSON body。
+ (void)requestJSONWithURL:(NSString *)url
                    method:(NSString *)method
                    params:(nullable NSDictionary *)params
                   timeout:(NSTimeInterval)timeout
                completion:(void (^)(NSError * _Nullable error, id _Nullable json))completion;

/// 当前识别到的网络后端（类名 + 方法），调试用。
+ (NSString *)backendDescription;

/// 当前识别到的 JSON 请求序列化器类名（POST 用），调试用。
+ (NSString *)jsonSerializerName;

@end

NS_ASSUME_NONNULL_END
