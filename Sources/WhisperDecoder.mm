#import "MarkNative.h"
#import <TargetConditionals.h>
#import <whisper/whisper.h>
#include <algorithm>
#include <string>

// The greedy decoder supplies its current token sequence before choosing the next
// token. Read that sequence without changing its probabilities or final output.
static void publishWords(whisper_context *ctx, whisper_state *state,
                         const whisper_token_data *tokens, int count, float *, void *userData) {
  const auto eot = whisper_token_eot(ctx);
  if (!count || tokens[count - 1].id >= eot)
    return;
  std::string words;
  for (int i = 0; i < whisper_full_n_segments_from_state(state); ++i)
    words += whisper_full_get_segment_text_from_state(state, i);
  for (int i = 0; i < count; ++i)
    if (tokens[i].id < eot)
      words += whisper_token_to_str(ctx, tokens[i].id);
  // A token can stop in the middle of a UTF-8 character.
  NSString *text = [[NSString alloc] initWithBytes:words.data() length:words.size()
                                         encoding:NSUTF8StringEncoding];
  if (text.length)
    ((__bridge void (^)(NSString *))userData)(text);
}

@implementation WhisperDecoder {
  whisper_context *_ctx;
}
- (instancetype)initWithPath:(NSString *)path {
  if (!(self = [super init]))
    return nil;
  auto params = whisper_context_default_params();
  params.use_gpu = !TARGET_OS_SIMULATOR;
  _ctx =
      whisper_init_from_file_with_params(path.fileSystemRepresentation, params);
  return _ctx ? self : nil;
}
- (void)dealloc {
  if (_ctx)
    whisper_free(_ctx);
}
- (NSString *)transcribe:(const float *)samples length:(int32_t)length
                   draft:(BOOL)draft onPartial:(void (^)(NSString *))onPartial {
  if (length < 1600)
    return @"";
  auto p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
  p.n_threads = 4;
  p.language = "en";
  p.translate = false;
  p.no_context = true;
  p.print_progress = false;
  p.print_realtime = false;
  p.print_timestamps = false;
  p.print_special = false;
  p.suppress_blank = true;
  p.temperature_inc = 0;
  if (draft) {
    // Whisper uses one encoder position per 20 ms. Keep two seconds of
    // padding and round up for the GPU. Completed windows use the full encoder.
    const int frames = (length + 319) / 320 + 100;
    p.audio_ctx = std::min(whisper_n_audio_ctx(_ctx), std::max(256, ((frames + 127) / 128) * 128));
  }
  if (onPartial) {
    p.logits_filter_callback = publishWords;
    p.logits_filter_callback_user_data = (__bridge void *)onPartial;
  }
  if (whisper_full(_ctx, p, samples, length) != 0)
    return nil;
  NSMutableString *text = [NSMutableString string];
  for (int i = 0; i < whisper_full_n_segments(_ctx); i++) {
    const char *s = whisper_full_get_segment_text(_ctx, i);
    if (s)
      [text appendString:[NSString stringWithUTF8String:s] ?: @""];
  }
  return [text
      stringByTrimmingCharactersInSet:NSCharacterSet
                                          .whitespaceAndNewlineCharacterSet];
}
@end
