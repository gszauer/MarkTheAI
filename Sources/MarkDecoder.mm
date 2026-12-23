#import "MarkNative.h"
#import <TargetConditionals.h>
#include <algorithm>
#import <llama/llama.h>
#include <vector>
@implementation MarkDecoder {
  llama_model *_model;
  llama_context *_ctx;
  const llama_vocab *_vocab;
  llama_sampler *_bodySampler;
  std::vector<llama_token> _cache;
  int32_t _limit;
}
- (instancetype)initWithPath:(NSString *)path
                     context:(int32_t)length
                    progress:(NSProgress *)progress {
  if (!(self = [super init]))
    return nil;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    llama_backend_init();
  });
  auto mp = llama_model_default_params();
  if (progress) {
    mp.progress_callback_user_data = (__bridge void *)progress;
    mp.progress_callback = [](float fraction, void *userData) -> bool {
      NSProgress *value = (__bridge NSProgress *)userData;
      value.completedUnitCount = (int64_t)(fraction * 990);
      return true;
    };
  }
  mp.n_gpu_layers = TARGET_OS_SIMULATOR ? 0 : 99;
  _model = llama_model_load_from_file(path.fileSystemRepresentation, mp);
  if (!_model)
    return nil;
  progress.completedUnitCount = 990;
  _vocab = llama_model_get_vocab(_model);
  auto cp = llama_context_default_params();
  cp.n_ctx = length;
  cp.n_batch = 256;
  cp.n_ubatch = 256;
  cp.n_threads = cp.n_threads_batch = 4;
  _ctx = llama_init_from_model(_model, cp);
  _limit = length;
  if (!_ctx || [self tokenCount:@"<|echo|>"] != 1)
    return nil;
  progress.completedUnitCount = 1000;
  return self;
}
- (void)dealloc {
  if (_bodySampler)
    llama_sampler_free(_bodySampler);
  if (_ctx)
    llama_free(_ctx);
  if (_model)
    llama_model_free(_model);
}
- (std::vector<llama_token>)tokens:(NSString *)str {
  NSData *data = [str dataUsingEncoding:NSUTF8StringEncoding];
  std::vector<llama_token> t(data.length + 2);
  int n = llama_tokenize(_vocab, (const char *)data.bytes, (int)data.length,
                         t.data(), (int)t.size(), false, true);
  if (n < 0)
    return {};
  t.resize(n);
  return t;
}
- (int32_t)tokenCount:(NSString *)text {
  return (int32_t)[self tokens:text].size();
}
- (BOOL)feed:(llama_token *)tokens count:(int)n {
  if (_cache.size() + n > _limit)
    return NO;
  if (llama_decode(_ctx, llama_batch_get_one(tokens, n)) != 0) {
    llama_memory_clear(llama_get_memory(_ctx), true);
    _cache.clear();
    return NO;
  }
  _cache.insert(_cache.end(), tokens, tokens + n);
  return YES;
}
- (BOOL)start:(NSString *)prompt progress:(NSProgress *)progress {
  if (_bodySampler)
    llama_sampler_reset(_bodySampler);
  auto t = [self tokens:prompt];
  if (t.empty() || t.size() >= _limit)
    return NO;
  progress.totalUnitCount = t.size();
  size_t shared = 0;
  while (shared < _cache.size() && shared + 1 < t.size() &&
         t[shared] == _cache[shared])
    ++shared;
  if (!shared ||
      !llama_memory_seq_rm(llama_get_memory(_ctx), 0, (int)shared, -1)) {
    llama_memory_clear(llama_get_memory(_ctx), true);
    shared = 0;
  }
  _cache.resize(shared);
  progress.completedUnitCount = shared;
  for (size_t p = shared; p < t.size(); p += 256) {
    int count = (int)std::min<size_t>(256, t.size() - p);
    if (progress.cancelled || ![self feed:t.data() + p count:count])
      return NO;
    progress.completedUnitCount = p + count;
  }
  return YES;
}
- (void)configureSampling:(float)temperature topK:(int32_t)topK topP:(float)topP
            repeatPenalty:(float)repeatPenalty seed:(uint32_t)seed {
  if (_bodySampler) {
    llama_sampler_free(_bodySampler);
    _bodySampler = nullptr;
  }
  if (temperature == 0 && repeatPenalty == 1)
    return;
  _bodySampler = llama_sampler_chain_init(llama_sampler_chain_default_params());
  if (repeatPenalty != 1)
    llama_sampler_chain_add(_bodySampler, llama_sampler_init_penalties(llama_vocab_n_tokens(_vocab), 64, repeatPenalty, 0, 0));
  if (temperature > 0) {
    llama_sampler_chain_add(_bodySampler, llama_sampler_init_top_k(topK));
    llama_sampler_chain_add(_bodySampler, llama_sampler_init_temp(temperature));
    llama_sampler_chain_add(_bodySampler, llama_sampler_init_top_p(topP, 1));
    llama_sampler_chain_add(_bodySampler, llama_sampler_init_dist(seed));
  } else {
    llama_sampler_chain_add(_bodySampler, llama_sampler_init_greedy());
  }
}
// Mark's five tags: <|user|>, <|assistant|>, <|harness|>, <|call|> and <|echo|>.
static bool isMarkTag(llama_token t) { return t >= 100347 && t <= 100351; }
- (int32_t)peekToken {
  const float *logits = llama_get_logits_ith(_ctx, -1);
  if (!logits)
    return -2;
  return (int32_t)(std::max_element(logits, logits + llama_vocab_n_tokens(_vocab)) - logits);
}
- (int32_t)nextTokenSamplingBody:(BOOL)sampleBody {
  return [self nextTokenSamplingBody:sampleBody avoidingTags:NO];
}
- (int32_t)nextTokenSamplingBody:(BOOL)sampleBody avoidingTags:(BOOL)avoidTags {
  const float *logits = llama_get_logits_ith(_ctx, -1);
  if (!logits)
    return -2;
  llama_token t;
  if (avoidTags) {
    const int n = llama_vocab_n_tokens(_vocab);
    float best = -INFINITY;
    t = 0;
    for (int i = 0; i < n; i++) {
      if (!isMarkTag(i) && logits[i] > best) {
        best = logits[i];
        t = i;
      }
    }
  } else {
    t = sampleBody && _bodySampler
      ? llama_sampler_sample(_bodySampler, _ctx, -1)
      : (llama_token)(std::max_element(logits, logits + llama_vocab_n_tokens(_vocab)) - logits);
  }
  // llama.cpp also classifies <|call|> as an end-of-generation token.
  // In Mark's protocol it opens a tool call and must enter the KV cache.
  if ((t < 100347 || t > 100351) && llama_vocab_is_eog(_vocab, t))
    return -1;
  return [self feed:&t count:1] ? t : -2;
}
- (NSData *)bytesFor:(int32_t)token {
  char buf[1024];
  int n = llama_token_to_piece(_vocab, token, buf, sizeof(buf), 0, true);
  if (n >= 0)
    return [NSData dataWithBytes:buf length:n];
  std::vector<char> large(-n);
  n = llama_token_to_piece(_vocab, token, large.data(), (int)large.size(), 0,
                           true);
  return n > 0 ? [NSData dataWithBytes:large.data() length:n] : [NSData data];
}
@end
