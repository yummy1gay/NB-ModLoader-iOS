#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const NMLRestartErrorDomain;
FOUNDATION_EXPORT BOOL NMLGameStartIsDeferred(void);
FOUNDATION_EXPORT BOOL NMLStartDeferredGame(NSError **error);
FOUNDATION_EXPORT BOOL NMLCanRequestGameReload(NSError **error);
FOUNDATION_EXPORT BOOL NMLIsNativeBuildMismatchError(NSError * _Nullable error);
FOUNDATION_EXPORT BOOL NMLPrepareNativeGameReload(NSError **error);
FOUNDATION_EXPORT BOOL NMLBeginGameReloadDrain(dispatch_block_t completion, NSError **error);
FOUNDATION_EXPORT BOOL NMLCommitGameReload(NSError **error);
FOUNDATION_EXPORT void NMLCancelGameReload(void);

NS_ASSUME_NONNULL_END