#ifndef VOZ_PUNCT_H
#define VOZ_PUNCT_H

#ifdef __cplusplus
extern "C" {
#endif

/// 为一段没有标点的中文补全标点。首次调用时加载模型。
/// 返回 malloc 分配的字符串，调用方需用 voz_punct_free 释放；失败返回 NULL。
char* voz_punct_add(const char* model_path, const char* text);

void voz_punct_free(char* s);

/// 释放模型与会话，退出前调用可避免 onnxruntime 析构崩溃
void voz_punct_shutdown(void);

/// 最近一次失败原因
const char* voz_punct_error(void);

#ifdef __cplusplus
}
#endif

#endif
