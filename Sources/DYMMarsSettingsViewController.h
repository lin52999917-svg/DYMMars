#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 火星助手设置页（模态弹出）。
@interface DYMMarsSettingsViewController : UIViewController
@end

/// 抖音设置页 sectionDataArray 的包装：在主设置页插入「火星助手」入口。
FOUNDATION_EXPORT NSArray * _Nonnull DYMMarsAugmentedSettingsSections(NSArray * _Nullable sections, id viewModel);

/// 弹出火星助手设置页。
FOUNDATION_EXPORT void DYMMarsShowSettingsFromViewModel(id viewModel);

NS_ASSUME_NONNULL_END
