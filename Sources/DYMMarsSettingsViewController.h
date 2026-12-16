#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 火星助手设置页（模态弹出）。
@interface DYMMarsSettingsViewController : UIViewController
@end

/// 抖音设置页 sectionDataArray 的包装：在主设置页插入「火星助手」入口。
FOUNDATION_EXPORT NSArray * _Nonnull DYMMarsAugmentedSettingsSections(NSArray * _Nullable sections, id viewModel);

/// 设置页入口是否已成功注入（浮动按钮兜底判断用）。
FOUNDATION_EXPORT BOOL DYMMarsSettingsEntryInstalled(void);

/// 直接弹出火星助手设置页（浮动按钮兜底入口用）。
FOUNDATION_EXPORT void DYMMarsShowSettings(void);

/// 弹出火星助手设置页。
FOUNDATION_EXPORT void DYMMarsShowSettingsFromViewModel(id viewModel);

NS_ASSUME_NONNULL_END
