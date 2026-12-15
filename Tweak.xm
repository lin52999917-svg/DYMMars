#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "Sources/DYMMarsManager.h"
#import "Sources/DYMMarsSettingsViewController.h"

// ============ IM 会话捕获 ============

%group DYMMarsManagerHooks

%hook TIMXOConversationManager
- (id)initWithRootObject:(id)root {
    id result = %orig;
    if (result) [[DYMMarsManager shared] registerConversationManager:result root:root];
    return result;
}
- (id)fetchConversationsWithIdentifiers:(id)identifiers {
    id result = %orig;
    if (result) [[DYMMarsManager shared] registerConversationBatch:result];
    return result;
}
%end

%end // group DYMMarsManagerHooks

%group DYMMarsConvHookCached
%hook TIMXOConversation
+ (id)cachedInstanceWithRootObject:(id)root identifier:(id)identifier {
    id result = %orig;
    [[DYMMarsManager shared] registerConversation:result root:root identifier:identifier];
    return result;
}
%end
%end

%group DYMMarsConvHookInstance
%hook TIMXOConversation
+ (id)instanceWithRootObject:(id)root identifier:(id)identifier {
    id result = %orig;
    [[DYMMarsManager shared] registerConversation:result root:root identifier:identifier];
    return result;
}
%end
%end

%group DYMMarsConvHookPbModel
%hook TIMXOConversation
+ (id)instanceWithRootObject:(id)root pbModel:(id)model {
    id result = %orig;
    [[DYMMarsManager shared] registerConversation:result root:root identifier:nil];
    return result;
}
%end
%end

%group DYMMarsConvHookModelORM
%hook TIMXOConversation
+ (id)instanceWithRootObject:(id)root modelORM:(id)model {
    id result = %orig;
    [[DYMMarsManager shared] registerConversation:result root:root identifier:nil];
    return result;
}
%end
%end

%group DYMMarsConvHookFull
%hook TIMXOConversation
+ (id)instanceWithRootObject:(id)root identifier:(id)identifier modelProtocol:(id)model coreInfo:(id)core settingsInfo:(id)settings {
    id result = %orig;
    [[DYMMarsManager shared] registerConversation:result root:root identifier:identifier];
    return result;
}
%end
%end

// ============ 设置页入口 ============

%group DYMMarsSettingsHooks

%hook AWESettingsViewModel
- (NSArray *)sectionDataArray {
    NSArray *original = %orig;
    return DYMMarsAugmentedSettingsSections(original, self);
}
%end

%end // group DYMMarsSettingsHooks

// ============ 构造器 ============

%ctor {
    @autoreleasepool {
        Class mgrClass = objc_getClass("TIMXOConversationManager");
        Class convClass = objc_getClass("TIMXOConversation");
        if (mgrClass) {
            if (class_getInstanceMethod(mgrClass, @selector(initWithRootObject:))) %init(DYMMarsManagerHooks);
        }
        if (convClass) {
            if (class_getClassMethod(convClass, @selector(cachedInstanceWithRootObject:identifier:))) %init(DYMMarsConvHookCached);
            if (class_getClassMethod(convClass, @selector(instanceWithRootObject:identifier:))) %init(DYMMarsConvHookInstance);
            if (class_getClassMethod(convClass, @selector(instanceWithRootObject:pbModel:))) %init(DYMMarsConvHookPbModel);
            if (class_getClassMethod(convClass, @selector(instanceWithRootObject:modelORM:))) %init(DYMMarsConvHookModelORM);
            if (class_getClassMethod(convClass, @selector(instanceWithRootObject:identifier:modelProtocol:coreInfo:settingsInfo:))) %init(DYMMarsConvHookFull);
        }
        if (objc_getClass("AWESettingsViewModel")) {
            %init(DYMMarsSettingsHooks);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [[DYMMarsManager shared] start];
        });
    }
}
