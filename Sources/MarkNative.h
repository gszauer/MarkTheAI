#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface MarkDecoder : NSObject
- (nullable instancetype)initWithPath:(NSString *)path
                              context:(int32_t)length
                             progress:(nullable NSProgress *)progress;
- (int32_t)tokenCount:(NSString *)text;
- (BOOL)start:(NSString *)prompt progress:(NSProgress *)progress;
- (void)configureSampling:(float)temperature topK:(int32_t)topK topP:(float)topP
            repeatPenalty:(float)repeatPenalty seed:(uint32_t)seed;
- (int32_t)nextTokenSamplingBody:(BOOL)sampleBody NS_SWIFT_NAME(nextToken(sampleBody:));
/// The next token as greedy decoding would pick it, without taking it.
- (int32_t)peekToken;
/// The next token, with Mark's five tags held back when `avoidTags` is set: used for the first tokens of a turn that
/// would otherwise open with a call or a reply and skip its thought.
- (int32_t)nextTokenSamplingBody:(BOOL)sampleBody avoidingTags:(BOOL)avoidTags NS_SWIFT_NAME(nextToken(sampleBody:avoidingTags:));
- (NSData *)bytesFor:(int32_t)token;
@end
@interface WhisperDecoder : NSObject
- (nullable instancetype)initWithPath:(NSString *)path;
- (nullable NSString *)transcribe:(const float *)samples length:(int32_t)length
                            draft:(BOOL)draft onPartial:(void (^ _Nullable)(NSString *))onPartial;
@end
NS_ASSUME_NONNULL_END
