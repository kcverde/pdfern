#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Each recipe is [source index, page index, additional rotation, crop inset in points].
FOUNDATION_EXPORT NSData *_Nullable PFAssemble(NSArray<NSData *> *sources,
                                               NSArray<NSArray<NSNumber *> *> *pages,
                                               NSArray<NSString *> *labels);
FOUNDATION_EXPORT NSData *_Nullable PFPrepare(NSData *input, NSInteger preset, NSString *password);
FOUNDATION_EXPORT NSData *_Nullable PFUnlockedCopy(NSData *input, NSString *password);
NS_ASSUME_NONNULL_END
